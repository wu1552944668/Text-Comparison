[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ImageDraftPath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ReviewedDraftSha256,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ReviewReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply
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

function Get-StreamSha256 {
    param([Parameter(Mandatory = $true)][IO.Stream]$Stream)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($Stream)) -replace '-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Get-ParagraphUnits {
    param([Parameter(Mandatory = $true)][string]$Text)
    $normalized = $Text -replace "\r\n", "`n" -replace "\r", "`n"
    $units = New-Object System.Collections.Generic.List[string]
    foreach ($rawLine in $normalized.Split("`n")) {
        $line = $rawLine.Trim() -replace "`t", ' '
        if (-not [string]::IsNullOrWhiteSpace($line)) { $units.Add($line) | Out-Null }
    }
    return @($units | ForEach-Object { $_ })
}

function Insert-ParagraphsBeforeIndex {
    param(
        [Parameter(Mandatory = $true)][string]$Text,
        [Parameter(Mandatory = $true)][int]$BeforeIndex,
        [Parameter(Mandatory = $true)][string[]]$Paragraphs
    )
    $newline = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $normalized = $Text -replace "\r\n", "`n" -replace "\r", "`n"
    $rawLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $normalized.Split("`n")) { $rawLines.Add($line) | Out-Null }
    $paragraphNumber = 0
    $rawInsertIndex = -1
    for ($i = 0; $i -lt $rawLines.Count; $i++) {
        if (-not [string]::IsNullOrWhiteSpace($rawLines[$i])) {
            $paragraphNumber++
            if ($paragraphNumber -eq $BeforeIndex) { $rawInsertIndex = $i; break }
        }
    }
    if ($rawInsertIndex -lt 0) { throw "Could not locate paragraph $BeforeIndex in frozen source." }
    for ($i = 0; $i -lt $Paragraphs.Count; $i++) { $rawLines.Insert($rawInsertIndex + $i, $Paragraphs[$i]) }
    return (@($rawLines | ForEach-Object { $_ }) -join $newline)
}

