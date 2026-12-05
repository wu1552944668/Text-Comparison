[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$ImageEntryPaths,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$BeforeJpId,
    [string]$CnEvidenceStartId,
    [string]$CnEvidenceEndId,
    [string]$BeforeCnId,
    [string]$ConfirmedCnTranslation,
    [string]$TranslationApprovalReference,
    [string]$OutputDir
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$state = Read-JsonFile -Path (Join-Path $resolvedAlignment 'state.json')
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'A completed alignment does not need image-text recovery.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) {
    throw 'blocks.tsv changed after initialization.'
}
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) {
    throw 'alignment_config.json changed after initialization.'
}

$bookRoot = Split-Path -Parent $resolvedAlignment
$bookPath = Join-Path $bookRoot 'book.json'
$book = Read-JsonFile -Path $bookPath
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) {
    throw 'book.json does not describe the requested alignment directory.'
}
if ([IO.Path]::GetFullPath([string]$book.blocks_path) -ne [IO.Path]::GetFullPath([string]$state.blocks_path)) {
    throw 'book.json and state.json use different blocks files.'
}

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
if (-not $blocks.ById.ContainsKey($BeforeJpId) -or [string]$blocks.ById[$BeforeJpId].Lang -ne 'JP') {
    throw "BeforeJpId is not a JP block in the frozen source: $BeforeJpId"
}
$beforeJpRow = $blocks.ById[$BeforeJpId]
$beforeJpIndex = [int]$beforeJpRow.Index
if ($beforeJpIndex -lt [int]$state.jp_next_index -or $beforeJpIndex -gt [int]$state.jp_end_index) {
    throw "BeforeJpId must be uncommitted and inside the active JP range; index=$beforeJpIndex next=$($state.jp_next_index)."
}
$hasCnEvidence = -not [string]::IsNullOrWhiteSpace($CnEvidenceStartId) -or -not [string]::IsNullOrWhiteSpace($CnEvidenceEndId)
$hasConfirmedPatch = -not [string]::IsNullOrWhiteSpace($BeforeCnId) -or
    -not [string]::IsNullOrWhiteSpace($ConfirmedCnTranslation) -or
    -not [string]::IsNullOrWhiteSpace($TranslationApprovalReference)
