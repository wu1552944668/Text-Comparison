[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$TargetJpIds,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$TargetImageEntryPaths,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$CnEvidenceIds,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EvidenceReference,
    [string]$OutputDir
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Normalize-EntryPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $normalized = $Path.Trim().Replace('\', '/')
    if ([string]::IsNullOrWhiteSpace($normalized) -or $normalized.StartsWith('/') -or
        $normalized -match '(^|/)\.\.(/|$)' -or $normalized -notmatch '(?i)\.(jpe?g|png|gif|webp)$') {
        throw "Invalid EPUB image entry path: $Path"
    }
    return $normalized
}

function Get-MappingRecords {
    param([Parameter(Mandatory = $true)][string]$BatchesDir)
    $records = New-Object System.Collections.Generic.List[object]
    foreach ($file in @(Get-ChildItem -LiteralPath $BatchesDir -File -Filter '*.mapping.jsonl' -ErrorAction SilentlyContinue)) {
        foreach ($record in @(Get-JsonlRecords -Path $file.FullName)) { $records.Add($record) | Out-Null }
    }
    return @($records | ForEach-Object { $_ })
}

function Resolve-BookFile {
    param(
        [Parameter(Mandatory = $true)][string]$RecordedPath,
        [Parameter(Mandatory = $true)][string]$FallbackPath
    )
    if (Test-Path -LiteralPath $FallbackPath -PathType Leaf) { return [IO.Path]::GetFullPath($FallbackPath) }
    if (Test-Path -LiteralPath $RecordedPath -PathType Leaf) { return [IO.Path]::GetFullPath($RecordedPath) }
    throw "Required book file is missing: $RecordedPath"
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'This draft entry is for an unfinished alignment.' }
$projectRoot = Split-Path -Parent $scriptDir
$bookRoot = Split-Path -Parent $resolvedAlignment
if ([IO.Path]::GetFileName($resolvedAlignment) -cne 'alignment' -or
    [IO.Path]::GetFullPath((Split-Path -Parent $resolvedAlignment)) -cne [IO.Path]::GetFullPath($bookRoot)) {
    throw 'The requested alignment directory is not the alignment child of this book.'
}
$finalOutputRoot = [IO.Path]::GetFullPath([string]$book.final_output_dir)
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) { throw 'book.json does not describe the requested alignment directory.' }
$blocksPath = Resolve-BookFile -RecordedPath ([string]$state.blocks_path) -FallbackPath (Join-Path (Split-Path -Parent $resolvedAlignment) 'working\blocks.tsv')
if ((Get-FileSha256 -Path $blocksPath) -ne [string]$state.blocks_sha256 -or
    (Get-FileSha256 -Path $blocksPath) -ne [string]$book.blocks_sha256) {
    throw 'blocks.tsv does not match the active alignment.'
}
if ((Get-FileSha256 -Path (Resolve-BookFile -RecordedPath ([string]$state.config_path) -FallbackPath (Join-Path $projectRoot 'TXT对照生成\alignment_config.json'))) -ne [string]$state.config_sha256) {
    throw 'alignment_config.json does not match the active alignment.'
}
if ($TargetJpIds.Count -lt 1 -or $TargetJpIds.Count -gt 20 -or
    $TargetImageEntryPaths.Count -ne $TargetJpIds.Count -or $CnEvidenceIds.Count -ne $TargetJpIds.Count) {
    throw 'Provide 1-20 equally sized target JP, image-entry, and CN-evidence arrays.'
}
if ([string]::IsNullOrWhiteSpace($EvidenceReference.Trim())) { throw 'EvidenceReference cannot be empty.' }