function Assert-OldRowsPreserved {
    param(
        [Parameter(Mandatory = $true)][object[]]$OldRows,
        [Parameter(Mandatory = $true)][object[]]$NewRows,
        [Parameter(Mandatory = $true)][int]$BeforeIndex,
        [Parameter(Mandatory = $true)][string]$Lang
    )
    $oldIndex = 0
    $newIndex = 0
    $inserted = New-Object System.Collections.Generic.List[object]
    while ($oldIndex -lt $OldRows.Count) {
        if ($newIndex -ge $NewRows.Count) { throw "$Lang recovered source ended before old paragraph $($oldIndex + 1)." }
        if ([string]$OldRows[$oldIndex].Content -ceq [string]$NewRows[$newIndex].Content) {
            $oldIndex++; $newIndex++; continue
        }
        $start = $newIndex
        while ($newIndex -lt $NewRows.Count -and [string]$OldRows[$oldIndex].Content -cne [string]$NewRows[$newIndex].Content) { $newIndex++ }
        if ($newIndex -ge $NewRows.Count) { throw "$Lang recovered source does not preserve old paragraph $($oldIndex + 1)." }
        foreach ($row in @($NewRows[$start..($newIndex - 1)])) { $inserted.Add($row) | Out-Null }
    }
    if ($newIndex -lt $NewRows.Count) { foreach ($row in @($NewRows[$newIndex..($NewRows.Count - 1)])) { $inserted.Add($row) | Out-Null } }
    if ($inserted.Count -lt 1) { throw "$Lang recovered source contains no new paragraph." }
    foreach ($row in $inserted) {
        if ([int]$row.Index -lt $BeforeIndex - $inserted.Count -or [int]$row.Index -gt $BeforeIndex + $inserted.Count) {
            throw "$Lang recovered insertion is outside the expected boundary."
        }
    }
    return @($inserted | ForEach-Object { $_ })
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments must first use the completed-run maintenance entry.' }
if ($state.current_job_id) { throw 'Bilingual image source recovery requires current_job_id = null.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) { throw 'alignment_config.json changed after initialization.' }
if ([string]::IsNullOrWhiteSpace($ReviewReference.Trim())) { throw 'ReviewReference cannot be empty.' }

$resolvedDraft = [IO.Path]::GetFullPath($ImageDraftPath)
$draftRoot = [IO.Path]::GetFullPath((Join-Path ([string]$book.final_output_dir) 'tmp\jp-cn-image-recovery'))
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedDraft.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetFileName($resolvedDraft) -ine 'transcription.jsonl' -or
    -not (Test-Path -LiteralPath $resolvedDraft -PathType Leaf)) {
    throw "ImageDraftPath must be an existing transcription.jsonl under: $draftRoot"
}
$reviewedHash = $ReviewedDraftSha256.ToLowerInvariant()
if ((Get-FileSha256 -Path $resolvedDraft) -ne $reviewedHash) { throw 'The bilingual image draft does not match the reviewed SHA256.' }
$draftDir = Split-Path -Parent $resolvedDraft
$manifestPath = Join-Path $draftDir 'manifest.json'
$manifest = Read-JsonFile -Path $manifestPath
$manifestHash = Get-FileSha256 -Path $manifestPath
if ([int]$manifest.schema_version -ne 1 -or [string]$manifest.draft_type -cne 'jp_cn_image_transcription' -or
    [string]$manifest.book_id -cne [string]$book.book_id -or [string]$manifest.run_id -cne [string]$state.run_id -or
    [string]$manifest.blocks_sha256 -cne [string]$state.blocks_sha256 -or
    [IO.Path]::GetFullPath([string]$manifest.alignment_dir) -ne $resolvedAlignment -or
    [IO.Path]::GetFullPath([string]$manifest.draft_path) -ne $resolvedDraft -or
    [string]$manifest.transcription_origin -cne 'AGENT_BILINGUAL_VISUAL_DRAFT') {
    throw 'The bilingual image manifest does not match the active book and run.'
}
$jpEpubPath = [IO.Path]::GetFullPath([string]$manifest.jp_epub_path)
$cnEpubPath = [IO.Path]::GetFullPath([string]$manifest.cn_epub_path)
$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
foreach ($path in @($jpEpubPath, $cnEpubPath)) {
    if ((Split-Path -Parent $path) -ne $finalOutputDir -or -not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Bilingual source EPUB is missing or outside output root: $path" }
}
if ((Get-FileSha256 -Path $jpEpubPath) -ne [string]$manifest.jp_epub_sha256 -or
    (Get-FileSha256 -Path $cnEpubPath) -ne [string]$manifest.cn_epub_sha256) { throw 'Source EPUB hash changed after draft creation.' }

$oldBlocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
foreach ($spec in @(
    [ordered]@{ id = [string]$manifest.before_jp_id; lang = 'JP'; index = [int]$manifest.before_jp_index; sha = [string]$manifest.before_jp_sha256; next = [int]$state.jp_next_index },
    [ordered]@{ id = [string]$manifest.before_cn_id; lang = 'CN'; index = [int]$manifest.before_cn_index; sha = [string]$manifest.before_cn_sha256; next = [int]$state.cn_next_index }
)) {
    if (-not $oldBlocks.ById.ContainsKey($spec.id) -or [string]$oldBlocks.ById[$spec.id].Lang -ne $spec.lang -or
        [int]$oldBlocks.ById[$spec.id].Index -ne $spec.index -or
        (Get-StringSha256 -Text ([string]$oldBlocks.ById[$spec.id].Content)) -ne $spec.sha -or $spec.index -lt $spec.next) {
        throw "Bilingual insertion boundary changed or is already committed: $($spec.id)"
    }
}

$manifestImages = @($manifest.images)
$draftRecords = @(Get-JsonlRecords -Path $resolvedDraft)
if ($manifestImages.Count -lt 1 -or $manifestImages.Count -gt 20 -or $manifestImages.Count -ne $draftRecords.Count) { throw 'Bilingual image draft must contain exactly 1..20 image pairs.' }
$expectedProperties = @('schema_version','book_id','run_id','blocks_sha256','manifest_sha256','before_jp_id','before_cn_id','before_jp_index','before_cn_index','page_order','jp_entry_path','jp_image_sha256','jp_image_path','cn_entry_path','cn_image_sha256','cn_image_path','transcription_origin','jp_paragraphs','cn_paragraphs')
$jpParagraphs = New-Object System.Collections.Generic.List[string]
$cnParagraphs = New-Object System.Collections.Generic.List[string]
Add-Type -AssemblyName System.IO.Compression.FileSystem
$jpArchive = [IO.Compression.ZipFile]::OpenRead($jpEpubPath)
$cnArchive = [IO.Compression.ZipFile]::OpenRead($cnEpubPath)
try {
    for ($i = 0; $i -lt $manifestImages.Count; $i++) {
        $image = $manifestImages[$i]; $record = $draftRecords[$i]
        $difference = @(Compare-Object -ReferenceObject ($expectedProperties | Sort-Object) -DifferenceObject (@($record.PSObject.Properties.Name) | Sort-Object))
        if ($difference.Count -ne 0) { throw "Bilingual draft line $($i + 1) changed immutable fields." }
        if ([int]$record.schema_version -ne 1 -or [string]$record.book_id -cne [string]$book.book_id -or
            [string]$record.run_id -cne [string]$state.run_id -or [string]$record.blocks_sha256 -cne [string]$state.blocks_sha256 -or
            [string]$record.manifest_sha256 -cne $manifestHash -or [int]$record.page_order -ne ($i + 1) -or
            [string]$record.transcription_origin -cne 'AGENT_BILINGUAL_VISUAL_DRAFT' -or
            [string]$record.before_jp_id -cne [string]$manifest.before_jp_id -or [string]$record.before_cn_id -cne [string]$manifest.before_cn_id) {
            throw "Immutable bilingual draft metadata changed on line $($i + 1)."
        }
        foreach ($side in @('jp','cn')) {
            $entryPath = [string]$record.("{0}_entry_path" -f $side)
            $imagePath = [IO.Path]::GetFullPath([string]$record.("{0}_image_path" -f $side))
            $imageHash = [string]$record.("{0}_image_sha256" -f $side)
            $imagesSideRoot = [IO.Path]::GetFullPath((Join-Path $draftDir ("images\{0}" -f $side)))
            $prefix = $imagesSideRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
            if (-not $imagePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $imagePath -PathType Leaf) -or
                (Get-FileSha256 -Path $imagePath) -ne $imageHash) { throw "Extracted $side image evidence changed on line $($i + 1)." }
            $archive = if ($side -eq 'jp') { $jpArchive } else { $cnArchive }
            $entry = $archive.GetEntry($entryPath)
            if ($null -eq $entry) { throw "Source EPUB no longer contains $side image entry: $entryPath" }
            $stream = $entry.Open(); try { $entryHash = Get-StreamSha256 -Stream $stream } finally { $stream.Dispose() }
            if ($entryHash -ne $imageHash) { throw "Source EPUB $side image hash changed on line $($i + 1)." }
        }
        foreach ($side in @('jp','cn')) {
            $values = @($record.("{0}_paragraphs" -f $side))
            if ($values.Count -lt 1) { throw "Bilingual image line $($i + 1) has no $side paragraphs." }
            foreach ($value in $values) {
                $text = [string]$value
                if ([string]::IsNullOrWhiteSpace($text) -or $text -cne $text.Trim() -or $text -match "[`r`n`t]") { throw "Invalid $side physical paragraph on line $($i + 1)." }
                if ($side -eq 'jp') { $jpParagraphs.Add($text) | Out-Null } else { $cnParagraphs.Add($text) | Out-Null }
            }
        }
    }
} finally { $jpArchive.Dispose(); $cnArchive.Dispose() }
if ($jpParagraphs.Count -lt 1 -or $jpParagraphs.Count -gt 300 -or $cnParagraphs.Count -lt 1 -or $cnParagraphs.Count -gt 300) { throw 'Bilingual transcription must contain 1..300 JP and 1..300 CN paragraphs.' }

$oldJpText = [IO.File]::ReadAllText([string]$book.jp_input.copied_path, [Text.Encoding]::UTF8)
$oldCnText = [IO.File]::ReadAllText([string]$book.cn_input.copied_path, [Text.Encoding]::UTF8)
$oldJpUnits = @(Get-ParagraphUnits -Text $oldJpText); $oldCnUnits = @(Get-ParagraphUnits -Text $oldCnText)
if ($oldJpUnits.Count -ne $oldBlocks.JP.Count -or $oldCnUnits.Count -ne $oldBlocks.CN.Count) { throw 'Frozen source paragraph counts differ from blocks.tsv.' }
for ($i = 0; $i -lt $oldJpUnits.Count; $i++) { if ([string]$oldJpUnits[$i] -cne [string]$oldBlocks.JP[$i].Content) { throw "Frozen JP source differs at paragraph $($i + 1)." } }
for ($i = 0; $i -lt $oldCnUnits.Count; $i++) { if ([string]$oldCnUnits[$i] -cne [string]$oldBlocks.CN[$i].Content) { throw "Frozen CN source differs at paragraph $($i + 1)." } }

$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('jp-cn-source-recovery-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'; $stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null
$recoveredJpText = Insert-ParagraphsBeforeIndex -Text $oldJpText -BeforeIndex ([int]$manifest.before_jp_index) -Paragraphs @($jpParagraphs | ForEach-Object { $_ })
$recoveredCnText = Insert-ParagraphsBeforeIndex -Text $oldCnText -BeforeIndex ([int]$manifest.before_cn_index) -Paragraphs @($cnParagraphs | ForEach-Object { $_ })
$stageJpPath = Join-Path $stageInput ([IO.Path]::GetFileName([string]$book.jp_input.copied_path))
$stageCnPath = Join-Path $stageInput ([IO.Path]::GetFileName([string]$book.cn_input.copied_path))
Write-Utf8NoBom -Path $stageJpPath -Text $recoveredJpText
Write-Utf8NoBom -Path $stageCnPath -Text $recoveredCnText
$makeBlocks = Join-Path $scriptDir 'make_blocks.ps1'
& $makeBlocks -InputDir $stageInput -WorkingDir $stageWorking | Out-Null
$newBlocks = Get-BlocksData -BlocksPath (Join-Path $stageWorking 'blocks.tsv')
if ($newBlocks.JP.Count -ne $oldBlocks.JP.Count + $jpParagraphs.Count -or $newBlocks.CN.Count -ne $oldBlocks.CN.Count + $cnParagraphs.Count) { throw 'Recovered bilingual source counts are inconsistent.' }
$null = Assert-OldRowsPreserved -OldRows $oldBlocks.JP -NewRows $newBlocks.JP -BeforeIndex ([int]$manifest.before_jp_index) -Lang 'JP'
$null = Assert-OldRowsPreserved -OldRows $oldBlocks.CN -NewRows $newBlocks.CN -BeforeIndex ([int]$manifest.before_cn_index) -Lang 'CN'

$stateHashBefore = Get-FileSha256 -Path $statePath
$bookHashBefore = Get-FileSha256 -Path $bookPath
$oldBlocksPath = [string]$state.blocks_path
$oldJpPath = [string]$book.jp_input.copied_path; $oldCnPath = [string]$book.cn_input.copied_path
$oldJpSource = [string]$book.jp_input.source_path; $oldCnSource = [string]$book.cn_input.source_path
$oldBlocksHash = Get-FileSha256 -Path $oldBlocksPath
$oldJpHash = Get-FileSha256 -Path $oldJpPath; $oldCnHash = Get-FileSha256 -Path $oldCnPath
$newBlocksPath = Join-Path $stageWorking 'blocks.tsv'; $newBlocksHash = Get-FileSha256 -Path $newBlocksPath
$newJpHash = Get-FileSha256 -Path $stageJpPath; $newCnHash = Get-FileSha256 -Path $stageCnPath
$recoveryRecord = [ordered]@{
    action = 'bilingual_image_source_recovery'
    recovery_mode = 'jp_cn_image_transcription_draft'
    inserted_jp_count = $jpParagraphs.Count
    inserted_cn_count = $cnParagraphs.Count
    before_jp_id = [string]$manifest.before_jp_id
    before_cn_id = [string]$manifest.before_cn_id
    previous_jp_paragraphs = $oldBlocks.JP.Count
    current_jp_paragraphs = $newBlocks.JP.Count
    previous_cn_paragraphs = $oldBlocks.CN.Count
    current_cn_paragraphs = $newBlocks.CN.Count
    previous_blocks_sha256 = $oldBlocksHash
    current_blocks_sha256 = $newBlocksHash
    reviewed_draft_sha256 = $reviewedHash
    review_reference = $ReviewReference.Trim()
    source_revision_reason = $Reason.Trim()
}
Write-Host ("Validated bilingual image source recovery: JP +{0}; CN +{1}." -f $jpParagraphs.Count, $cnParagraphs.Count)
Write-Host ("Insert before JP {0}; CN {1}." -f $manifest.before_jp_id, $manifest.before_cn_id)
if (-not $Apply) {
    Write-Host 'No formal files were changed. Re-run with -Apply after reviewing both source ranges.'
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
    return
}

if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore -or
    (Get-FileSha256 -Path $oldBlocksPath) -ne $oldBlocksHash -or (Get-FileSha256 -Path $oldJpPath) -ne $oldJpHash -or
    (Get-FileSha256 -Path $oldCnPath) -ne $oldCnHash -or (Get-FileSha256 -Path $resolvedDraft) -ne $reviewedHash -or
    (Get-FileSha256 -Path $manifestPath) -ne $manifestHash -or (Get-FileSha256 -Path $jpEpubPath) -ne [string]$manifest.jp_epub_sha256 -or
    (Get-FileSha256 -Path $cnEpubPath) -ne [string]$manifest.cn_epub_sha256) {
    throw 'Bilingual source or reviewed evidence changed during recovery preparation.'
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') "bilingual-image-source-$stamp"
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$archived = New-Object System.Collections.Generic.List[object]
function Archive-File {
    param([string]$Path, [string]$Name)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $destination = Join-Path $revisionDir $Name
    Copy-Item -LiteralPath $Path -Destination $destination
    $archived.Add([ordered]@{ path = $Name; sha256 = Get-FileSha256 -Path $Path }) | Out-Null
}
Archive-File -Path $oldJpPath -Name 'jp_input.before.txt'; Archive-File -Path $oldCnPath -Name 'cn_input.before.txt'
if ([IO.Path]::GetFullPath($oldJpSource) -ne [IO.Path]::GetFullPath($oldJpPath)) { Archive-File -Path $oldJpSource -Name 'jp_source.before.txt' }
if ([IO.Path]::GetFullPath($oldCnSource) -ne [IO.Path]::GetFullPath($oldCnPath)) { Archive-File -Path $oldCnSource -Name 'cn_source.before.txt' }
Archive-File -Path $oldBlocksPath -Name 'blocks.before.tsv'; Archive-File -Path $statePath -Name 'state.before.json'; Archive-File -Path $bookPath -Name 'book.before.json'
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -PathType Leaf) { Archive-File -Path (Join-Path $resolvedAlignment 'BLOCKED.md') -Name 'BLOCKED.before.md' }
$evidenceArchive = Join-Path $revisionDir 'image_evidence'; New-Item -ItemType Directory -Force -Path $evidenceArchive | Out-Null
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $evidenceArchive 'manifest.json')
Copy-Item -LiteralPath $resolvedDraft -Destination (Join-Path $evidenceArchive 'transcription.jsonl')
Copy-Item -LiteralPath (Join-Path $draftDir 'images') -Destination (Join-Path $evidenceArchive 'images') -Recurse

