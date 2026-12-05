[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$SourceEbookPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EvidenceEpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$TargetJpIds,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$TargetImageEntryPaths,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$CnEvidenceIds,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EvidenceReference,
    [string]$OutputDir
)

$ErrorActionPreference = 'Stop'
$maintenanceDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$scriptDir = Split-Path -Parent (Split-Path -Parent $maintenanceDir)
$projectRoot = Split-Path -Parent $scriptDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Normalize-ArchiveEntryPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $normalized = $Path.Trim().Replace('\', '/')
    if ([string]::IsNullOrWhiteSpace($normalized) -or $normalized.StartsWith('/') -or
        $normalized -match '(^|/)\.\.(/|$)' -or $normalized -notmatch '(?i)\.(jpe?g|png|gif|webp)$') {
        throw "Invalid EPUB image entry path: $Path"
    }
    return $normalized
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
if (-not [bool]$state.completed -or $state.current_job_id) {
    throw 'Inline image-character maintenance requires a completed alignment with no current job.'
}
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) {
    throw 'book.json does not describe the requested alignment directory.'
}
if ((Get-FileSha256 -Path ([string]$state.blocks_path)) -ne [string]$state.blocks_sha256 -or
    (Get-FileSha256 -Path ([string]$state.blocks_path)) -ne [string]$book.blocks_sha256) {
    throw 'blocks.tsv no longer matches the completed alignment.'
}
if ((Get-FileSha256 -Path ([string]$state.config_path)) -ne [string]$state.config_sha256) {
    throw 'alignment_config.json no longer matches the completed alignment.'
}
if (@($state.toolchain).Count -lt 1) { throw 'The completed alignment has no frozen toolchain manifest.' }
$previousToolchain = @($state.toolchain)
$currentToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
if ($TargetJpIds.Count -lt 1 -or $TargetJpIds.Count -gt 20 -or
    $TargetImageEntryPaths.Count -ne $TargetJpIds.Count -or $CnEvidenceIds.Count -ne $TargetJpIds.Count) {
    throw 'Provide 1-20 equally sized TargetJpIds, TargetImageEntryPaths, and CnEvidenceIds arrays.'
}
if ([string]::IsNullOrWhiteSpace($EvidenceReference.Trim())) { throw 'EvidenceReference cannot be empty.' }

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
$mergedPath = Join-Path $resolvedAlignment 'merged\alignment.jsonl'
$mergeReportPath = Join-Path $resolvedAlignment 'merged\merge-report.json'
if (-not (Test-Path -LiteralPath $mergedPath -PathType Leaf) -or
    -not (Test-Path -LiteralPath $mergeReportPath -PathType Leaf)) {
    throw 'The completed merged alignment artifacts are missing.'
}
$mergeReport = Read-JsonFile -Path $mergeReportPath
if (-not [bool]$mergeReport.valid -or [string]$mergeReport.blocks_sha256 -ne [string]$state.blocks_sha256) {
    throw 'The completed merge report does not match the active blocks.'
}
$mappings = @(Get-JsonlRecords -Path $mergedPath)

$resolvedSourceEbook = [IO.Path]::GetFullPath($SourceEbookPath)
$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
if ((Split-Path -Parent $resolvedSourceEbook) -ne $finalOutputDir -or
    -not (Test-Path -LiteralPath $resolvedSourceEbook -PathType Leaf) -or
    [IO.Path]::GetExtension($resolvedSourceEbook) -notin @('.epub', '.azw3')) {
    throw "SourceEbookPath must be an EPUB/AZW3 source copy in the book output root: $finalOutputDir"
}
$resolvedEvidenceEpub = [IO.Path]::GetFullPath($EvidenceEpubPath)
$projectTmpRoot = [IO.Path]::GetFullPath((Join-Path $projectRoot '_tmp'))
$projectTmpPrefix = $projectTmpRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedEvidenceEpub.StartsWith($projectTmpPrefix, [StringComparison]::OrdinalIgnoreCase) -or
    -not (Test-Path -LiteralPath $resolvedEvidenceEpub -PathType Leaf) -or
    [IO.Path]::GetExtension($resolvedEvidenceEpub) -ine '.epub') {
    throw "EvidenceEpubPath must be an existing diagnostic EPUB under: $projectTmpRoot"
}

