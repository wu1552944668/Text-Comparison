[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$DraftPath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ReviewedDraftSha256,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ReviewReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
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

function Get-FileSnapshot {
    param([Parameter(Mandatory = $true)][string[]]$Paths)
    $snapshot = @{}
    foreach ($path in $Paths) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required file is missing: $path" }
        $snapshot[[IO.Path]::GetFullPath($path)] = Get-FileSha256 -Path $path
    }
    return $snapshot
}

function Assert-FileSnapshot {
    param([Parameter(Mandatory = $true)][hashtable]$Snapshot)
    foreach ($path in $Snapshot.Keys) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileSha256 -Path $path) -ne [string]$Snapshot[$path]) {
            throw "File changed during inline replacement preparation: $path"
        }
    }
}

function Get-SingleInsertion {
    param(
        [Parameter(Mandatory = $true)][string]$OldText,
        [Parameter(Mandatory = $true)][string]$NewText
    )
    if ($NewText.Length -ne ($OldText.Length + 1)) { return $null }
    $prefixLength = 0
    while ($prefixLength -lt $OldText.Length -and $OldText[$prefixLength] -ceq $NewText[$prefixLength]) { $prefixLength++ }
    $suffixLength = $OldText.Length - $prefixLength
    if ($suffixLength -gt 0 -and
        $OldText.Substring($prefixLength) -cne $NewText.Substring($prefixLength + 1)) { return $null }
    return [ordered]@{
        offset = $prefixLength
        character = [string]$NewText[$prefixLength]
        prefix_sha256 = Get-StringSha256 -Text $OldText.Substring(0, $prefixLength)
        suffix_sha256 = Get-StringSha256 -Text $OldText.Substring($prefixLength)
    }
}