$blocks = Get-BlocksData -BlocksPath $blocksPath
$mappingRecords = @(Get-MappingRecords -BatchesDir (Join-Path $resolvedAlignment 'batches'))
$resolvedEpub = [IO.Path]::GetFullPath($EpubPath)
$outputRoot = $finalOutputRoot
Assert-BookEpubEvidencePath -EpubPath $resolvedEpub -OutputDir $outputRoot
if (-not (Test-Path -LiteralPath $resolvedEpub -PathType Leaf) -or
    [IO.Path]::GetExtension($resolvedEpub) -notin @('.epub', '.azw3')) {
    throw "EpubPath must be an existing EPUB/AZW3 copy in the book output root: $outputRoot"
}

$draftRoot = [IO.Path]::GetFullPath((Join-Path $outputRoot 'tmp\jp-inline-image-recovery'))
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $draftRoot ('draft-' + (Get-Date).ToString('yyyyMMdd-HHmmss-fff'))
}
$resolvedOutput = [IO.Path]::GetFullPath($OutputDir)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedOutput.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputDir must be inside: $draftRoot"
}
if (Test-Path -LiteralPath $resolvedOutput) { throw "Draft directory already exists: $resolvedOutput" }

$targets = New-Object System.Collections.Generic.List[object]
$seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
for ($i = 0; $i -lt $TargetJpIds.Count; $i++) {
    $jpId = [string]$TargetJpIds[$i]
    $cnId = [string]$CnEvidenceIds[$i]
    if (-not $seen.Add($jpId)) { throw "Duplicate target JP ID: $jpId" }
    if (-not $blocks.ById.ContainsKey($jpId) -or [string]$blocks.ById[$jpId].Lang -ne 'JP') { throw "Target is not a JP block: $jpId" }
    if (-not $blocks.ById.ContainsKey($cnId) -or [string]$blocks.ById[$cnId].Lang -ne 'CN') { throw "Evidence is not a CN block: $cnId" }
    $jpRow = $blocks.ById[$jpId]
    $cnRow = $blocks.ById[$cnId]
    $historical = [int]$jpRow.Index -lt [int]$state.jp_next_index
    $mapping = $null
    if ($historical) {
        $matches = @($mappingRecords | Where-Object {
            if (-not $_.jp_start -or -not $_.jp_end -or -not $_.cn_start -or -not $_.cn_end) { return $false }
            $jpStart = [int]$blocks.ById[[string]$_.jp_start].Index
            $jpEnd = [int]$blocks.ById[[string]$_.jp_end].Index
            $cnStart = [int]$blocks.ById[[string]$_.cn_start].Index
            $cnEnd = [int]$blocks.ById[[string]$_.cn_end].Index
            return ([int]$jpRow.Index -ge $jpStart -and [int]$jpRow.Index -le $jpEnd -and
                [int]$cnRow.Index -ge $cnStart -and [int]$cnRow.Index -le $cnEnd)
        })
        if ($matches.Count -ne 1 -or [string]$matches[0].disposition -ne 'keep') {
            throw "Historical target must be covered by exactly one keep mapping: $jpId / $cnId"
        }
        $mapping = $matches[0]
    } elseif ([int]$cnRow.Index -lt [int]$state.cn_next_index) {
        throw "An uncommitted JP target cannot use committed CN evidence: $jpId / $cnId"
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
        historical = $historical
        mapping_job_id = if ($mapping) { [string]$mapping.job_id } else { $null }
        mapping_seq = if ($mapping) { [int]$mapping.seq } else { $null }
        mapping_jp_start = if ($mapping) { [string]$mapping.jp_start } else { $null }
        mapping_jp_end = if ($mapping) { [string]$mapping.jp_end } else { $null }
        mapping_cn_start = if ($mapping) { [string]$mapping.cn_start } else { $null }
        mapping_cn_end = if ($mapping) { [string]$mapping.cn_end } else { $null }
        image_entry_path = Normalize-EntryPath -Path ([string]$TargetImageEntryPaths[$i])
    }) | Out-Null
}