$draftRoot = [IO.Path]::GetFullPath((Join-Path $finalOutputDir 'tmp\jp-inline-image-recovery'))
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $draftRoot ('draft-' + (Get-Date).ToString('yyyyMMdd-HHmmss-fff'))
}
$resolvedOutputDir = [IO.Path]::GetFullPath($OutputDir)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedOutputDir.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must be inside: $draftRoot"
}
if (Test-Path -LiteralPath $resolvedOutputDir) { throw "Draft directory already exists: $resolvedOutputDir" }

$targets = New-Object System.Collections.Generic.List[object]
$seenTargets = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
for ($i = 0; $i -lt $TargetJpIds.Count; $i++) {
    $jpId = [string]$TargetJpIds[$i]
    $cnId = [string]$CnEvidenceIds[$i]
    if (-not $seenTargets.Add($jpId)) { throw "Duplicate target JP ID: $jpId" }
    if (-not $blocks.ById.ContainsKey($jpId) -or [string]$blocks.ById[$jpId].Lang -ne 'JP') {
        throw "Target is not a JP block: $jpId"
    }
    if (-not $blocks.ById.ContainsKey($cnId) -or [string]$blocks.ById[$cnId].Lang -ne 'CN') {
        throw "CN evidence is not a CN block: $cnId"
    }
    $jpRow = $blocks.ById[$jpId]
    $cnRow = $blocks.ById[$cnId]
    $matchingMappings = @($mappings | Where-Object {
        if (-not $_.jp_start -or -not $_.cn_start) { return $false }
        $jpStart = [int]$blocks.ById[[string]$_.jp_start].Index
        $jpEnd = [int]$blocks.ById[[string]$_.jp_end].Index
        $cnStart = [int]$blocks.ById[[string]$_.cn_start].Index
        $cnEnd = [int]$blocks.ById[[string]$_.cn_end].Index
        return ([int]$jpRow.Index -ge $jpStart -and [int]$jpRow.Index -le $jpEnd -and
            [int]$cnRow.Index -ge $cnStart -and [int]$cnRow.Index -le $cnEnd)
    })
    if ($matchingMappings.Count -ne 1 -or [string]$matchingMappings[0].disposition -ne 'keep') {
        throw "Target JP and CN evidence must occur together in exactly one completed keep mapping: $jpId / $cnId"
    }
    $targets.Add([ordered]@{
        ordinal = $i + 1
        jp_id = $jpId
        jp_index = [int]$jpRow.Index
        old_text = [string]$jpRow.Content
        old_text_sha256 = Get-StringSha256 -Text ([string]$jpRow.Content)
        cn_evidence_id = $cnId
        cn_evidence_index = [int]$cnRow.Index
        cn_evidence_text = [string]$cnRow.Content
        cn_evidence_sha256 = Get-StringSha256 -Text ([string]$cnRow.Content)
        mapping_job_id = [string]$matchingMappings[0].job_id
        mapping_seq = [int]$matchingMappings[0].seq
        mapping_jp_start = [string]$matchingMappings[0].jp_start
        mapping_jp_end = [string]$matchingMappings[0].jp_end
        mapping_cn_start = [string]$matchingMappings[0].cn_start
        mapping_cn_end = [string]$matchingMappings[0].cn_end
        image_entry_path = Normalize-ArchiveEntryPath -Path ([string]$TargetImageEntryPaths[$i])
    }) | Out-Null
}

$sourceHashBefore = Get-FileSha256 -Path $resolvedSourceEbook
$evidenceHashBefore = Get-FileSha256 -Path $resolvedEvidenceEpub
$imagesDir = Join-Path $resolvedOutputDir 'images'
New-Item -ItemType Directory -Force -Path $imagesDir | Out-Null
$imageByEntry = @{}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($resolvedEvidenceEpub)
try {
    foreach ($target in $targets) {
        $entryPath = [string]$target.image_entry_path
        if ($imageByEntry.ContainsKey($entryPath)) { continue }
        $entry = $archive.GetEntry($entryPath)
        if ($null -eq $entry -or $entry.Length -le 0) { throw "Missing or empty EPUB image entry: $entryPath" }
        $name = '{0:000}-{1}' -f ($imageByEntry.Count + 1), [IO.Path]::GetFileName($entryPath)
        $path = Join-Path $imagesDir $name
        $inputStream = $entry.Open()
        $outputStream = [IO.File]::Create($path)
        try { $inputStream.CopyTo($outputStream) }
        finally { $outputStream.Dispose(); $inputStream.Dispose() }
        $imageByEntry[$entryPath] = [ordered]@{
            epub_entry_path = $entryPath
            extracted_path = [IO.Path]::GetFullPath($path)
            archived_name = $name
            sha256 = Get-FileSha256 -Path $path
            bytes = [long](Get-Item -LiteralPath $path).Length
        }
    }
} catch {
    Remove-Item -LiteralPath $resolvedOutputDir -Recurse -Force -ErrorAction SilentlyContinue
    throw
} finally { $archive.Dispose() }
if ((Get-FileSha256 -Path $resolvedSourceEbook) -ne $sourceHashBefore -or
    (Get-FileSha256 -Path $resolvedEvidenceEpub) -ne $evidenceHashBefore) {
    Remove-Item -LiteralPath $resolvedOutputDir -Recurse -Force -ErrorAction SilentlyContinue
    throw 'Source evidence changed during draft creation.'
}

