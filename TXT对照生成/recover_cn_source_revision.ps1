[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$RecoveredCnTxt,
    [string]$EvidenceReference = '',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-ParagraphUnits {
    param([Parameter(Mandatory = $true)][string]$Text)
    $units = New-Object System.Collections.Generic.List[string]
    $normalized = $Text -replace "\r\n", "`n" -replace "\r", "`n"
    foreach ($rawLine in $normalized.Split("`n")) {
        $line = ($rawLine.Trim() -replace "`t", ' ')
        if (-not [string]::IsNullOrWhiteSpace($line)) { $units.Add($line) | Out-Null }
    }
    return @($units | ForEach-Object { $_ })
}

function Get-AffectedRanges {
    param(
        [Parameter(Mandatory = $true)][object[]]$OldRows,
        [Parameter(Mandatory = $true)][object[]]$NewRows
    )

    $insertions = New-Object System.Collections.Generic.List[object]
    $deletions = New-Object System.Collections.Generic.List[object]
    if ($NewRows.Count -gt $OldRows.Count) {
        $oldIndex = 0
        $newIndex = 0
        while ($oldIndex -lt $OldRows.Count) {
            if ($newIndex -ge $NewRows.Count) { throw "Recovered CN source ended before old CN paragraph $($oldIndex + 1)." }
            if ([string]$OldRows[$oldIndex].Content -ceq [string]$NewRows[$newIndex].Content) {
                $oldIndex++
                $newIndex++
                continue
            }

            $extraStart = $newIndex
            $extraRows = New-Object System.Collections.Generic.List[object]
            while ($newIndex -lt $NewRows.Count -and [string]$OldRows[$oldIndex].Content -cne [string]$NewRows[$newIndex].Content) {
                $extraRows.Add($NewRows[$newIndex]) | Out-Null
                $newIndex++
            }
            if ($newIndex -ge $NewRows.Count) {
                throw "Recovered CN source does not preserve old CN paragraph $($oldIndex + 1)."
            }
            $insertions.Add([pscustomobject]@{
                new_start_index = [int]$NewRows[$extraStart].Index
                new_end_index = [int]$NewRows[$newIndex - 1].Index
                before_old_id = [string]$OldRows[$oldIndex].ID
                rows = @($extraRows | ForEach-Object { $_ })
            }) | Out-Null
        }
        if ($newIndex -lt $NewRows.Count) {
            $extraRows = @($NewRows[$newIndex..($NewRows.Count - 1)])
            $insertions.Add([pscustomobject]@{
                new_start_index = [int]$extraRows[0].Index
                new_end_index = [int]$extraRows[-1].Index
                before_old_id = $null
                rows = $extraRows
            }) | Out-Null
        }
        return [pscustomobject]@{ ChangeType = 'insertion'; Insertions = $insertions.ToArray(); Deletions = @() }
    }

    if ($NewRows.Count -lt $OldRows.Count) {
        $oldIndex = 0
        $newIndex = 0
        while ($newIndex -lt $NewRows.Count) {
            if ($oldIndex -ge $OldRows.Count) { throw "Recovered CN source contains an unexpected paragraph after old CN paragraph $($OldRows.Count)." }
            if ([string]$OldRows[$oldIndex].Content -ceq [string]$NewRows[$newIndex].Content) {
                $oldIndex++
                $newIndex++
                continue
            }

            $deletedStart = $oldIndex
            $deletedRows = New-Object System.Collections.Generic.List[object]
            while ($oldIndex -lt $OldRows.Count -and [string]$OldRows[$oldIndex].Content -cne [string]$NewRows[$newIndex].Content) {
                $deletedRows.Add($OldRows[$oldIndex]) | Out-Null
                $oldIndex++
            }
            if ($oldIndex -ge $OldRows.Count) {
                throw "Recovered CN source does not preserve new CN paragraph $($newIndex + 1)."
            }
            $deletions.Add([pscustomobject]@{
                old_start_index = [int]$OldRows[$deletedStart].Index
                old_end_index = [int]$OldRows[$oldIndex - 1].Index
                rows = @($deletedRows | ForEach-Object { $_ })
            }) | Out-Null
        }
        if ($oldIndex -lt $OldRows.Count) {
            $deletedRows = @($OldRows[$oldIndex..($OldRows.Count - 1)])
            $deletions.Add([pscustomobject]@{
                old_start_index = [int]$deletedRows[0].Index
                old_end_index = [int]$deletedRows[-1].Index
                rows = $deletedRows
            }) | Out-Null
        }
        return [pscustomobject]@{ ChangeType = 'deletion'; Insertions = @(); Deletions = $deletions.ToArray() }
    }

    throw 'Recovered CN source contains no paragraph count change; replacements and content-only rewrites are not allowed.'
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookRoot = Split-Path -Parent $resolvedAlignment
$bookPath = Join-Path $bookRoot 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath

Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments do not need source recovery.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$book.blocks_sha256) { throw 'book.json blocks hash does not match blocks.tsv.' }
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) { throw 'alignment_config.json changed after initialization.' }
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) {
    throw 'book.json does not describe the requested alignment directory.'
}