function Get-ToolchainSignature {
    param([object[]]$Entries)
    return (@($Entries | ForEach-Object {
        '{0}|{1}|{2}' -f [string]$_.name, [IO.Path]::GetFullPath([string]$_.path), [string]$_.sha256
    }) -join "`n")
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$activityPath = Join-Path $resolvedAlignment 'activity.jsonl'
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
foreach ($value in @($ReviewReference, $ApprovalReference, $Reason)) {
    if ([string]::IsNullOrWhiteSpace($value.Trim())) { throw 'ReviewReference, ApprovalReference, and Reason cannot be empty.' }
}

$oldBlocksPath = [IO.Path]::GetFullPath([string]$state.blocks_path)
$oldJpPath = [IO.Path]::GetFullPath([string]$book.jp_input.copied_path)
$oldSourcePath = [IO.Path]::GetFullPath([string]$book.jp_input.source_path)
$oldCnPath = [IO.Path]::GetFullPath([string]$book.cn_input.copied_path)
$oldBlocks = Get-BlocksData -BlocksPath $oldBlocksPath
if ((Get-FileSha256 -Path $oldJpPath) -ne [string]$book.jp_input.sha256 -or
    (Get-FileSha256 -Path $oldJpPath) -ne (Get-FileSha256 -Path $oldSourcePath)) {
    throw 'Frozen and converted JP sources do not match book.json.'
}
if ([int]$book.jp_input.paragraphs -ne $oldBlocks.JP.Count -or [int]$book.cn_input.paragraphs -ne $oldBlocks.CN.Count) {
    throw 'book.json paragraph counts do not match blocks.tsv.'
}

$resolvedDraft = [IO.Path]::GetFullPath($DraftPath)
$draftRoot = [IO.Path]::GetFullPath((Join-Path ([string]$book.final_output_dir) 'tmp\jp-inline-image-recovery'))
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedDraft.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetFileName($resolvedDraft) -ine 'replacement.jsonl' -or
    -not (Test-Path -LiteralPath $resolvedDraft -PathType Leaf)) {
    throw "DraftPath must be an existing replacement.jsonl under: $draftRoot"
}
$reviewedHash = $ReviewedDraftSha256.ToLowerInvariant()
if ((Get-FileSha256 -Path $resolvedDraft) -ne $reviewedHash) {
    throw 'The replacement draft does not match ReviewedDraftSha256.'
}
$draftDir = Split-Path -Parent $resolvedDraft
$manifestPath = Join-Path $draftDir 'manifest.json'
$manifest = Read-JsonFile -Path $manifestPath
$manifestHash = Get-FileSha256 -Path $manifestPath
if ([int]$manifest.schema_version -ne 1 -or [string]$manifest.draft_type -cne 'jp_inline_image_character_replacement' -or
    [string]$manifest.book_id -cne [string]$book.book_id -or [string]$manifest.run_id -cne [string]$state.run_id -or
    [string]$manifest.blocks_sha256 -cne [string]$state.blocks_sha256 -or
    [IO.Path]::GetFullPath([string]$manifest.alignment_dir) -ne $resolvedAlignment -or
    [IO.Path]::GetFullPath([string]$manifest.draft_path) -ne $resolvedDraft -or
    [string]$manifest.editable_field -cne 'new_text' -or
    [string]$manifest.replacement_rule -cne 'INSERT_EXACTLY_ONE_IMAGE_CHARACTER_WITHIN_EXISTING_PARAGRAPH') {
    throw 'The inline replacement manifest does not match the active completed run.'
}
$currentToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
if ((Get-ToolchainSignature -Entries @($manifest.previous_toolchain)) -cne (Get-ToolchainSignature -Entries @($state.toolchain)) -or
    (Get-ToolchainSignature -Entries @($manifest.current_toolchain)) -cne (Get-ToolchainSignature -Entries $currentToolchain)) {
    throw 'The previous or current alignment toolchain differs from the reviewed manifest.'
}
if ([int]$manifest.jp_paragraphs -ne $oldBlocks.JP.Count -or [int]$manifest.cn_paragraphs -ne $oldBlocks.CN.Count) {
    throw 'Paragraph counts changed after draft creation.'
}
$sourceEbookPath = [IO.Path]::GetFullPath([string]$manifest.source_ebook_path)
$evidenceEpubPath = [IO.Path]::GetFullPath([string]$manifest.evidence_epub_path)
$mergedPath = [IO.Path]::GetFullPath([string]$manifest.merged_alignment_path)
if ((Get-FileSha256 -Path $sourceEbookPath) -ne [string]$manifest.source_ebook_sha256 -or
    (Get-FileSha256 -Path $evidenceEpubPath) -ne [string]$manifest.evidence_epub_sha256 -or
    (Get-FileSha256 -Path $mergedPath) -ne [string]$manifest.merged_alignment_sha256) {
    throw 'Source ebook, evidence EPUB, or merged mapping changed after draft creation.'
}