$manifestPath = Join-Path $resolvedOutputDir 'manifest.json'
$draftPath = Join-Path $resolvedOutputDir 'replacement.jsonl'
$manifest = [ordered]@{
    schema_version = 1
    draft_type = 'jp_inline_image_character_replacement'
    created_at = (Get-Date).ToString('o')
    book_id = [string]$book.book_id
    run_id = [string]$state.run_id
    alignment_dir = $resolvedAlignment
    blocks_path = [IO.Path]::GetFullPath([string]$state.blocks_path)
    blocks_sha256 = [string]$state.blocks_sha256
    state_completed = $true
    jp_paragraphs = $blocks.JP.Count
    cn_paragraphs = $blocks.CN.Count
    source_ebook_path = $resolvedSourceEbook
    source_ebook_sha256 = $sourceHashBefore
    evidence_epub_path = $resolvedEvidenceEpub
    evidence_epub_sha256 = $evidenceHashBefore
    evidence_reference = $EvidenceReference.Trim()
    merged_alignment_path = [IO.Path]::GetFullPath($mergedPath)
    merged_alignment_sha256 = Get-FileSha256 -Path $mergedPath
    targets = @($targets | ForEach-Object { $_ })
    images = @($imageByEntry.Values | ForEach-Object { $_ } | Sort-Object epub_entry_path)
    draft_path = [IO.Path]::GetFullPath($draftPath)
    editable_field = 'new_text'
    replacement_rule = 'INSERT_EXACTLY_ONE_IMAGE_CHARACTER_WITHIN_EXISTING_PARAGRAPH'
    previous_toolchain = $previousToolchain
    current_toolchain = $currentToolchain
}
Write-JsonAtomic -Path $manifestPath -Value $manifest
$manifestHash = Get-FileSha256 -Path $manifestPath
$draftRecords = @($targets | ForEach-Object {
    $image = $imageByEntry[[string]$_.image_entry_path]
    [ordered]@{
        schema_version = 1
        book_id = [string]$book.book_id
        run_id = [string]$state.run_id
        blocks_sha256 = [string]$state.blocks_sha256
        manifest_sha256 = $manifestHash
        ordinal = [int]$_.ordinal
        jp_id = [string]$_.jp_id
        jp_index = [int]$_.jp_index
        old_text = [string]$_.old_text
        old_text_sha256 = [string]$_.old_text_sha256
        cn_evidence_id = [string]$_.cn_evidence_id
        cn_evidence_index = [int]$_.cn_evidence_index
        cn_evidence_text = [string]$_.cn_evidence_text
        cn_evidence_sha256 = [string]$_.cn_evidence_sha256
        mapping_job_id = [string]$_.mapping_job_id
        mapping_seq = [int]$_.mapping_seq
        mapping_jp_start = [string]$_.mapping_jp_start
        mapping_jp_end = [string]$_.mapping_jp_end
        mapping_cn_start = [string]$_.mapping_cn_start
        mapping_cn_end = [string]$_.mapping_cn_end
        image_entry_path = [string]$_.image_entry_path
        image_sha256 = [string]$image.sha256
        image_path = [string]$image.extracted_path
        replacement_origin = 'AGENT_VISUAL_DRAFT'
        new_text = ''
    }
})
Write-Utf8NoBom -Path $draftPath -Text ((@($draftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")

Write-Host ("Created JP inline image-character replacement draft: {0}" -f $draftPath)
Write-Host ("Manifest: {0}" -f $manifestPath)
Write-Host ("Targets: {0}; unique images: {1}." -f $targets.Count, $imageByEntry.Count)
Write-Host 'Fill only new_text. Each new value must differ from old_text by exactly one inserted image character.'
