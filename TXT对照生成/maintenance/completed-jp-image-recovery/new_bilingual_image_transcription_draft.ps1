[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$JpEpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$CnEpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$JpImageEntryPaths,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string[]]$CnImageEntryPaths,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$BeforeJpId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$BeforeCnId,
    [string]$OutputDir
)

$ErrorActionPreference = 'Stop'
$maintenanceDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$scriptDir = Split-Path -Parent (Split-Path -Parent $maintenanceDir)
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Normalize-EntryPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    $normalized = $Path.Trim().Replace('\', '/')
    if ([string]::IsNullOrWhiteSpace($normalized) -or $normalized.StartsWith('/') -or
        $normalized -match '(^|/)\.\.(/|$)' -or $normalized -notmatch '(?i)\.(jpe?g|png|webp|gif)$') {
        throw "Invalid EPUB image entry path: $Path"
    }
    return $normalized
}

function Get-ImageSha256FromEntry {
    param([Parameter(Mandatory = $true)][IO.Compression.ZipArchive]$Archive, [Parameter(Mandatory = $true)][string]$EntryPath)
    $entry = $Archive.GetEntry($EntryPath)
    if ($null -eq $entry -or $entry.Length -le 0) { throw "Missing or empty EPUB image entry: $EntryPath" }
    $sha = [Security.Cryptography.SHA256]::Create()
    $stream = $entry.Open()
    try { return ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() }
    finally { $stream.Dispose(); $sha.Dispose() }
}