$records = @(Get-JsonlRecords -Path $resolvedDraft)
$targets = @($manifest.targets)
if ($records.Count -lt 1 -or $records.Count -ne $targets.Count -or $records.Count -gt 20) {
    throw 'The replacement draft line count does not match its manifest.'
}
$imagesByEntry = @{}
foreach ($image in @($manifest.images)) { $imagesByEntry[[string]$image.epub_entry_path] = $image }
$mappings = @(Get-JsonlRecords -Path $mergedPath)
$replacements = New-Object System.Collections.Generic.List[object]
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($evidenceEpubPath)
try {
    for ($i = 0; $i -lt $records.Count; $i++) {
        $record = $records[$i]
        $target = $targets[$i]
        $entryPath = [string]$target.image_entry_path
        if (-not $imagesByEntry.ContainsKey($entryPath)) { throw "Manifest image is missing for target $($i + 1)." }
        $image = $imagesByEntry[$entryPath]
        $imagePath = [IO.Path]::GetFullPath([string]$image.extracted_path)
        if (-not (Test-Path -LiteralPath $imagePath -PathType Leaf) -or
            (Get-FileSha256 -Path $imagePath) -ne [string]$image.sha256) {
            throw "Extracted image evidence changed: $entryPath"
        }
        $entry = $archive.GetEntry($entryPath)
        if ($null -eq $entry) { throw "Evidence EPUB image entry is missing: $entryPath" }
        $stream = $entry.Open()
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $entryHash = ([BitConverter]::ToString($sha.ComputeHash($stream)) -replace '-', '').ToLowerInvariant() }
        finally { $sha.Dispose(); $stream.Dispose() }
        if ($entryHash -ne [string]$image.sha256) { throw "Evidence EPUB image hash changed: $entryPath" }

        $jpId = [string]$target.jp_id
        $cnId = [string]$target.cn_evidence_id
        if (-not $oldBlocks.ById.ContainsKey($jpId) -or -not $oldBlocks.ById.ContainsKey($cnId)) {
            throw "Target block disappeared: $jpId / $cnId"
        }
        $jpRow = $oldBlocks.ById[$jpId]
        $cnRow = $oldBlocks.ById[$cnId]
        $immutableMatches = (
            [int]$record.schema_version -eq 1 -and [string]$record.book_id -ceq [string]$book.book_id -and
            [string]$record.run_id -ceq [string]$state.run_id -and [string]$record.blocks_sha256 -ceq [string]$state.blocks_sha256 -and
            [string]$record.manifest_sha256 -ceq $manifestHash -and [int]$record.ordinal -eq ($i + 1) -and
            [string]$record.jp_id -ceq $jpId -and [int]$record.jp_index -eq [int]$target.jp_index -and
            [string]$record.old_text -ceq [string]$target.old_text -and [string]$record.old_text_sha256 -ceq [string]$target.old_text_sha256 -and
            [string]$record.cn_evidence_id -ceq $cnId -and [int]$record.cn_evidence_index -eq [int]$target.cn_evidence_index -and
            [string]$record.cn_evidence_text -ceq [string]$target.cn_evidence_text -and
            [string]$record.cn_evidence_sha256 -ceq [string]$target.cn_evidence_sha256 -and
            [string]$record.mapping_job_id -ceq [string]$target.mapping_job_id -and [int]$record.mapping_seq -eq [int]$target.mapping_seq -and
            [string]$record.mapping_jp_start -ceq [string]$target.mapping_jp_start -and
            [string]$record.mapping_jp_end -ceq [string]$target.mapping_jp_end -and
            [string]$record.mapping_cn_start -ceq [string]$target.mapping_cn_start -and
            [string]$record.mapping_cn_end -ceq [string]$target.mapping_cn_end -and
            [string]$record.image_entry_path -ceq $entryPath -and [string]$record.image_sha256 -ceq [string]$image.sha256 -and
            [IO.Path]::GetFullPath([string]$record.image_path) -eq $imagePath -and
            [string]$record.replacement_origin -ceq 'AGENT_VISUAL_DRAFT'
        )
        if (-not $immutableMatches) { throw "Immutable replacement metadata changed on line $($i + 1)." }
        if ([int]$jpRow.Index -ne [int]$target.jp_index -or [string]$jpRow.Content -cne [string]$target.old_text -or
            (Get-StringSha256 -Text ([string]$jpRow.Content)) -ne [string]$target.old_text_sha256 -or
            [int]$cnRow.Index -ne [int]$target.cn_evidence_index -or [string]$cnRow.Content -cne [string]$target.cn_evidence_text -or
            (Get-StringSha256 -Text ([string]$cnRow.Content)) -ne [string]$target.cn_evidence_sha256) {
            throw "Frozen JP/CN evidence changed for target: $jpId"
        }
        $mappingMatches = @($mappings | Where-Object {
            [string]$_.job_id -ceq [string]$target.mapping_job_id -and [int]$_.seq -eq [int]$target.mapping_seq -and
            [string]$_.jp_start -ceq [string]$target.mapping_jp_start -and [string]$_.jp_end -ceq [string]$target.mapping_jp_end -and
            [string]$_.cn_start -ceq [string]$target.mapping_cn_start -and [string]$_.cn_end -ceq [string]$target.mapping_cn_end -and
            [string]$_.disposition -ceq 'keep'
        })
        if ($mappingMatches.Count -ne 1) { throw "Completed mapping changed for target: $jpId" }
        $newText = [string]$record.new_text
        if ([string]::IsNullOrWhiteSpace($newText) -or $newText -cne $newText.Trim() -or $newText -match "[`r`n`t]") {
            throw "new_text is not one valid physical paragraph on line $($i + 1)."
        }
        $insertion = Get-SingleInsertion -OldText ([string]$target.old_text) -NewText $newText
        if ($null -eq $insertion) {
            throw "Line $($i + 1) must insert exactly one character at or inside old_text without changing any existing character."
        }
        $replacements.Add([ordered]@{
            jp_id = $jpId
            jp_index = [int]$target.jp_index
            old_text = [string]$target.old_text
            old_text_sha256 = [string]$target.old_text_sha256
            new_text = $newText
            new_text_sha256 = Get-StringSha256 -Text $newText
            inserted_character = [string]$insertion.character
            insertion_offset = [int]$insertion.offset
            prefix_sha256 = [string]$insertion.prefix_sha256
            suffix_sha256 = [string]$insertion.suffix_sha256
            cn_evidence_id = $cnId
            image_entry_path = $entryPath
            image_sha256 = [string]$image.sha256
            mapping_job_id = [string]$target.mapping_job_id
        }) | Out-Null
    }
} finally { $archive.Dispose() }