$currentJobId = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'
$currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$currentJob = $null
$currentJobFiles = New-Object System.Collections.Generic.List[string]
$currentJobFileHashes = @{}
if ($currentJobId) {
    if (-not (Test-Path -LiteralPath $currentJobPath -PathType Leaf)) {
        throw 'state.json registers a current job, but current_job.json is missing.'
    }
    $currentJob = Read-JsonFile -Path $currentJobPath
    if ([string]$currentJob.job_id -ne $currentJobId -or [string]$currentJob.blocks_sha256 -ne [string]$state.blocks_sha256) {
        throw 'The registered current job does not match state.json or the frozen blocks.'
    }
    $currentJobFiles.Add($currentJobPath) | Out-Null
    if (Test-Path -LiteralPath $currentResultPath -PathType Leaf) { $currentJobFiles.Add($currentResultPath) | Out-Null }
    foreach ($artifactName in @((Get-CurrentAlignmentArtifactNames) | Where-Object { $_ -notin @('current_job.json', 'current_result.jsonl') })) {
        $artifactPath = Join-Path $resolvedAlignment $artifactName
        if ((Test-Path -LiteralPath $artifactPath -PathType Leaf) -and -not $currentJobFiles.Contains($artifactPath)) { $currentJobFiles.Add($artifactPath) | Out-Null }
    }
    foreach ($directoryName in @('jobs', 'results', 'validated')) {
        $directory = Join-Path $resolvedAlignment $directoryName
        foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) {
            if (-not $currentJobFiles.Contains($file.FullName)) { $currentJobFiles.Add($file.FullName) | Out-Null }
        }
    }
    foreach ($path in $currentJobFiles) { $currentJobFileHashes[$path] = Get-FileSha256 -Path $path }
}

$oldBlocksPath = [string]$state.blocks_path
$oldBlocks = Get-BlocksData -BlocksPath $oldBlocksPath
$oldCnPath = [string]$book.cn_input.copied_path
$oldSourcePath = [string]$book.cn_input.source_path
if (-not (Test-Path -LiteralPath $oldCnPath -PathType Leaf)) { throw "Frozen CN input is missing: $oldCnPath" }
if (-not (Test-Path -LiteralPath $oldSourcePath -PathType Leaf)) { throw "Converted CN source is missing: $oldSourcePath" }
if ((Get-FileSha256 -Path $oldCnPath) -ne [string]$book.cn_input.sha256) { throw 'Frozen CN input hash does not match book.json.' }
if ((Get-FileSha256 -Path $oldCnPath) -ne (Get-FileSha256 -Path $oldSourcePath)) { throw 'Frozen CN input and converted CN source differ.' }
if ([int]$book.cn_input.paragraphs -ne $oldBlocks.CN.Count) { throw 'book.json CN paragraph count differs from blocks.tsv.' }

$projectRoot = Split-Path -Parent $scriptDir
$resolvedRecovered = if ([IO.Path]::IsPathRooted($RecoveredCnTxt)) {
    [IO.Path]::GetFullPath($RecoveredCnTxt)
} else {
    [IO.Path]::GetFullPath((Join-Path $projectRoot $RecoveredCnTxt))
}
if (-not (Test-Path -LiteralPath $resolvedRecovered -PathType Leaf)) { throw "Recovered CN TXT is missing: $resolvedRecovered" }
if ([IO.Path]::GetExtension($resolvedRecovered) -ine '.txt') { throw 'Recovered CN source must be a TXT file.' }