function Extract-ImageEntry {
    param(
        [Parameter(Mandatory = $true)][IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][string]$Destination
    )
    $entry = $Archive.GetEntry($EntryPath)
    if ($null -eq $entry -or $entry.Length -le 0) { throw "Missing or empty EPUB image entry: $EntryPath" }
    $inputStream = $entry.Open()
    $outputStream = [IO.File]::Create($Destination)
    try { $inputStream.CopyTo($outputStream) }
    finally { $outputStream.Dispose(); $inputStream.Dispose() }
    return [ordered]@{
        entry_path = $EntryPath
        extracted_path = [IO.Path]::GetFullPath($Destination)
        sha256 = Get-FileSha256 -Path $Destination
        bytes = [long](Get-Item -LiteralPath $Destination).Length
    }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$state = Read-JsonFile -Path (Join-Path $resolvedAlignment 'state.json')
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments must first use reopen_completed_alignment.ps1.' }
if ($state.current_job_id) { throw 'Bilingual image source recovery requires current_job_id = null.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) { throw 'alignment_config.json changed after initialization.' }

$bookRoot = Split-Path -Parent $resolvedAlignment
$book = Read-JsonFile -Path (Join-Path $bookRoot 'book.json')
$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) { throw 'book.json alignment_dir mismatch.' }
$resolvedJpEpub = [IO.Path]::GetFullPath($JpEpubPath)
$resolvedCnEpub = [IO.Path]::GetFullPath($CnEpubPath)
foreach ($path in @($resolvedJpEpub, $resolvedCnEpub)) {
    if ((Split-Path -Parent $path) -ne $finalOutputDir -or -not (Test-Path -LiteralPath $path -PathType Leaf) -or
        [IO.Path]::GetExtension($path) -ine '.epub') {
        throw "Bilingual source EPUB must be an existing copy in the book output root: $path"
    }
}
$oldJpInput = [string]$book.jp_input.copied_path
$oldCnInput = [string]$book.cn_input.copied_path
foreach ($path in @($oldJpInput, $oldCnInput)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Frozen input is missing: $path" }
}
if ((Get-FileSha256 -Path $oldJpInput) -ne [string]$book.jp_input.sha256 -or
    (Get-FileSha256 -Path $oldCnInput) -ne [string]$book.cn_input.sha256) { throw 'Frozen input hash mismatch.' }
foreach ($source in @([string]$book.jp_input.source_path, [string]$book.cn_input.source_path)) {
    if (-not (Test-Path -LiteralPath $source -PathType Leaf)) { throw "Converted source is missing: $source" }
}
if ((Get-FileSha256 -Path $oldJpInput) -ne (Get-FileSha256 -Path ([string]$book.jp_input.source_path)) -or
    (Get-FileSha256 -Path $oldCnInput) -ne (Get-FileSha256 -Path ([string]$book.cn_input.source_path))) {
    throw 'Frozen inputs and converted source files differ.'
}

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
foreach ($spec in @(
    [ordered]@{ id = $BeforeJpId; lang = 'JP'; next = [int]$state.jp_next_index; end = [int]$state.jp_end_index },
    [ordered]@{ id = $BeforeCnId; lang = 'CN'; next = [int]$state.cn_next_index; end = [int]$state.cn_end_index }
)) {
    if (-not $blocks.ById.ContainsKey([string]$spec.id) -or [string]$blocks.ById[[string]$spec.id].Lang -ne [string]$spec.lang) {
        throw "Insertion boundary is not a frozen $($spec.lang) block: $($spec.id)"
    }
    $index = [int]$blocks.ById[[string]$spec.id].Index
    if ($index -lt [int]$spec.next -or $index -gt [int]$spec.end) {
        throw "Insertion boundary must be uncommitted and inside the active $($spec.lang) range: $($spec.id)"
    }
}
if ($JpImageEntryPaths.Count -lt 1 -or $JpImageEntryPaths.Count -gt 20 -or
    $CnImageEntryPaths.Count -ne $JpImageEntryPaths.Count) {
    throw 'JP and CN image entry lists must have the same count between 1 and 20.'
}
$jpEntries = @($JpImageEntryPaths | ForEach-Object { Normalize-EntryPath -Path $_ })
$cnEntries = @($CnImageEntryPaths | ForEach-Object { Normalize-EntryPath -Path $_ })
if (@($jpEntries | Select-Object -Unique).Count -ne $jpEntries.Count -or @($cnEntries | Select-Object -Unique).Count -ne $cnEntries.Count) {
    throw 'Duplicate image entry paths are not allowed.'
}

$draftRoot = [IO.Path]::GetFullPath((Join-Path $finalOutputDir 'tmp\jp-cn-image-recovery'))
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $OutputDir = Join-Path $draftRoot ('draft-jp-{0:0000}-cn-{1:0000}-{2}' -f [int]$blocks.ById[$BeforeJpId].Index, [int]$blocks.ById[$BeforeCnId].Index, $stamp)
}
$resolvedOutputDir = [IO.Path]::GetFullPath($OutputDir)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedOutputDir.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw "OutputDir must be inside: $draftRoot" }
if (Test-Path -LiteralPath $resolvedOutputDir) { throw "Draft directory already exists and will not be overwritten: $resolvedOutputDir" }

$imagesRoot = Join-Path $resolvedOutputDir 'images'
$jpImagesDir = Join-Path $imagesRoot 'jp'
$cnImagesDir = Join-Path $imagesRoot 'cn'
New-Item -ItemType Directory -Force -Path $jpImagesDir, $cnImagesDir | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
$jpArchive = [IO.Compression.ZipFile]::OpenRead($resolvedJpEpub)
$cnArchive = [IO.Compression.ZipFile]::OpenRead($resolvedCnEpub)
$imagePairs = New-Object System.Collections.Generic.List[object]
try {
    for ($i = 0; $i -lt $jpEntries.Count; $i++) {
        $jpLeaf = [IO.Path]::GetFileName($jpEntries[$i])
        $cnLeaf = [IO.Path]::GetFileName($cnEntries[$i])
        $jpPath = Join-Path $jpImagesDir ('{0:000}-{1}' -f ($i + 1), $jpLeaf)
        $cnPath = Join-Path $cnImagesDir ('{0:000}-{1}' -f ($i + 1), $cnLeaf)
        $jpRecord = Extract-ImageEntry -Archive $jpArchive -EntryPath $jpEntries[$i] -Destination $jpPath
        $cnRecord = Extract-ImageEntry -Archive $cnArchive -EntryPath $cnEntries[$i] -Destination $cnPath
        $imagePairs.Add([ordered]@{
            page_order = $i + 1
            jp_entry_path = $jpRecord.entry_path
            jp_extracted_path = $jpRecord.extracted_path
            jp_sha256 = $jpRecord.sha256
            jp_bytes = $jpRecord.bytes
            cn_entry_path = $cnRecord.entry_path
            cn_extracted_path = $cnRecord.extracted_path
            cn_sha256 = $cnRecord.sha256
            cn_bytes = $cnRecord.bytes
        }) | Out-Null
    }
} finally { $jpArchive.Dispose(); $cnArchive.Dispose() }