$oldJpText = [IO.File]::ReadAllText($oldJpPath, [Text.Encoding]::UTF8)
$normalized = $oldJpText -replace "\r\n", "`n" -replace "\r", "`n"
$rawLines = New-Object System.Collections.Generic.List[string]
foreach ($line in $normalized.Split("`n")) { $rawLines.Add($line) | Out-Null }
$paragraphToLine = @{}
$paragraphIndex = 0
for ($i = 0; $i -lt $rawLines.Count; $i++) {
    if (-not [string]::IsNullOrWhiteSpace($rawLines[$i])) { $paragraphIndex++; $paragraphToLine[$paragraphIndex] = $i }
}
if ($paragraphIndex -ne $oldBlocks.JP.Count) { throw 'Frozen JP input paragraph count differs from blocks.tsv.' }
foreach ($replacement in $replacements) {
    $lineIndex = [int]$paragraphToLine[[int]$replacement.jp_index]
    if ([string]$rawLines[$lineIndex].Trim() -cne [string]$replacement.old_text) {
        throw "Could not locate exact frozen JP text for: $($replacement.jp_id)"
    }
    $rawLines[$lineIndex] = [string]$replacement.new_text
}
$newline = if ($oldJpText.Contains("`r`n")) { "`r`n" } else { "`n" }
$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('jp-inline-image-recovery-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'
$stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null
$stagedJp = Join-Path $stageInput ([IO.Path]::GetFileName($oldJpPath))
$stagedCn = Join-Path $stageInput ([IO.Path]::GetFileName($oldCnPath))
Write-Utf8NoBom -Path $stagedJp -Text (@($rawLines | ForEach-Object { $_ }) -join $newline)
Copy-Item -LiteralPath $oldCnPath -Destination $stagedCn
& (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $stageInput -WorkingDir $stageWorking
$newBlocksPath = Join-Path $stageWorking 'blocks.tsv'
$newBlocks = Get-BlocksData -BlocksPath $newBlocksPath
if ($newBlocks.JP.Count -ne $oldBlocks.JP.Count -or $newBlocks.CN.Count -ne $oldBlocks.CN.Count) {
    throw 'Inline replacement changed paragraph counts.'
}
$replacementById = @{}
foreach ($replacement in $replacements) { $replacementById[[string]$replacement.jp_id] = $replacement }
for ($i = 0; $i -lt $oldBlocks.Rows.Count; $i++) {
    $oldRow = $oldBlocks.Rows[$i]
    $newRow = $newBlocks.Rows[$i]
    foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind')) {
        if ([string]$oldRow.$property -cne [string]$newRow.$property) {
            throw "Inline replacement changed block $($i + 1) property $property."
        }
    }
    $expectedContent = if ($replacementById.ContainsKey([string]$oldRow.ID)) {
        [string]$replacementById[[string]$oldRow.ID].new_text
    } else { [string]$oldRow.Content }
    if ([string]$newRow.Content -cne $expectedContent) {
        throw "Inline replacement changed unexpected content at block: $($oldRow.ID)"
    }
}

$batchFiles = @(
    Get-ChildItem -LiteralPath (Join-Path $resolvedAlignment 'batches') -File |
        Where-Object { $_.Name -match '^batch-\d{4}\.(mapping\.jsonl|report\.json)$' } |
        Sort-Object Name | ForEach-Object { $_.FullName }
)
$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
$finalArtifactNames = @(Get-AlignmentFinalArtifactNames -Book $book -OutputDir $finalOutputDir)
$finalArtifacts = @($finalArtifactNames | ForEach-Object { Join-Path $finalOutputDir $_ })
$mergedArtifacts = @((Join-Path $resolvedAlignment 'merged\alignment.jsonl'), (Join-Path $resolvedAlignment 'merged\merge-report.json'))
$snapshotPaths = @($statePath, $bookPath, $activityPath, $oldBlocksPath, $oldJpPath, $oldSourcePath, $oldCnPath,
    $manifestPath, $resolvedDraft, $sourceEbookPath, $evidenceEpubPath) + $batchFiles + $finalArtifacts + $mergedArtifacts
foreach ($image in @($manifest.images)) { $snapshotPaths += [IO.Path]::GetFullPath([string]$image.extracted_path) }
$snapshot = Get-FileSnapshot -Paths $snapshotPaths
$newJpHash = Get-FileSha256 -Path $stagedJp
$newBlocksHash = Get-FileSha256 -Path $newBlocksPath
$oldBatchHashes = @{}
foreach ($path in $batchFiles) { $oldBatchHashes[[IO.Path]::GetFullPath($path)] = [string]$snapshot[[IO.Path]::GetFullPath($path)] }

Write-Host ("Validated {0} inline JP image-character replacement(s)." -f $replacements.Count)
foreach ($replacement in $replacements) {
    Write-Host ("  {0}: insert '{1}' at offset {2}; mapping {3}." -f $replacement.jp_id, $replacement.inserted_character, $replacement.insertion_offset, $replacement.mapping_job_id)
}
Write-Host ("Paragraphs and cursors remain unchanged: JP {0}, CN {1}; next JP {2}, next CN {3}." -f
    $oldBlocks.JP.Count, $oldBlocks.CN.Count, $state.jp_next_index, $state.cn_next_index)
if (-not $Apply) {
    Write-Host 'No formal files were changed. Re-run with -Apply after reviewing the replacements.'
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
    return
}

Assert-FileSnapshot -Snapshot $snapshot
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("jp-inline-image-recovery-$stamp")
$sourceArchiveDir = Join-Path $revisionDir 'source-before'
$evidenceArchiveDir = Join-Path $revisionDir 'image-evidence'
$outputArchiveDir = Join-Path $revisionDir 'final-output-before'
$mergedArchiveDir = Join-Path $revisionDir 'merged-before'
foreach ($dir in @($sourceArchiveDir, $evidenceArchiveDir, $outputArchiveDir, $mergedArchiveDir)) {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
}
Copy-Item -LiteralPath $statePath -Destination (Join-Path $revisionDir 'state.before.json')
Copy-Item -LiteralPath $bookPath -Destination (Join-Path $revisionDir 'book.before.json')
Copy-Item -LiteralPath $activityPath -Destination (Join-Path $revisionDir 'activity.before.jsonl')
Copy-Item -LiteralPath $oldJpPath -Destination (Join-Path $sourceArchiveDir 'frozen-jp-before.txt')
Copy-Item -LiteralPath $oldSourcePath -Destination (Join-Path $sourceArchiveDir 'converted-jp-before.txt')
Copy-Item -LiteralPath $oldBlocksPath -Destination (Join-Path $sourceArchiveDir 'blocks-before.tsv')
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $evidenceArchiveDir 'manifest.json')
Copy-Item -LiteralPath $resolvedDraft -Destination (Join-Path $evidenceArchiveDir 'reviewed-replacement.jsonl')
Copy-Item -LiteralPath $evidenceEpubPath -Destination (Join-Path $evidenceArchiveDir 'evidence.epub')
$evidenceImagesArchive = Join-Path $evidenceArchiveDir 'images'
New-Item -ItemType Directory -Force -Path $evidenceImagesArchive | Out-Null
foreach ($image in @($manifest.images)) {
    Copy-Item -LiteralPath ([string]$image.extracted_path) -Destination (Join-Path $evidenceImagesArchive ([string]$image.archived_name))
}
foreach ($path in $finalArtifacts) { Copy-Item -LiteralPath $path -Destination (Join-Path $outputArchiveDir ([IO.Path]::GetFileName($path))) }
foreach ($path in $mergedArtifacts) { Copy-Item -LiteralPath $path -Destination (Join-Path $mergedArchiveDir ([IO.Path]::GetFileName($path))) }