Copy-Item -LiteralPath $stageJpPath -Destination $oldJpPath -Force; Copy-Item -LiteralPath $stageCnPath -Destination $oldCnPath -Force
Copy-Item -LiteralPath $stageJpPath -Destination $oldJpSource -Force; Copy-Item -LiteralPath $stageCnPath -Destination $oldCnSource -Force
Copy-Item -LiteralPath $newBlocksPath -Destination $oldBlocksPath -Force
if ((Get-FileSha256 -Path $oldJpPath) -ne $newJpHash -or (Get-FileSha256 -Path $oldCnPath) -ne $newCnHash -or (Get-FileSha256 -Path $oldBlocksPath) -ne $newBlocksHash) { throw 'Applied bilingual source hashes do not match staged files.' }

$book.jp_input.sha256 = Get-FileSha256 -Path $oldJpPath; $book.jp_input.paragraphs = $newBlocks.JP.Count
$book.cn_input.sha256 = Get-FileSha256 -Path $oldCnPath; $book.cn_input.paragraphs = $newBlocks.CN.Count
$book.blocks_sha256 = $newBlocksHash
$state.jp_end_index = $newBlocks.JP.Count; $state.cn_end_index = $newBlocks.CN.Count; $state.blocks_sha256 = $newBlocksHash
$state.current_job_id = $null; $state.current_job_path = $null; $state.completed = $false; $state.updated_at = (Get-Date).ToString('o')
$recoveryRecord.applied_at = (Get-Date).ToString('o'); $recoveryRecord.revision_dir = $revisionDir
$recoveryRecord.jp_epub_sha256 = [string]$manifest.jp_epub_sha256; $recoveryRecord.cn_epub_sha256 = [string]$manifest.cn_epub_sha256
if (@($state.PSObject.Properties.Name) -contains 'source_revisions') { $state.source_revisions = @(@($state.source_revisions) + $recoveryRecord) } else { $state | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($recoveryRecord) }
if (@($book.PSObject.Properties.Name) -contains 'source_revisions') { $book.source_revisions = @(@($book.source_revisions) + $recoveryRecord) } else { $book | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($recoveryRecord) }
$revisionManifest = [ordered]@{
    schema_version = 1; action = 'bilingual_image_source_recovery'; created_at = (Get-Date).ToString('o'); run_id = [string]$state.run_id
    reason = $Reason.Trim(); approval_reference = $ReviewReference.Trim(); source_revision = $recoveryRecord
    archived_files = @($archived | ForEach-Object { $_ }); reviewed_draft_sha256 = $reviewedHash; image_evidence_dir = $evidenceArchive
}
$revisionManifestPath = Join-Path $revisionDir 'bilingual-image-source-recovery.json'
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-JsonAtomic -Path $bookPath -Value $book; Write-JsonAtomic -Path $statePath -Value $state
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -PathType Leaf) { Remove-Item -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -Force }
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'bilingual_image_source_recovered' -Data ([ordered]@{
    run_id = [string]$state.run_id; revision_dir = $revisionDir; revision_manifest_sha256 = Get-FileSha256 -Path $revisionManifestPath
    jp_inserted = $jpParagraphs.Count; cn_inserted = $cnParagraphs.Count; jp_cursor = [int]$state.jp_next_index; cn_cursor = [int]$state.cn_next_index
    reviewed_draft_sha256 = $reviewedHash
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'source_recovered' -Message 'JP and CN image source recovery applied; create the replacement job.'
Write-Host ("Applied bilingual image source recovery: {0}" -f $revisionDir)
Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $state.jp_next_index, $state.cn_next_index)
Write-Host 'Run make_alignment_job.ps1 with the same AlignmentDir to create the replacement job.'
Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