$manifestPath = Join-Path $resolvedOutputDir 'manifest.json'
$draftPath = Join-Path $resolvedOutputDir 'transcription.jsonl'
$manifest = [ordered]@{
    schema_version = 1
    draft_type = 'jp_cn_image_transcription'
    created_at = (Get-Date).ToString('o')
    book_id = [string]$book.book_id
    run_id = [string]$state.run_id
    alignment_dir = $resolvedAlignment
    blocks_path = [IO.Path]::GetFullPath([string]$state.blocks_path)
    blocks_sha256 = [string]$state.blocks_sha256
    jp_epub_path = $resolvedJpEpub
    jp_epub_sha256 = Get-FileSha256 -Path $resolvedJpEpub
    cn_epub_path = $resolvedCnEpub
    cn_epub_sha256 = Get-FileSha256 -Path $resolvedCnEpub
    before_jp_id = $BeforeJpId
    before_jp_index = [int]$blocks.ById[$BeforeJpId].Index
    before_jp_sha256 = Get-StringSha256 -Text ([string]$blocks.ById[$BeforeJpId].Content)
    before_cn_id = $BeforeCnId
    before_cn_index = [int]$blocks.ById[$BeforeCnId].Index
    before_cn_sha256 = Get-StringSha256 -Text ([string]$blocks.ById[$BeforeCnId].Content)
    images = @($imagePairs | ForEach-Object { $_ })
    draft_path = [IO.Path]::GetFullPath($draftPath)
    editable_fields = @('jp_paragraphs', 'cn_paragraphs')
    transcription_origin = 'AGENT_BILINGUAL_VISUAL_DRAFT'
}
Write-JsonAtomic -Path $manifestPath -Value $manifest
$manifestHash = Get-FileSha256 -Path $manifestPath
$records = @($imagePairs | ForEach-Object {
    [ordered]@{
        schema_version = 1
        book_id = [string]$book.book_id
        run_id = [string]$state.run_id
        blocks_sha256 = [string]$state.blocks_sha256
        manifest_sha256 = $manifestHash
        before_jp_id = $BeforeJpId
        before_cn_id = $BeforeCnId
        before_jp_index = [int]$blocks.ById[$BeforeJpId].Index
        before_cn_index = [int]$blocks.ById[$BeforeCnId].Index
        page_order = [int]$_.page_order
        jp_entry_path = [string]$_.jp_entry_path
        jp_image_sha256 = [string]$_.jp_sha256
        jp_image_path = [string]$_.jp_extracted_path
        cn_entry_path = [string]$_.cn_entry_path
        cn_image_sha256 = [string]$_.cn_sha256
        cn_image_path = [string]$_.cn_extracted_path
        transcription_origin = 'AGENT_BILINGUAL_VISUAL_DRAFT'
        jp_paragraphs = @()
        cn_paragraphs = @()
    }
})
$jsonLines = @($records | ForEach-Object { Convert-RecordToJsonLine -Record $_ })
Write-Utf8NoBom -Path $draftPath -Text (($jsonLines -join "`r`n") + "`r`n")
Write-Host ("Created bilingual image transcription draft: {0}" -f $draftPath)
Write-Host ("JP EPUB SHA256: {0}" -f $manifest.jp_epub_sha256)
Write-Host ("CN EPUB SHA256: {0}" -f $manifest.cn_epub_sha256)
Write-Host ("Images: {0}; JP before {1}; CN before {2}." -f $imagePairs.Count, $BeforeJpId, $BeforeCnId)
Write-Host 'Fill only jp_paragraphs and cn_paragraphs. Keep one logical source paragraph per array item; do not split visual line wraps.'