Copy-Item -LiteralPath $stagedJp -Destination $oldJpPath -Force
Copy-Item -LiteralPath $stagedJp -Destination $oldSourcePath -Force
Copy-Item -LiteralPath $newBlocksPath -Destination $oldBlocksPath -Force
if ((Get-FileSha256 -Path $oldJpPath) -ne $newJpHash -or (Get-FileSha256 -Path $oldBlocksPath) -ne $newBlocksHash) {
    throw 'Staged JP source or blocks hash mismatch after apply.'
}

$cursorSnapshot = [ordered]@{
    jp_next_index = [int]$state.jp_next_index
    cn_next_index = [int]$state.cn_next_index
    job_number = [int]$state.job_number
    batch_number = [int]$state.batch_number
    jp_end_index = [int]$state.jp_end_index
    cn_end_index = [int]$state.cn_end_index
}
$revisionRecord = [ordered]@{
    applied_at = (Get-Date).ToString('o')
    run_id = [string]$state.run_id
    action = 'jp_inline_image_character_replacement'
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    review_reference = $ReviewReference.Trim()
    revision_dir = $revisionDir
    reviewed_draft_sha256 = $reviewedHash
    image_manifest_sha256 = $manifestHash
    source_ebook_path = $sourceEbookPath
    source_ebook_sha256 = [string]$manifest.source_ebook_sha256
    evidence_epub_sha256 = [string]$manifest.evidence_epub_sha256
    previous_jp_input_sha256 = [string]$snapshot[$oldJpPath]
    current_jp_input_sha256 = $newJpHash
    previous_blocks_sha256 = [string]$state.blocks_sha256
    current_blocks_sha256 = $newBlocksHash
    paragraph_counts_unchanged = $true
    cursors_unchanged = $true
    batches_preserved = $true
    previous_toolchain = @($state.toolchain)
    current_toolchain = $currentToolchain
    replacements = @($replacements | ForEach-Object { $_ })
}
$book.jp_input.sha256 = $newJpHash
$book.jp_input.paragraphs = $oldBlocks.JP.Count
$book.blocks_sha256 = $newBlocksHash
$state.blocks_sha256 = $newBlocksHash
$state.toolchain = $currentToolchain
$state.completed = $true
$state.current_job_id = $null
$state.current_job_path = $null
$state.updated_at = (Get-Date).ToString('o')
if (@($book.PSObject.Properties.Name) -contains 'source_revisions') { $book.source_revisions = @(@($book.source_revisions) + $revisionRecord) }
else { $book | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($revisionRecord) }
if (@($state.PSObject.Properties.Name) -contains 'source_revisions') { $state.source_revisions = @(@($state.source_revisions) + $revisionRecord) }
else { $state | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($revisionRecord) }
Write-JsonAtomic -Path $bookPath -Value $book
Write-JsonAtomic -Path $statePath -Value $state