if ($hasCnEvidence -eq $hasConfirmedPatch) {
    throw 'Provide either a confirmed existing CN evidence range or a complete user-confirmed CN source patch, but not both.'
}
$cnPatch = $null
if ($hasConfirmedPatch) {
    if ([string]::IsNullOrWhiteSpace($BeforeCnId) -or [string]::IsNullOrWhiteSpace($ConfirmedCnTranslation) -or
        [string]::IsNullOrWhiteSpace($TranslationApprovalReference)) {
        throw 'The user-confirmed CN source patch requires BeforeCnId, ConfirmedCnTranslation, and TranslationApprovalReference.'
    }
    if ($ConfirmedCnTranslation -cne $ConfirmedCnTranslation.Trim() -or $ConfirmedCnTranslation -match "[`r`n`t]") {
        throw 'ConfirmedCnTranslation must be exactly one physical paragraph without surrounding whitespace, tabs, or line breaks.'
    }
    if (-not $blocks.ById.ContainsKey($BeforeCnId) -or [string]$blocks.ById[$BeforeCnId].Lang -ne 'CN') {
        throw "BeforeCnId is not a CN block in the frozen source: $BeforeCnId"
    }
    $patchBoundary = $blocks.ById[$BeforeCnId]
    $patchBoundaryIndex = [int]$patchBoundary.Index
    if ($patchBoundaryIndex -lt [int]$state.cn_next_index -or $patchBoundaryIndex -gt [int]$state.cn_end_index) {
        throw "BeforeCnId must be uncommitted and inside the active CN range; index=$patchBoundaryIndex next=$($state.cn_next_index)."
    }
    $cnPatch = [ordered]@{
        before_cn_id = $BeforeCnId
        before_cn_index = $patchBoundaryIndex
        before_cn_sha256 = Get-StringSha256 -Text ([string]$patchBoundary.Content)
        translation = $ConfirmedCnTranslation
        approval_reference = $TranslationApprovalReference.Trim()
        purpose = 'USER_CONFIRMED_TRANSLATION_FOR_MISSING_CN_SOURCE'
    }
}
$cnEvidenceRows = New-Object System.Collections.Generic.List[object]
$cnEvidenceStartIndex = $null
$cnEvidenceEndIndex = $null
if ($hasCnEvidence) {
foreach ($boundary in @($CnEvidenceStartId, $CnEvidenceEndId)) {
    if ([string]::IsNullOrWhiteSpace($boundary)) { throw 'Both CN evidence boundary IDs are required.' }
    if (-not $blocks.ById.ContainsKey($boundary) -or [string]$blocks.ById[$boundary].Lang -ne 'CN') {
        throw "CN evidence boundary is not a CN block in the frozen source: $boundary"
    }
}
$cnEvidenceStartIndex = [int]$blocks.ById[$CnEvidenceStartId].Index
$cnEvidenceEndIndex = [int]$blocks.ById[$CnEvidenceEndId].Index
if ($cnEvidenceStartIndex -gt $cnEvidenceEndIndex) { throw 'CnEvidenceStartId must not follow CnEvidenceEndId.' }
if ($cnEvidenceStartIndex -lt [int]$state.cn_next_index -or $cnEvidenceEndIndex -gt [int]$state.cn_end_index) {
    throw "CN evidence must be uncommitted and inside the active CN range; range=$cnEvidenceStartIndex..$cnEvidenceEndIndex next=$($state.cn_next_index)."
}
if (($cnEvidenceEndIndex - $cnEvidenceStartIndex + 1) -gt 300) {
    throw 'CN image-body evidence cannot exceed 300 consecutive paragraphs.'
}
for ($index = $cnEvidenceStartIndex; $index -le $cnEvidenceEndIndex; $index++) {
    $cnEvidenceRows.Add($blocks.CN[$index - 1]) | Out-Null
}
}
if ($state.current_job_id) {
    $currentJob = Read-JsonFile -Path (Join-Path $resolvedAlignment 'current_job.json')
    if ([string]$currentJob.job_id -ne [string]$state.current_job_id -or
        [string]$currentJob.blocks_sha256 -ne [string]$state.blocks_sha256) {
        throw 'The current job does not match state.json or the frozen blocks.'
    }
    if (@($currentJob.jp_required | Where-Object { [string]$_.id -eq $BeforeJpId }).Count -ne 1) {
        throw 'BeforeJpId must be part of the current job JP window.'
    }
    $candidateIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
    foreach ($candidate in @($currentJob.cn_candidates)) { $candidateIds.Add([string]$candidate.id) | Out-Null }
    foreach ($row in $cnEvidenceRows) {
        if (-not $candidateIds.Contains([string]$row.ID)) {
            throw "CN image-body evidence must be inside the current job candidate window: $($row.ID)"
        }
    }
    if ($null -ne $cnPatch -and -not $candidateIds.Contains([string]$BeforeCnId)) {
        throw "The approved CN patch boundary must be inside the current job candidate window: $BeforeCnId"
    }
}

$resolvedEpub = [IO.Path]::GetFullPath($EpubPath)
$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
Assert-BookEpubEvidencePath -EpubPath $resolvedEpub -OutputDir $finalOutputDir
if (-not (Test-Path -LiteralPath $resolvedEpub -PathType Leaf) -or [IO.Path]::GetExtension($resolvedEpub) -ine '.epub') {
    throw "EpubPath must identify an existing EPUB file: $resolvedEpub"
}
if ($ImageEntryPaths.Count -lt 1 -or $ImageEntryPaths.Count -gt 20) {
    throw 'ImageEntryPaths must contain between 1 and 20 EPUB image entries.'
}
$normalizedEntries = New-Object System.Collections.Generic.List[string]
$seenEntries = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
foreach ($entryPath in $ImageEntryPaths) {
    $normalized = ([string]$entryPath).Trim().Replace('\', '/')
    if ([string]::IsNullOrWhiteSpace($normalized) -or $normalized.StartsWith('/') -or
        $normalized -match '(^|/)\.\.(/|$)' -or $normalized -notmatch '(?i)\.(gif|jpe?g|png|webp)$') {
        throw "Invalid EPUB image entry path: $entryPath"
    }
    if (-not $seenEntries.Add($normalized)) { throw "Duplicate EPUB image entry path: $normalized" }
    $normalizedEntries.Add($normalized) | Out-Null
}

$draftRoot = [IO.Path]::GetFullPath((Join-Path $finalOutputDir 'tmp\jp-image-recovery'))
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $OutputDir = Join-Path $draftRoot ('draft-before-jp-{0:0000}-{1}' -f $beforeJpIndex, $stamp)
}
$resolvedOutputDir = [IO.Path]::GetFullPath($OutputDir)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedOutputDir.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must be inside the book image-recovery directory: $draftRoot"
}
if (Test-Path -LiteralPath $resolvedOutputDir) {
    throw "Image transcription draft directory already exists and will not be overwritten: $resolvedOutputDir"
}