$epubHash = Get-FileSha256 -Path $resolvedEpub
$imagesDir = Join-Path $resolvedOutput 'images'
New-Item -ItemType Directory -Force -Path $imagesDir | Out-Null
$imageByEntry = [ordered]@{}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($resolvedEpub)
try {
    foreach ($target in $targets) {
        $entryPath = [string]$target.image_entry_path
        if ($imageByEntry.Contains($entryPath)) { continue }
        $entry = $archive.GetEntry($entryPath)
        if ($null -eq $entry -or $entry.Length -le 0) { throw "Missing or empty EPUB image entry: $entryPath" }
        $name = '{0:000}-{1}' -f ($imageByEntry.Count + 1), [IO.Path]::GetFileName($entryPath)
        $path = Join-Path $imagesDir $name
        $input = $entry.Open(); $output = [IO.File]::Create($path)
        try { $input.CopyTo($output) } finally { $output.Dispose(); $input.Dispose() }
        $imageByEntry[$entryPath] = [ordered]@{
            epub_entry_path = $entryPath
            extracted_path = [IO.Path]::GetFullPath($path)
            archived_name = $name
            sha256 = Get-FileSha256 -Path $path
            bytes = [long](Get-Item -LiteralPath $path).Length
        }
    }
} catch {
    Remove-Item -LiteralPath $resolvedOutput -Recurse -Force -ErrorAction SilentlyContinue
    throw
} finally { $archive.Dispose() }
if ((Get-FileSha256 -Path $resolvedEpub) -ne $epubHash) {
    Remove-Item -LiteralPath $resolvedOutput -Recurse -Force -ErrorAction SilentlyContinue
    throw 'EPUB changed during draft creation.'
}

$manifestPath = Join-Path $resolvedOutput 'manifest.json'
$draftPath = Join-Path $resolvedOutput 'replacement.jsonl'
$manifest = [ordered]@{
    schema_version = 1
    draft_type = 'jp_inline_image_character_replacement_unfinished'
    created_at = (Get-Date).ToString('o')
    book_id = [string]$book.book_id
    run_id = [string]$state.run_id
    alignment_dir = $resolvedAlignment
    blocks_path = $blocksPath
    blocks_sha256 = [string]$state.blocks_sha256
    state_completed = $false
    current_job_id = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
    jp_paragraphs = $blocks.JP.Count
    cn_paragraphs = $blocks.CN.Count
    epub_path = $resolvedEpub
    epub_sha256 = $epubHash
    evidence_reference = $EvidenceReference.Trim()
    targets = @($targets | ForEach-Object { $_ })
    images = @($imageByEntry.Values | ForEach-Object { $_ })
    draft_path = [IO.Path]::GetFullPath($draftPath)
    editable_field = 'new_text'
    replacement_rule = 'INSERT_OR_SUBSTITUTE_EXACTLY_ONE_IMAGE_CHARACTER_WITHIN_EXISTING_PARAGRAPH'
}
Write-JsonAtomic -Path $manifestPath -Value $manifest
$manifestHash = Get-FileSha256 -Path $manifestPath
$records = @($targets | ForEach-Object {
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
        historical = [bool]$_.historical
        mapping_job_id = $_.mapping_job_id
        mapping_seq = $_.mapping_seq
        mapping_jp_start = $_.mapping_jp_start
        mapping_jp_end = $_.mapping_jp_end
        mapping_cn_start = $_.mapping_cn_start
        mapping_cn_end = $_.mapping_cn_end
        image_entry_path = [string]$_.image_entry_path
        image_sha256 = [string]$image.sha256
        image_path = [string]$image.extracted_path
        replacement_origin = 'AGENT_VISUAL_DRAFT'
        new_text = ''
    }
})
Write-Utf8NoBom -Path $draftPath -Text ((@($records | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
Write-Host ("Created unfinished JP inline replacement draft: {0}" -f $draftPath)
Write-Host ("Targets: {0}; unique images: {1}; EPUB SHA256: {2}" -f $targets.Count, $imageByEntry.Count, $epubHash)
Write-Host 'Fill only new_text after visually checking every extracted image twice. The reviewed change may insert one image character or correct one existing image character.'