$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('cn-source-recovery-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'
$stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null

$stageCnPath = Join-Path $stageInput (([IO.Path]::GetFileNameWithoutExtension($oldCnPath)) + '.txt')
$stageJpPath = Join-Path $stageInput ([IO.Path]::GetFileName($book.jp_input.copied_path))
Copy-Item -LiteralPath $resolvedRecovered -Destination $stageCnPath
Copy-Item -LiteralPath ([string]$book.jp_input.copied_path) -Destination $stageJpPath
& (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $stageInput -WorkingDir $stageWorking
$newBlocksPath = Join-Path $stageWorking 'blocks.tsv'
$newBlocks = Get-BlocksData -BlocksPath $newBlocksPath

if ($newBlocks.JP.Count -ne $oldBlocks.JP.Count) { throw 'CN source recovery changed the JP block count.' }
for ($i = 0; $i -lt $oldBlocks.JP.Count; $i++) {
    foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind', 'Content')) {
        if ([string]$oldBlocks.JP[$i].$property -cne [string]$newBlocks.JP[$i].$property) {
            throw "CN source recovery changed JP block $($i + 1) property $property."
        }
    }
}

$change = Get-AffectedRanges -OldRows @($oldBlocks.CN) -NewRows @($newBlocks.CN)
$insertions = @($change.Insertions)
$deletions = @($change.Deletions)
$changeType = [string]$change.ChangeType
$rangeCount = if ($changeType -eq 'insertion') { $insertions.Count } else { $deletions.Count }
if ($rangeCount -ne 1) {
    throw "CN source recovery requires exactly one contiguous inserted or deleted paragraph range; found $rangeCount ranges."
}
$affectedCount = if ($changeType -eq 'insertion') { $newBlocks.CN.Count - $oldBlocks.CN.Count } else { $oldBlocks.CN.Count - $newBlocks.CN.Count }
if ($affectedCount -lt 1 -or $affectedCount -gt 300) {
    throw "CN source recovery must change between 1 and 300 paragraphs; found $affectedCount."
}

foreach ($insertion in $insertions) {
    $oldBoundaryIndex = if ($insertion.before_old_id) {
        [int]$oldBlocks.ById[[string]$insertion.before_old_id].Index
    } else {
        $oldBlocks.CN.Count + 1
    }
    if ($oldBoundaryIndex -lt [int]$state.cn_next_index) {
        throw "Recovered CN source inserts content into the committed prefix before old CN index $oldBoundaryIndex."
    }
}
foreach ($deletion in $deletions) {
    if ([int]$deletion.old_start_index -lt [int]$state.cn_next_index) {
        throw "Recovered CN source deletes content from the committed prefix at old CN index $($deletion.old_start_index)."
    }
}

$stateHashBefore = Get-FileSha256 -Path $statePath
$bookHashBefore = Get-FileSha256 -Path $bookPath
$blocksHashBefore = Get-FileSha256 -Path $oldBlocksPath
$oldCnHashBefore = Get-FileSha256 -Path $oldCnPath
$oldSourceHashBefore = Get-FileSha256 -Path $oldSourcePath
$newCnHash = Get-FileSha256 -Path $resolvedRecovered
$newBlocksHash = Get-FileSha256 -Path $newBlocksPath
$converterPath = Join-Path $projectRoot 'convert_ebook_to_txt.ps1'
$recoveryRecord = [ordered]@{
    action = 'cn_source_recovery'
    recovery_mode = 'converted_source_replacement'
    change_type = $changeType
    inserted_cn_count = [Math]::Max(0, $newBlocks.CN.Count - $oldBlocks.CN.Count)
    inserted_cn_ranges = @($insertions | ForEach-Object {
        [ordered]@{
            new_start_index = $_.new_start_index
            new_end_index = $_.new_end_index
            before_old_id = $_.before_old_id
            ids = @($_.rows | ForEach-Object { [string]$_.ID })
            content_sha256 = @($_.rows | ForEach-Object { [ordered]@{ id = [string]$_.ID; sha256 = (Get-StringSha256 -Text ([string]$_.Content)); characters = ([string]$_.Content).Length } })
        }
    })
    deleted_cn_count = [Math]::Max(0, $oldBlocks.CN.Count - $newBlocks.CN.Count)
    deleted_cn_ranges = @($deletions | ForEach-Object {
        [ordered]@{
            old_start_index = $_.old_start_index
            old_end_index = $_.old_end_index
            ids = @($_.rows | ForEach-Object { [string]$_.ID })
            content_sha256 = @($_.rows | ForEach-Object { [ordered]@{ id = [string]$_.ID; sha256 = (Get-StringSha256 -Text ([string]$_.Content)); characters = ([string]$_.Content).Length } })
        }
    })
    previous_cn_paragraphs = $oldBlocks.CN.Count
    current_cn_paragraphs = $newBlocks.CN.Count
    previous_cn_input_sha256 = $oldCnHashBefore
    current_cn_input_sha256 = $newCnHash
    previous_source_sha256 = $oldSourceHashBefore
    current_source_sha256 = $newCnHash
    previous_blocks_sha256 = $blocksHashBefore
    current_blocks_sha256 = $newBlocksHash
    converter_path = [IO.Path]::GetFullPath($converterPath)
    converter_sha256 = Get-FileSha256 -Path $converterPath
    evidence_reference = $(if ([string]::IsNullOrWhiteSpace($EvidenceReference)) { $null } else { $EvidenceReference.Trim() })
    invalidated_current_job_id = $currentJobId
    reason = $Reason.Trim()
}

Write-Host ("Validated CN source recovery: {0} inserted, {1} deleted paragraph(s), CN {2} -> {3}." -f $recoveryRecord.inserted_cn_count, $recoveryRecord.deleted_cn_count, $recoveryRecord.previous_cn_paragraphs, $recoveryRecord.current_cn_paragraphs)
foreach ($range in @($recoveryRecord.inserted_cn_ranges)) {
    Write-Host ("  New CN {0}..{1}; before old ID {2}" -f $range.new_start_index, $range.new_end_index, $range.before_old_id)
}
foreach ($range in @($recoveryRecord.deleted_cn_ranges)) {
    Write-Host ("  Deleted old CN {0}..{1}" -f $range.old_start_index, $range.old_end_index)
}
if (-not $Apply) {
    Write-Host 'No formal files were changed. Re-run with -Apply after reviewing the recovery ranges.'
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
    return
}

if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or
    (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore -or
    (Get-FileSha256 -Path $oldBlocksPath) -ne $blocksHashBefore -or
    (Get-FileSha256 -Path $oldCnPath) -ne $oldCnHashBefore -or
    (Get-FileSha256 -Path $oldSourcePath) -ne $oldSourceHashBefore) {
    throw 'Formal source files changed during recovery preparation; no files were updated.'
}
foreach ($path in $currentJobFiles) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-FileSha256 -Path $path) -ne [string]$currentJobFileHashes[$path]) {
        throw "The current job changed during source recovery preparation: $path"
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("cn-source-recovery-$stamp")
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$archived = New-Object System.Collections.Generic.List[object]
function Archive-File {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $destination = Join-Path $revisionDir $Name
    Copy-Item -LiteralPath $Path -Destination $destination
    $archived.Add([ordered]@{ path = $Name; sha256 = Get-FileSha256 -Path $Path }) | Out-Null
}
Archive-File -Path $oldCnPath -Name 'cn_input.before.txt'
if ([IO.Path]::GetFullPath($oldSourcePath) -ne [IO.Path]::GetFullPath($oldCnPath)) { Archive-File -Path $oldSourcePath -Name 'cn_source.before.txt' }
Archive-File -Path $resolvedRecovered -Name 'cn_recovered.before.txt'
Archive-File -Path $oldBlocksPath -Name 'blocks.before.tsv'
Archive-File -Path $statePath -Name 'state.before.json'
Archive-File -Path $bookPath -Name 'book.before.json'
Archive-File -Path (Join-Path $resolvedAlignment 'BLOCKED.md') -Name 'BLOCKED.before.md'
$invalidatedCurrentJobDir = $null
if ($currentJobFiles.Count -gt 0) {
    $invalidatedCurrentJobDir = Join-Path $revisionDir 'invalidated_current_job'
    New-Item -ItemType Directory -Force -Path $invalidatedCurrentJobDir | Out-Null
    foreach ($path in $currentJobFiles) {
        $destination = Join-Path $invalidatedCurrentJobDir ([IO.Path]::GetFileName($path))
        Copy-Item -LiteralPath $path -Destination $destination
        if ((Get-FileSha256 -Path $destination) -ne [string]$currentJobFileHashes[$path]) {
            throw "Archived current-job file hash mismatch: $path"
        }
    }
}

Copy-Item -LiteralPath $resolvedRecovered -Destination $oldCnPath -Force
Copy-Item -LiteralPath $resolvedRecovered -Destination $oldSourcePath -Force
Copy-Item -LiteralPath $newBlocksPath -Destination $oldBlocksPath -Force

$currentCnHash = Get-FileSha256 -Path $oldCnPath
$currentBlocksHash = Get-FileSha256 -Path $oldBlocksPath
if ($currentCnHash -ne $newCnHash -or $currentBlocksHash -ne $newBlocksHash) { throw 'Recovered CN input or blocks hash mismatch after staging.' }

$book.cn_input.sha256 = $currentCnHash
$book.cn_input.paragraphs = $newBlocks.CN.Count
$book.blocks_sha256 = $currentBlocksHash
$state.cn_end_index = $newBlocks.CN.Count
$state.blocks_sha256 = $currentBlocksHash
$state.current_job_id = $null
$state.current_job_path = $null
$state.completed = $false
$state.updated_at = (Get-Date).ToString('o')
$revisionRecord = [ordered]@{
    applied_at = (Get-Date).ToString('o')
    run_id = [string]$state.run_id
    action = $recoveryRecord.action
    recovery_mode = $recoveryRecord.recovery_mode
    change_type = $recoveryRecord.change_type
    inserted_cn_count = $recoveryRecord.inserted_cn_count
    inserted_cn_ranges = $recoveryRecord.inserted_cn_ranges
    deleted_cn_count = $recoveryRecord.deleted_cn_count
    deleted_cn_ranges = $recoveryRecord.deleted_cn_ranges
    previous_cn_paragraphs = $recoveryRecord.previous_cn_paragraphs
    current_cn_paragraphs = $recoveryRecord.current_cn_paragraphs
    previous_cn_input_sha256 = $recoveryRecord.previous_cn_input_sha256
    current_cn_input_sha256 = $currentCnHash
    previous_source_sha256 = $recoveryRecord.previous_source_sha256
    current_source_sha256 = (Get-FileSha256 -Path $oldSourcePath)
    previous_blocks_sha256 = $recoveryRecord.previous_blocks_sha256
    current_blocks_sha256 = $currentBlocksHash
    converter_path = $recoveryRecord.converter_path
    converter_sha256 = $recoveryRecord.converter_sha256
    evidence_reference = $recoveryRecord.evidence_reference
    invalidated_current_job_id = $currentJobId
    invalidated_current_job_files = @($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    reason = $recoveryRecord.reason
    revision_dir = $revisionDir
}
if (@($state.PSObject.Properties.Name) -contains 'source_revisions') {
    $state.source_revisions = @(@($state.source_revisions) + $revisionRecord)
} else {
    $state | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
}
if (@($book.PSObject.Properties.Name) -contains 'source_revisions') {
    $book.source_revisions = @(@($book.source_revisions) + $revisionRecord)
} else {
    $book | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
}

$revisionManifest = [ordered]@{
    schema_version = 1
    run_id = [string]$state.run_id
    created_at = (Get-Date).ToString('o')
    action = 'cn_source_recovery'
    reason = $Reason.Trim()
    source_revision = $revisionRecord
    archived_files = @($archived | ForEach-Object { $_ })
}
$revisionManifestPath = Join-Path $revisionDir 'cn-source-recovery.json'
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-JsonAtomic -Path $bookPath -Value $book
Write-JsonAtomic -Path $statePath -Value $state
foreach ($path in $currentJobFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -PathType Leaf) {
    Remove-Item -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -Force
}
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'cn_source_recovered' -Data ([ordered]@{
    run_id = [string]$state.run_id
    revision_dir = $revisionDir
    revision_manifest_sha256 = Get-FileSha256 -Path $revisionManifestPath
    recovery_mode = $revisionRecord.recovery_mode
    change_type = $revisionRecord.change_type
    inserted_cn_count = $revisionRecord.inserted_cn_count
    deleted_cn_count = $revisionRecord.deleted_cn_count
    previous_cn_paragraphs = $revisionRecord.previous_cn_paragraphs
    current_cn_paragraphs = $revisionRecord.current_cn_paragraphs
    jp_cursor = [int]$state.jp_next_index
    cn_cursor = [int]$state.cn_next_index
    current_blocks_sha256 = $currentBlocksHash
    invalidated_current_job_id = $currentJobId
    evidence_reference = $revisionRecord.evidence_reference
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'source_recovered' -Message 'CN source recovery applied; review the new blocks and create the replacement job.'
Write-Host ("Applied CN source recovery: {0}" -f $revisionDir)
Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $state.jp_next_index, $state.cn_next_index)
if ($currentJobId) { Write-Host ("Invalidated and archived current job: {0}" -f $currentJobId) }
Write-Host 'Run make_alignment_job.ps1 with the same AlignmentDir to create the replacement job.'
Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
