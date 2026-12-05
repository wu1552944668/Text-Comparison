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

function Get-SingleCharacterChange {
    param(
        [Parameter(Mandatory = $true)][string]$OldText,
        [Parameter(Mandatory = $true)][string]$NewText
    )
    if ($NewText.Length -eq ($OldText.Length + 1)) {
        $prefix = 0
        while ($prefix -lt $OldText.Length -and $OldText[$prefix] -ceq $NewText[$prefix]) { $prefix++ }
        $oldSuffix = $OldText.Substring($prefix)
        if ($NewText.Substring($prefix + 1) -cne $oldSuffix) { return $null }
        return [ordered]@{ change_type = 'insertion'; offset = $prefix; old_character = $null; new_character = [string]$NewText[$prefix] }
    }
    if ($NewText.Length -ne $OldText.Length) { return $null }
    $prefix = 0
    while ($prefix -lt $OldText.Length -and $OldText[$prefix] -ceq $NewText[$prefix]) { $prefix++ }
    if ($prefix -ge $OldText.Length -or $OldText.Substring($prefix + 1) -cne $NewText.Substring($prefix + 1)) { return $null }
    if ([char]::IsSurrogate($OldText[$prefix]) -or [char]::IsSurrogate($NewText[$prefix])) { return $null }
    return [ordered]@{
        change_type = 'substitution'
        offset = $prefix
        old_character = [string]$OldText[$prefix]
        new_character = [string]$NewText[$prefix]
    }
}

function Get-FileSnapshot {
    param([Parameter(Mandatory = $true)][string[]]$Paths)
    $snapshot = @{}
    foreach ($path in @($Paths | Select-Object -Unique)) {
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
            throw "A formal file changed during preparation: $path"
        }
    }
}

function Get-MappingRecords {
    param([Parameter(Mandatory = $true)][string]$BatchesDir)
    $records = New-Object System.Collections.Generic.List[object]
    foreach ($file in @(Get-ChildItem -LiteralPath $BatchesDir -File -Filter '*.mapping.jsonl' -ErrorAction SilentlyContinue)) {
        foreach ($record in @(Get-JsonlRecords -Path $file.FullName)) { $records.Add($record) | Out-Null }
    }
    return @($records | ForEach-Object { $_ })
}

function Archive-File {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)][object]$Manifest
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    Copy-Item -LiteralPath $Path -Destination $Destination
    $Manifest.Add([ordered]@{
        path = [IO.Path]::GetFullPath($Path)
        archived_path = [IO.Path]::GetFullPath($Destination)
        sha256 = Get-FileSha256 -Path $Path
    }) | Out-Null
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
$activityPath = Join-Path $resolvedAlignment 'activity.jsonl'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments require the separate completed-project maintenance entry.' }
$projectRoot = Split-Path -Parent $scriptDir
$bookRoot = Split-Path -Parent $resolvedAlignment
if ([IO.Path]::GetFileName($resolvedAlignment) -cne 'alignment' -or
    [IO.Path]::GetFullPath((Split-Path -Parent $resolvedAlignment)) -ne [IO.Path]::GetFullPath($bookRoot)) {
    throw 'The requested alignment directory is not the alignment child of this book.'
}
$finalOutputRoot = [IO.Path]::GetFullPath([string]$book.final_output_dir)
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) { throw 'book.json does not describe the requested alignment directory.' }
$blocksPath = Resolve-BookFile -RecordedPath ([string]$state.blocks_path) -FallbackPath (Join-Path $bookRoot 'working\blocks.tsv')
$configPath = Resolve-BookFile -RecordedPath ([string]$state.config_path) -FallbackPath (Join-Path $projectRoot 'TXT对照生成\alignment_config.json')
if ((Get-FileSha256 -Path $blocksPath) -ne [string]$state.blocks_sha256 -or
    (Get-FileSha256 -Path $blocksPath) -ne [string]$book.blocks_sha256) { throw 'blocks.tsv hash mismatch.' }