$epubHashBefore = Get-FileSha256 -Path $resolvedEpub
$conversionRegistration = $null
$conversionRegistrationPath = $resolvedEpub + '.azw3-conversion.json'
if (Test-Path -LiteralPath $conversionRegistrationPath -PathType Leaf) {
    $registration = Read-JsonFile -Path $conversionRegistrationPath
    $registeredSource = [IO.Path]::GetFullPath([string]$registration.source_path)
    if ([int]$registration.schema_version -ne 1 -or [string]$registration.conversion -cne 'azw3_to_epub' -or
        [string]$registration.output_sha256 -cne $epubHashBefore -or
        [IO.Path]::GetExtension($registeredSource) -ine '.azw3' -or
        -not (Test-Path -LiteralPath $registeredSource -PathType Leaf) -or
        (Get-FileSha256 -Path $registeredSource) -ne [string]$registration.source_sha256) {
        throw 'The AZW3 conversion registration does not match the source EPUB and original AZW3.'
    }
    $conversionRegistration = [ordered]@{
        path = [IO.Path]::GetFullPath($conversionRegistrationPath)
        sha256 = Get-FileSha256 -Path $conversionRegistrationPath
        source_path = $registeredSource
        source_sha256 = [string]$registration.source_sha256
        output_sha256 = [string]$registration.output_sha256
        converter_script_sha256 = [string]$registration.converter_script_sha256
        calibre_version = [string]$registration.calibre_version
    }
}
$imagesDir = Join-Path $resolvedOutputDir 'images'
New-Item -ItemType Directory -Force -Path $imagesDir | Out-Null
$imageRecords = New-Object System.Collections.Generic.List[object]
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($resolvedEpub)
try {
    $pageOrder = 1
    foreach ($entryPath in $normalizedEntries) {
        $entry = $archive.GetEntry($entryPath)
        if ($null -eq $entry -or $entry.Length -le 0) { throw "Missing or empty EPUB image entry: $entryPath" }
        $leaf = [IO.Path]::GetFileName($entryPath)
        $extractedName = '{0:000}-{1}' -f $pageOrder, $leaf
        $extractedPath = Join-Path $imagesDir $extractedName
        $inputStream = $entry.Open()
        $outputStream = [IO.File]::Create($extractedPath)
        try {
            $inputStream.CopyTo($outputStream)
        } finally {
            $outputStream.Dispose()
            $inputStream.Dispose()
        }
        $width = $null
        $height = $null
        try {
            Add-Type -AssemblyName System.Drawing -ErrorAction SilentlyContinue
            $image = [Drawing.Image]::FromFile($extractedPath)
            try {
                $width = [int]$image.Width
                $height = [int]$image.Height
            } finally {
                $image.Dispose()
            }
        } catch {
            $width = $null
            $height = $null
        }
        $imageRecords.Add([ordered]@{
            page_order = $pageOrder
            epub_entry_path = $entryPath
            extracted_path = [IO.Path]::GetFullPath($extractedPath)
            sha256 = Get-FileSha256 -Path $extractedPath
            bytes = [long](Get-Item -LiteralPath $extractedPath).Length
            width = $width
            height = $height
        }) | Out-Null
        $pageOrder++
    }
} catch {
    $archive.Dispose()
    Remove-Item -LiteralPath $resolvedOutputDir -Recurse -Force -ErrorAction SilentlyContinue
    throw
} finally {
    if ($null -ne $archive) { $archive.Dispose() }
}
if ((Get-FileSha256 -Path $resolvedEpub) -ne $epubHashBefore) {
    Remove-Item -LiteralPath $resolvedOutputDir -Recurse -Force -ErrorAction SilentlyContinue
    throw 'The source EPUB changed while extracting image evidence.'
}