foreach ($path in $batchFiles) {
    if ((Get-FileSha256 -Path $path) -ne [string]$oldBatchHashes[[IO.Path]::GetFullPath($path)]) {
        throw "A preserved batch artifact changed: $path"
    }
}
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $resolvedAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $resolvedAlignment -OutputDir $finalOutputDir
$finalState = Read-JsonFile -Path $statePath
foreach ($property in $cursorSnapshot.Keys) {
    if ([int]$finalState.$property -ne [int]$cursorSnapshot[$property]) { throw "Completed cursor/boundary changed: $property" }
}
if (-not [bool]$finalState.completed -or $finalState.current_job_id -or [string]$finalState.blocks_sha256 -ne $newBlocksHash) {
    throw 'Completed state is inconsistent after inline source recovery.'
}
foreach ($path in $batchFiles) {
    if ((Get-FileSha256 -Path $path) -ne [string]$oldBatchHashes[[IO.Path]::GetFullPath($path)]) {
        throw "A preserved batch artifact changed after export: $path"
    }
}
$finalBlocks = Get-BlocksData -BlocksPath $oldBlocksPath
foreach ($replacement in $replacements) {
    if ([string]$finalBlocks.ById[[string]$replacement.jp_id].Content -cne [string]$replacement.new_text) {
        throw "Applied block text verification failed: $($replacement.jp_id)"
    }
}
$finalArtifactNames = @(Get-AlignmentFinalArtifactNames -Book $book -OutputDir $finalOutputDir)
$finalOutputRecords = @($finalArtifactNames | ForEach-Object {
    $path = Join-Path $finalOutputDir $_
    [ordered]@{ name = $_; path = $path; sha256 = Get-FileSha256 -Path $path; bytes = [long](Get-Item -LiteralPath $path).Length }
})
$revisionManifest = [ordered]@{
    schema_version = 1
    action = 'jp_inline_image_character_replacement'
    completed_at = (Get-Date).ToString('o')
    run_id = [string]$finalState.run_id
    book_id = [string]$book.book_id
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    review_reference = $ReviewReference.Trim()
    revision = $revisionRecord
    cursor_snapshot = $cursorSnapshot
    preserved_batch_artifacts = @($batchFiles | ForEach-Object { [ordered]@{ path = $_; sha256 = [string]$oldBatchHashes[[IO.Path]::GetFullPath($_)] } })
    final_outputs = $finalOutputRecords
}
$revisionManifestPath = Join-Path $revisionDir 'jp-inline-image-recovery.json'
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'jp_inline_image_source_recovered' -Data ([ordered]@{
    run_id = [string]$finalState.run_id
    revision_dir = $revisionDir
    revision_manifest_sha256 = Get-FileSha256 -Path $revisionManifestPath
    replacement_count = $replacements.Count
    jp_ids = @($replacements | ForEach-Object { [string]$_.jp_id })
    previous_blocks_sha256 = [string]$revisionRecord.previous_blocks_sha256
    current_blocks_sha256 = $newBlocksHash
    paragraph_counts_unchanged = $true
    cursors_unchanged = $true
    batches_preserved = $true
    reviewed_draft_sha256 = $reviewedHash
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'completed_inline_image_recovery_exported' `
    -Message ("Recovered {0} inline JP image character(s); preserved all batch boundaries and re-exported." -f $replacements.Count)

Write-Host ("Applied {0} inline JP image-character replacement(s)." -f $replacements.Count)
Write-Host ("Revision archive: {0}" -f $revisionDir)
Write-Host ("Preserved all {0} batch artifact(s) by hash; cursors and boundaries unchanged." -f $batchFiles.Count)
Write-Host ("Re-exported final output: {0}" -f $finalOutputDir)
Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