if ((Get-FileSha256 -Path $configPath) -ne [string]$state.config_sha256) { throw 'alignment_config.json hash mismatch.' }
foreach ($value in @($ReviewReference, $ApprovalReference, $Reason)) {
    if ([string]::IsNullOrWhiteSpace($value.Trim())) { throw 'ReviewReference, ApprovalReference, and Reason cannot be empty.' }
}

$oldBlocksPath = $blocksPath
$oldJpPath = Resolve-BookFile -RecordedPath ([string]$book.jp_input.copied_path) -FallbackPath (Join-Path $bookRoot ('input\' + [IO.Path]::GetFileName([string]$book.jp_input.copied_path)))
$oldSourcePath = Resolve-BookFile -RecordedPath ([string]$book.jp_input.source_path) -FallbackPath (Join-Path $finalOutputRoot ('tmp\source\' + [IO.Path]::GetFileName([string]$book.jp_input.source_path)))
$oldCnPath = Resolve-BookFile -RecordedPath ([string]$book.cn_input.copied_path) -FallbackPath (Join-Path $bookRoot ('input\' + [IO.Path]::GetFileName([string]$book.cn_input.copied_path)))
$oldBlocks = Get-BlocksData -BlocksPath $oldBlocksPath
if ((Get-FileSha256 -Path $oldJpPath) -ne [string]$book.jp_input.sha256 -or
    (Get-FileSha256 -Path $oldJpPath) -ne (Get-FileSha256 -Path $oldSourcePath)) { throw 'Frozen and converted JP sources do not match book.json.' }
if ([int]$book.jp_input.paragraphs -ne $oldBlocks.JP.Count -or [int]$book.cn_input.paragraphs -ne $oldBlocks.CN.Count) { throw 'Paragraph counts do not match blocks.tsv.' }

$draftRoot = [IO.Path]::GetFullPath((Join-Path $finalOutputRoot 'tmp\jp-inline-image-recovery'))
$resolvedDraft = [IO.Path]::GetFullPath($DraftPath)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedDraft.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase) -or
    [IO.Path]::GetFileName($resolvedDraft) -ine 'replacement.jsonl' -or
    -not (Test-Path -LiteralPath $resolvedDraft -PathType Leaf)) { throw "DraftPath must be replacement.jsonl under $draftRoot" }
$reviewedHash = $ReviewedDraftSha256.ToLowerInvariant()
if ((Get-FileSha256 -Path $resolvedDraft) -ne $reviewedHash) { throw 'ReviewedDraftSha256 does not match the draft.' }
$draftDir = Split-Path -Parent $resolvedDraft
$manifestPath = Join-Path $draftDir 'manifest.json'
$manifest = Read-JsonFile -Path $manifestPath
$manifestHash = Get-FileSha256 -Path $manifestPath
if ([int]$manifest.schema_version -ne 1 -or
    [string]$manifest.draft_type -cne 'jp_inline_image_character_replacement_unfinished' -or
    [string]$manifest.book_id -cne [string]$book.book_id -or
    [string]$manifest.run_id -cne [string]$state.run_id -or
    [string]$manifest.blocks_sha256 -cne [string]$state.blocks_sha256 -or
    [IO.Path]::GetFullPath([string]$manifest.draft_path) -ne $resolvedDraft -or
    [string]$manifest.replacement_rule -cne 'INSERT_OR_SUBSTITUTE_EXACTLY_ONE_IMAGE_CHARACTER_WITHIN_EXISTING_PARAGRAPH') {
    throw 'The inline replacement manifest does not match the active unfinished run.'
}
$epubPath = [IO.Path]::GetFullPath([string]$manifest.epub_path)
$outputRoot = $finalOutputRoot
Assert-BookEpubEvidencePath -EpubPath $epubPath -OutputDir $outputRoot
if (-not (Test-Path -LiteralPath $epubPath -PathType Leaf) -or
    (Get-FileSha256 -Path $epubPath) -ne [string]$manifest.epub_sha256) { throw 'The source EPUB changed after draft creation.' }

$records = @(Get-JsonlRecords -Path $resolvedDraft)
$targets = @($manifest.targets)
if ($records.Count -lt 1 -or $records.Count -ne $targets.Count -or $records.Count -gt 20) { throw 'Draft records and manifest targets do not match.' }
$imagesByEntry = @{}
foreach ($image in @($manifest.images)) { $imagesByEntry[[string]$image.epub_entry_path] = $image }
$mappingRecords = @(Get-MappingRecords -BatchesDir (Join-Path $resolvedAlignment 'batches'))
$replacements = New-Object System.Collections.Generic.List[object]
$expectedRecordProperties = @(
    'schema_version','book_id','run_id','blocks_sha256','manifest_sha256','ordinal','jp_id','jp_index',
    'old_text','old_text_sha256','cn_evidence_id','cn_evidence_index','cn_evidence_text','cn_evidence_sha256',
    'historical','mapping_job_id','mapping_seq','mapping_jp_start','mapping_jp_end','mapping_cn_start','mapping_cn_end',
    'image_entry_path','image_sha256','image_path','replacement_origin','new_text'
)
for ($i = 0; $i -lt $records.Count; $i++) {
    $record = $records[$i]
    $target = $targets[$i]
    $difference = @(Compare-Object -ReferenceObject ($expectedRecordProperties | Sort-Object) -DifferenceObject (@($record.PSObject.Properties.Name) | Sort-Object))
    if ($difference.Count -ne 0) { throw "Draft line $($i + 1) contains an unexpected or missing field." }
    $jpId = [string]$target.jp_id
    $cnId = [string]$target.cn_evidence_id
    if (-not $oldBlocks.ById.ContainsKey($jpId) -or -not $oldBlocks.ById.ContainsKey($cnId)) { throw "Target block disappeared: $jpId / $cnId" }
    $jpRow = $oldBlocks.ById[$jpId]; $cnRow = $oldBlocks.ById[$cnId]
    $immutable = ([int]$record.schema_version -eq 1 -and [string]$record.book_id -ceq [string]$book.book_id -and
        [string]$record.run_id -ceq [string]$state.run_id -and [string]$record.blocks_sha256 -ceq [string]$state.blocks_sha256 -and
        [string]$record.manifest_sha256 -ceq $manifestHash -and [int]$record.ordinal -eq ($i + 1) -and
        [string]$record.jp_id -ceq $jpId -and [int]$record.jp_index -eq [int]$target.jp_index -and
        [string]$record.old_text -ceq [string]$target.old_text -and [string]$record.old_text_sha256 -ceq [string]$target.old_text_sha256 -and
        [string]$record.cn_evidence_id -ceq $cnId -and [int]$record.cn_evidence_index -eq [int]$target.cn_evidence_index -and
        [string]$record.cn_evidence_text -ceq [string]$target.cn_evidence_text -and [string]$record.cn_evidence_sha256 -ceq [string]$target.cn_evidence_sha256 -and
        [bool]$record.historical -eq [bool]$target.historical -and [string]$record.image_entry_path -ceq [string]$target.image_entry_path -and
        [string]$record.replacement_origin -ceq 'AGENT_VISUAL_DRAFT')
    if (-not $immutable -or [int]$jpRow.Index -ne [int]$target.jp_index -or [string]$jpRow.Content -cne [string]$target.old_text -or
        (Get-StringSha256 -Text ([string]$jpRow.Content)) -ne [string]$target.old_text_sha256 -or
        [int]$cnRow.Index -ne [int]$target.cn_evidence_index -or [string]$cnRow.Content -cne [string]$target.cn_evidence_text -or
        (Get-StringSha256 -Text ([string]$cnRow.Content)) -ne [string]$target.cn_evidence_sha256) { throw "Frozen metadata changed for target: $jpId" }
    $image = $imagesByEntry[[string]$target.image_entry_path]
    if ($null -eq $image) { throw "Image evidence missing for target: $jpId" }
    $imagePath = [IO.Path]::GetFullPath([string]$image.extracted_path)
    if (-not (Test-Path -LiteralPath $imagePath -PathType Leaf) -or (Get-FileSha256 -Path $imagePath) -ne [string]$image.sha256 -or
        [string]$record.image_sha256 -cne [string]$image.sha256 -or [IO.Path]::GetFullPath([string]$record.image_path) -ne $imagePath) { throw "Image evidence changed: $jpId" }
    $newText = [string]$record.new_text
    if ([string]::IsNullOrWhiteSpace($newText) -or $newText -cne $newText.Trim() -or $newText -match "[`r`n`t]") { throw "Invalid new_text on line $($i + 1)." }
    $change = Get-SingleCharacterChange -OldText ([string]$target.old_text) -NewText $newText
    if ($null -eq $change) { throw "Line $($i + 1) must insert exactly one character or substitute exactly one existing character." }
    $historical = [int]$target.jp_index -lt [int]$state.jp_next_index
    if ([bool]$target.historical -ne $historical) { throw "Historical flag is inconsistent for: $jpId" }
    if ($historical) {
        $matches = @($mappingRecords | Where-Object { [string]$_.job_id -ceq [string]$record.mapping_job_id -and [int]$_.seq -eq [int]$record.mapping_seq -and [string]$_.jp_start -ceq [string]$record.mapping_jp_start -and [string]$_.jp_end -ceq [string]$record.mapping_jp_end -and [string]$_.cn_start -ceq [string]$record.mapping_cn_start -and [string]$_.cn_end -ceq [string]$record.mapping_cn_end -and [string]$_.disposition -ceq 'keep' })
        if ($matches.Count -ne 1) { throw "Historical mapping changed or is missing: $jpId" }
    } elseif ([string]$record.mapping_job_id -or [string]$record.mapping_jp_start -or [string]$record.mapping_cn_start) { throw "Unsubmitted target contains historical mapping metadata: $jpId" }
    $replacements.Add([ordered]@{
        jp_id = $jpId; jp_index = [int]$target.jp_index; old_text = [string]$target.old_text
        old_text_sha256 = [string]$target.old_text_sha256; new_text = $newText
        new_text_sha256 = Get-StringSha256 -Text $newText; change_type = [string]$change.change_type
        old_character = $change.old_character; new_character = [string]$change.new_character
        change_offset = [int]$change.offset; image_entry_path = [string]$target.image_entry_path
        image_sha256 = [string]$image.sha256; cn_evidence_id = $cnId; historical = $historical
        mapping_job_id = [string]$record.mapping_job_id
    }) | Out-Null
}

$oldJpText = [IO.File]::ReadAllText($oldJpPath, [Text.Encoding]::UTF8)
$normalized = $oldJpText -replace "\r\n", "`n" -replace "\r", "`n"
$lines = New-Object System.Collections.Generic.List[string]
foreach ($line in $normalized.Split("`n")) { $lines.Add($line) | Out-Null }
$lineByParagraph = @{}; $paragraph = 0
for ($i = 0; $i -lt $lines.Count; $i++) { if (-not [string]::IsNullOrWhiteSpace($lines[$i])) { $paragraph++; $lineByParagraph[$paragraph] = $i } }
if ($paragraph -ne $oldBlocks.JP.Count) { throw 'Frozen JP input paragraph count differs from blocks.tsv.' }
$replacementById = @{}
foreach ($replacement in $replacements) { $replacementById[[string]$replacement.jp_id] = $replacement }
foreach ($replacement in $replacements) {
    $lineIndex = [int]$lineByParagraph[[int]$replacement.jp_index]
    if ($lines[$lineIndex].Trim() -cne [string]$replacement.old_text) { throw "Frozen JP text not found: $($replacement.jp_id)" }
    $lines[$lineIndex] = [string]$replacement.new_text
}
$newline = if ($oldJpText.Contains("`r`n")) { "`r`n" } else { "`n" }
$projectRoot = Split-Path -Parent $scriptDir
$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('jp-inline-source-recovery-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'; $stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null
$stageJp = Join-Path $stageInput ([IO.Path]::GetFileName($oldJpPath)); $stageCn = Join-Path $stageInput ([IO.Path]::GetFileName($oldCnPath))
Write-Utf8NoBom -Path $stageJp -Text (@($lines | ForEach-Object { $_ }) -join $newline)
Copy-Item -LiteralPath $oldCnPath -Destination $stageCn
& (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $stageInput -WorkingDir $stageWorking
$newBlocksPath = Join-Path $stageWorking 'blocks.tsv'; $newBlocks = Get-BlocksData -BlocksPath $newBlocksPath
if ($newBlocks.JP.Count -ne $oldBlocks.JP.Count -or $newBlocks.CN.Count -ne $oldBlocks.CN.Count) { throw 'Inline replacement changed paragraph counts.' }
for ($i = 0; $i -lt $oldBlocks.Rows.Count; $i++) {
    $old = $oldBlocks.Rows[$i]; $new = $newBlocks.Rows[$i]
    foreach ($property in @('ID','Lang','Source','Index','Kind')) { if ([string]$old.$property -cne [string]$new.$property) { throw "Block identity changed at row $($i + 1)." } }
    $expected = if ($replacementById.ContainsKey([string]$old.ID)) { [string]$replacementById[[string]$old.ID].new_text } else { [string]$old.Content }
    if ([string]$new.Content -cne $expected) { throw "Unexpected block content change: $($old.ID)" }
}

$currentJobId = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'; $currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$currentJobFiles = New-Object System.Collections.Generic.List[string]
if ($currentJobId) {
    if (-not (Test-Path -LiteralPath $currentJobPath -PathType Leaf)) { throw 'Registered current job is missing.' }
    $currentJob = Read-JsonFile -Path $currentJobPath
    if ([string]$currentJob.job_id -cne $currentJobId -or [string]$currentJob.blocks_sha256 -cne [string]$state.blocks_sha256) { throw 'Current job does not match state or blocks.' }
    $currentJobFiles.Add($currentJobPath) | Out-Null
    if (Test-Path -LiteralPath $currentResultPath -PathType Leaf) { $currentJobFiles.Add($currentResultPath) | Out-Null }
    foreach ($artifactName in @((Get-CurrentAlignmentArtifactNames) | Where-Object { $_ -notin @('current_job.json', 'current_result.jsonl') })) {
        $artifactPath = Join-Path $resolvedAlignment $artifactName
        if ((Test-Path -LiteralPath $artifactPath -PathType Leaf) -and -not $currentJobFiles.Contains($artifactPath)) { $currentJobFiles.Add($artifactPath) | Out-Null }
    }
    foreach ($directoryName in @('jobs','results','validated')) {
        $directory = Join-Path $resolvedAlignment $directoryName
        foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) { if (-not $currentJobFiles.Contains($file.FullName)) { $currentJobFiles.Add($file.FullName) | Out-Null } }
    }
}
$batchFiles = @(Get-ChildItem -LiteralPath (Join-Path $resolvedAlignment 'batches') -File | Where-Object { $_.Name -match '^batch-\d{4}\.(mapping\.jsonl|report\.json)$' } | ForEach-Object { $_.FullName })
$finalFiles = @((Get-AlignmentFinalArtifactNames -Book $book -OutputDir $finalOutputRoot) | ForEach-Object { Join-Path $finalOutputRoot $_ })
$snapshotPaths = @($statePath,$bookPath,$activityPath,$oldBlocksPath,$oldJpPath,$oldSourcePath,$oldCnPath,$resolvedDraft,$manifestPath,$epubPath) + $batchFiles + @($currentJobFiles)
$snapshotPaths += @($finalFiles | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf })
$snapshot = Get-FileSnapshot -Paths $snapshotPaths
$newJpHash = Get-FileSha256 -Path $stageJp; $newBlocksHash = Get-FileSha256 -Path $newBlocksPath

Write-Host ("Validated {0} inline replacement(s), including {1} historical target(s)." -f $replacements.Count, @($replacements | Where-Object { $_.historical }).Count)
foreach ($replacement in $replacements) { Write-Host ("  {0}: {1} character at offset {2} ({3} -> {4})." -f $replacement.jp_id, $replacement.change_type, $replacement.change_offset, $replacement.old_character, $replacement.new_character) }
Write-Host ("Paragraph counts and cursors unchanged: JP {0}, CN {1}; next JP {2}, next CN {3}." -f $oldBlocks.JP.Count,$oldBlocks.CN.Count,$state.jp_next_index,$state.cn_next_index)
if (-not $Apply) { Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue; Write-Host 'Dry-run only: no formal files were changed.'; return }

Assert-FileSnapshot -Snapshot $snapshot
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("jp-inline-image-recovery-$stamp")
$sourceArchive = Join-Path $revisionDir 'source-before'; $jobArchive = Join-Path $revisionDir 'invalidated_current_job'; $evidenceArchive = Join-Path $revisionDir 'image-evidence'
New-Item -ItemType Directory -Force -Path $sourceArchive,$evidenceArchive | Out-Null
$archived = New-Object System.Collections.Generic.List[object]
Archive-File -Path $statePath -Destination (Join-Path $revisionDir 'state.before.json') -Manifest $archived
Archive-File -Path $bookPath -Destination (Join-Path $revisionDir 'book.before.json') -Manifest $archived
Archive-File -Path $activityPath -Destination (Join-Path $revisionDir 'activity.before.jsonl') -Manifest $archived
Archive-File -Path $oldJpPath -Destination (Join-Path $sourceArchive 'frozen-jp-before.txt') -Manifest $archived
if ([IO.Path]::GetFullPath($oldSourcePath) -ne [IO.Path]::GetFullPath($oldJpPath)) { Archive-File -Path $oldSourcePath -Destination (Join-Path $sourceArchive 'converted-jp-before.txt') -Manifest $archived }
Archive-File -Path $oldBlocksPath -Destination (Join-Path $sourceArchive 'blocks-before.tsv') -Manifest $archived
Archive-File -Path (Join-Path $resolvedAlignment 'BLOCKED.md') -Destination (Join-Path $revisionDir 'BLOCKED.before.md') -Manifest $archived
if ($currentJobFiles.Count -gt 0) {
    New-Item -ItemType Directory -Force -Path $jobArchive | Out-Null
    foreach ($path in $currentJobFiles) { Archive-File -Path $path -Destination (Join-Path $jobArchive ([IO.Path]::GetFileName($path))) -Manifest $archived }
}
Copy-Item -LiteralPath $manifestPath -Destination (Join-Path $evidenceArchive 'manifest.json')
Copy-Item -LiteralPath $resolvedDraft -Destination (Join-Path $evidenceArchive 'reviewed-replacement.jsonl')
New-Item -ItemType Directory -Force -Path (Join-Path $evidenceArchive 'images') | Out-Null
foreach ($image in @($manifest.images)) { Copy-Item -LiteralPath ([string]$image.extracted_path) -Destination (Join-Path (Join-Path $evidenceArchive 'images') ([string]$image.archived_name)) }

Copy-Item -LiteralPath $stageJp -Destination $oldJpPath -Force
Copy-Item -LiteralPath $stageJp -Destination $oldSourcePath -Force
Copy-Item -LiteralPath $newBlocksPath -Destination $oldBlocksPath -Force
if ((Get-FileSha256 -Path $oldJpPath) -ne $newJpHash -or (Get-FileSha256 -Path $oldBlocksPath) -ne $newBlocksHash) { throw 'Applied source or blocks hash mismatch.' }

$cursorSnapshot = [ordered]@{ jp_next_index=[int]$state.jp_next_index; cn_next_index=[int]$state.cn_next_index; jp_end_index=[int]$state.jp_end_index; cn_end_index=[int]$state.cn_end_index; job_number=[int]$state.job_number; batch_number=[int]$state.batch_number; current_job_id=$currentJobId }
$revisionRecord = [ordered]@{
    applied_at=(Get-Date).ToString('o'); run_id=[string]$state.run_id; action='jp_inline_image_character_replacement'
    reason=$Reason.Trim(); approval_reference=$ApprovalReference.Trim(); review_reference=$ReviewReference.Trim(); revision_dir=$revisionDir
    reviewed_draft_sha256=$reviewedHash; manifest_sha256=$manifestHash; epub_path=$epubPath; epub_sha256=[string]$manifest.epub_sha256
    previous_jp_input_sha256=[string]$snapshot[[IO.Path]::GetFullPath($oldJpPath)]; current_jp_input_sha256=$newJpHash
    previous_blocks_sha256=[string]$state.blocks_sha256; current_blocks_sha256=$newBlocksHash; paragraph_counts_unchanged=$true
    cursors_unchanged=$true; batch_boundaries_unchanged=$true; invalidated_current_job_id=$currentJobId
    invalidated_current_job_files=@($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) }); replacements=@($replacements | ForEach-Object { $_ })
}
$book.jp_input.sha256=$newJpHash; $book.blocks_sha256=$newBlocksHash; $state.blocks_sha256=$newBlocksHash; $state.current_job_id=$null; $state.current_job_path=$null; $state.completed=$false; $state.updated_at=(Get-Date).ToString('o')
if (@($book.PSObject.Properties.Name) -contains 'source_revisions') { $book.source_revisions=@(@($book.source_revisions)+$revisionRecord) } else { $book | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($revisionRecord) }
if (@($state.PSObject.Properties.Name) -contains 'source_revisions') { $state.source_revisions=@(@($state.source_revisions)+$revisionRecord) } else { $state | Add-Member -MemberType NoteProperty -Name source_revisions -Value @($revisionRecord) }
$revisionManifestPath = Join-Path $revisionDir 'jp-inline-image-recovery.json'
$revisionManifest = [ordered]@{ schema_version=1; action='jp_inline_image_character_replacement'; run_id=[string]$state.run_id; created_at=(Get-Date).ToString('o'); reason=$Reason.Trim(); approval_reference=$ApprovalReference.Trim(); review_reference=$ReviewReference.Trim(); revision=$revisionRecord; archived_files=@($archived | ForEach-Object { $_ }); cursor_snapshot=$cursorSnapshot; preserved_batch_files=@($batchFiles | ForEach-Object { [ordered]@{path=$_;sha256=[string]$snapshot[[IO.Path]::GetFullPath($_)]} }) }
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-JsonAtomic -Path $bookPath -Value $book
Write-JsonAtomic -Path $statePath -Value $state
foreach ($path in $currentJobFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
$blockedPath = Join-Path $resolvedAlignment 'BLOCKED.md'; if (Test-Path -LiteralPath $blockedPath -PathType Leaf) { Remove-Item -LiteralPath $blockedPath -Force }
foreach ($path in $batchFiles) { if ((Get-FileSha256 -Path $path) -ne [string]$snapshot[[IO.Path]::GetFullPath($path)]) { throw "A preserved batch artifact changed: $path" } }
$finalState = Read-JsonFile -Path $statePath
foreach ($property in @('jp_next_index','cn_next_index','jp_end_index','cn_end_index','job_number','batch_number')) { if ([int]$finalState.$property -ne [int]$cursorSnapshot[$property]) { throw "Cursor or batch boundary changed: $property" } }
if ([bool]$finalState.completed -or $finalState.current_job_id -or [string]$finalState.blocks_sha256 -ne $newBlocksHash) { throw 'State is inconsistent after inline recovery.' }
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'jp_inline_image_source_recovered' -Data ([ordered]@{ run_id=[string]$state.run_id; revision_dir=$revisionDir; revision_manifest_sha256=(Get-FileSha256 -Path $revisionManifestPath); replacement_count=$replacements.Count; historical_replacement_count=@($replacements | Where-Object { $_.historical }).Count; future_replacement_count=@($replacements | Where-Object { -not $_.historical }).Count; jp_ids=@($replacements | ForEach-Object { $_.jp_id }); current_job_invalidated=$currentJobId; cursors_unchanged=$true; batch_boundaries_unchanged=$true; reviewed_draft_sha256=$reviewedHash })
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'source_recovered' -Message 'Inline JP image characters recovered; create the same-number replacement job.'
Write-Host ("Applied {0} inline replacement(s); cursors and batch boundaries are unchanged." -f $replacements.Count)
Write-Host ("Revision archive: {0}" -f $revisionDir)
Write-Host 'Run make_alignment_job.ps1 with the same AlignmentDir to create the replacement job.'
Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