$contextStart = [Math]::Max(1, $beforeJpIndex - 2)
$contextEnd = [Math]::Min($blocks.JP.Count, $beforeJpIndex + 1)
$context = @(
    for ($index = $contextStart; $index -le $contextEnd; $index++) {
        $row = $blocks.JP[$index - 1]
        [ordered]@{
            relation = if ($index -lt $beforeJpIndex) { 'left' } else { 'right' }
            id = [string]$row.ID
            index = [int]$row.Index
            sha256 = Get-StringSha256 -Text ([string]$row.Content)
            text = [string]$row.Content
        }
    }
)
$manifestPath = Join-Path $resolvedOutputDir 'manifest.json'
$draftPath = Join-Path $resolvedOutputDir 'transcription.jsonl'
$manifest = [ordered]@{
    schema_version = 2
    draft_type = 'jp_image_transcription'
    created_at = (Get-Date).ToString('o')
    book_id = [string]$book.book_id
    run_id = [string]$state.run_id
    alignment_dir = $resolvedAlignment
    blocks_path = [IO.Path]::GetFullPath([string]$state.blocks_path)
    blocks_sha256 = [string]$state.blocks_sha256
    source_epub_path = $resolvedEpub
    source_epub_sha256 = $epubHashBefore
    source_conversion = $conversionRegistration
    before_jp_id = $BeforeJpId
    before_jp_index = $beforeJpIndex
    before_jp_sha256 = Get-StringSha256 -Text ([string]$beforeJpRow.Content)
    context = $context
    cn_evidence_start_id = $CnEvidenceStartId
    cn_evidence_end_id = $CnEvidenceEndId
    cn_evidence_start_index = $cnEvidenceStartIndex
    cn_evidence_end_index = $cnEvidenceEndIndex
    cn_evidence_purpose = 'CONFIRMED_CHINESE_TRANSLATION_COVERAGE_AND_ORDER_ONLY'
    cn_evidence = @($cnEvidenceRows | ForEach-Object {
        [ordered]@{
            id = [string]$_.ID
            index = [int]$_.Index
            sha256 = Get-StringSha256 -Text ([string]$_.Content)
            text = [string]$_.Content
        }
    })
    cn_patch = $cnPatch
    images = @($imageRecords | ForEach-Object { $_ })
    draft_path = [IO.Path]::GetFullPath($draftPath)
    editable_field = 'jp_paragraphs'
    transcription_origin = 'AGENT_VISUAL_DRAFT'
}
Write-JsonAtomic -Path $manifestPath -Value $manifest
$manifestHash = Get-FileSha256 -Path $manifestPath
$draftRecords = @(
    foreach ($imageRecord in $imageRecords) {
        [ordered]@{
            schema_version = 2
            book_id = [string]$book.book_id
            run_id = [string]$state.run_id
            blocks_sha256 = [string]$state.blocks_sha256
            manifest_sha256 = $manifestHash
            before_jp_id = $BeforeJpId
            before_jp_index = $beforeJpIndex
            page_order = [int]$imageRecord.page_order
            image_entry_path = [string]$imageRecord.epub_entry_path
            image_sha256 = [string]$imageRecord.sha256
            image_path = [string]$imageRecord.extracted_path
            transcription_origin = 'AGENT_VISUAL_DRAFT'
            jp_paragraphs = @()
        }
    }
)
$jsonLines = @($draftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ })
Write-Utf8NoBom -Path $draftPath -Text (($jsonLines -join "`r`n") + "`r`n")

Write-Host ("Created JP image transcription draft: {0}" -f $draftPath)
Write-Host ("Manifest: {0}" -f $manifestPath)
Write-Host ("Source EPUB SHA256: {0}" -f $epubHashBefore)
Write-Host ("Images: {0}; insert before: {1} (index {2})." -f $imageRecords.Count, $BeforeJpId, $beforeJpIndex)
if ($null -ne $cnPatch) {
    Write-Host ("User-confirmed CN source patch: insert before {0} (CN index {1}); translation is bound to the manifest." -f $BeforeCnId, $patchBoundaryIndex)
} else {
    Write-Host ("Confirmed CN translation evidence: {0}..{1} ({2} paragraph(s))." -f $CnEvidenceStartId, $CnEvidenceEndId, $cnEvidenceRows.Count)
}
Write-Host 'Fill only jp_paragraphs. Keep one logical Japanese paragraph per array item; do not split at visual line wraps.'
