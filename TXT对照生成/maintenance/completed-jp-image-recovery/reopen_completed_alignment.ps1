[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidatePattern('^batch-\d{4}-job-\d{6}$')][string]$JobId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [string]$RestoreOutputFrom,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$maintenanceDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$scriptDir = Split-Path -Parent (Split-Path -Parent $maintenanceDir)
$projectRoot = Split-Path -Parent $scriptDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-ActiveAlignmentHashes {
    param([Parameter(Mandatory = $true)][string]$Root)
    $hashes = @{}
    $files = New-Object System.Collections.Generic.List[object]
    foreach ($file in @(Get-ChildItem -LiteralPath $Root -File -ErrorAction Stop)) { $files.Add($file) | Out-Null }
    foreach ($directory in @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction Stop | Where-Object { $_.Name -ne 'revisions' })) {
        foreach ($file in @(Get-ChildItem -LiteralPath $directory.FullName -File -Recurse -ErrorAction Stop)) {
            $files.Add($file) | Out-Null
        }
    }
    foreach ($file in $files) {
        $fullPath = [IO.Path]::GetFullPath($file.FullName)
        $relativePath = [IO.Path]::GetRelativePath($Root, $fullPath)
        $hashes[$relativePath] = Get-FileSha256 -Path $fullPath
    }
    return $hashes
}

function Assert-HashSnapshotUnchanged {
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][hashtable]$Snapshot
    )
    $current = Get-ActiveAlignmentHashes -Root $Root
    if ($current.Count -ne $Snapshot.Count) { throw 'Active alignment files changed during completed-run preflight.' }
    foreach ($relativePath in $Snapshot.Keys) {
        if (-not $current.ContainsKey($relativePath) -or [string]$current[$relativePath] -ne [string]$Snapshot[$relativePath]) {
            throw "Active alignment file changed during completed-run preflight: $relativePath"
        }
    }
}

function Get-ToolchainDifferences {
    param([object[]]$Previous, [object[]]$Current)
    $previousByPath = @{}
    foreach ($entry in @($Previous)) { $previousByPath[[string]$entry.path] = [string]$entry.sha256 }
    $currentPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $changed = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @($Current)) {
        $path = [string]$entry.path
        $currentPaths.Add($path) | Out-Null
        if (-not $previousByPath.ContainsKey($path) -or [string]$previousByPath[$path] -ne [string]$entry.sha256) {
            $changed.Add([string]$entry.name) | Out-Null
        }
    }
    $removed = New-Object System.Collections.Generic.List[string]
    foreach ($entry in @($Previous)) {
        if (-not $currentPaths.Contains([string]$entry.path)) { $removed.Add([string]$entry.name) | Out-Null }
    }
    return [ordered]@{
        changed_or_added = @($changed | ForEach-Object { $_ })
        removed = @($removed | ForEach-Object { $_ })
    }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$activityPath = Join-Path $resolvedAlignment 'activity.jsonl'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath

if (-not [bool]$state.completed) { throw 'This maintenance entry only accepts completed alignments.' }
if ($state.current_job_id) { throw 'A completed alignment must not have a current job.' }
if ([string]::IsNullOrWhiteSpace($ApprovalReference.Trim())) { throw 'ApprovalReference cannot be empty.' }
if ([string]::IsNullOrWhiteSpace($Reason.Trim())) { throw 'Reason cannot be empty.' }
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) {
    throw 'book.json does not describe the requested alignment directory.'
}
if ([IO.Path]::GetFullPath([string]$book.blocks_path) -ne [IO.Path]::GetFullPath([string]$state.blocks_path)) {
    throw 'book.json and state.json use different blocks files.'
}
if ((Get-FileSha256 -Path ([string]$state.blocks_path)) -ne [string]$state.blocks_sha256 -or
    (Get-FileSha256 -Path ([string]$state.blocks_path)) -ne [string]$book.blocks_sha256) {
    throw 'blocks.tsv no longer matches the completed run.'
}
if ((Get-FileSha256 -Path ([string]$state.config_path)) -ne [string]$state.config_sha256) {
    throw 'alignment_config.json no longer matches the completed run.'
}
if (@($state.toolchain).Count -lt 1) { throw 'The completed alignment has no frozen toolchain manifest.' }

$requiredAlignmentArtifacts = @(
    (Join-Path $resolvedAlignment 'merged\alignment.jsonl'),
    (Join-Path $resolvedAlignment 'merged\merge-report.json')
)
foreach ($path in $requiredAlignmentArtifacts) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -le 0) {
        throw "Completed alignment artifact is missing or empty: $path"
    }
}

$finalOutputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
$outputExists = Test-Path -LiteralPath $finalOutputDir -PathType Container
$restoreSourceDir = $null
if (-not $outputExists) {
    if ([string]::IsNullOrWhiteSpace($RestoreOutputFrom)) {
        throw "The configured final output directory is missing; provide -RestoreOutputFrom with the preserved legacy output folder: $finalOutputDir"
    }
    $restoreSourceDir = [IO.Path]::GetFullPath($RestoreOutputFrom)
    if (-not (Test-Path -LiteralPath $restoreSourceDir -PathType Container)) {
        throw "RestoreOutputFrom is not an existing directory: $restoreSourceDir"
    }
} elseif (-not [string]::IsNullOrWhiteSpace($RestoreOutputFrom)) {
    $restoreSourceDir = [IO.Path]::GetFullPath($RestoreOutputFrom)
    if (-not (Test-Path -LiteralPath $restoreSourceDir -PathType Container)) {
        throw "RestoreOutputFrom is not an existing directory: $restoreSourceDir"
    }
}
$artifactRoot = if ($outputExists) { $finalOutputDir } else { $restoreSourceDir }
$finalArtifactNames = @(Get-AlignmentFinalArtifactNames -Book $book -OutputDir $artifactRoot)
$finalArtifacts = New-Object System.Collections.Generic.List[object]
foreach ($name in $finalArtifactNames) {
    $artifactRoot = if ($outputExists) { $finalOutputDir } else { $restoreSourceDir }
    $path = Join-Path $artifactRoot $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-Item -LiteralPath $path).Length -le 0) {
        throw "Completed final output is missing or empty: $path"
    }
    $finalArtifacts.Add([ordered]@{
        name = $name
        path = [IO.Path]::GetFullPath($path)
        target_path = [IO.Path]::GetFullPath((Join-Path $finalOutputDir $name))
        sha256 = Get-FileSha256 -Path $path
        bytes = [long](Get-Item -LiteralPath $path).Length
    }) | Out-Null
}

$activity = @(Get-JsonlRecords -Path $activityPath)
$targetEvents = @($activity | Where-Object { $_.event -eq 'job_committed' -and [string]$_.job_id -eq $JobId })
if ($targetEvents.Count -eq 0) { throw "No committed event exists for job: $JobId" }
$targetEvent = $targetEvents[-1]
$targetBatch = [int]([regex]::Match($JobId, '^batch-(?<batch>\d{4})-job-\d{6}$').Groups['batch'].Value)
$targetMappingPath = Join-Path $resolvedAlignment ('batches\batch-{0:0000}.mapping.jsonl' -f $targetBatch)
if (-not (Test-Path -LiteralPath $targetMappingPath -PathType Leaf) -or
    @((Get-JsonlRecords -Path $targetMappingPath) | Where-Object { [string]$_.job_id -eq $JobId }).Count -eq 0) {
    throw "The target job is not present in the active batch mapping: $JobId"
}

$newToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
$previousToolchain = @($state.toolchain)
$toolchainDifferences = Get-ToolchainDifferences -Previous $previousToolchain -Current $newToolchain
$maintenanceScriptPath = [IO.Path]::GetFullPath($MyInvocation.MyCommand.Path)
$maintenanceScriptHash = Get-FileSha256 -Path $maintenanceScriptPath
$activeHashesBefore = Get-ActiveAlignmentHashes -Root $resolvedAlignment
$stateHashBefore = Get-FileSha256 -Path $statePath
$bookHashBefore = Get-FileSha256 -Path $bookPath

$preflightRoot = Join-Path (Join-Path $projectRoot '_tmp') ('completed-reopen-preflight-' + [guid]::NewGuid().ToString('N'))
$shadowAlignment = Join-Path $preflightRoot 'alignment'
New-Item -ItemType Directory -Force -Path $preflightRoot | Out-Null
try {
    New-Item -ItemType Directory -Force -Path $shadowAlignment | Out-Null
    foreach ($item in @(Get-ChildItem -LiteralPath $resolvedAlignment -Force | Where-Object { $_.Name -ne 'revisions' })) {
        Copy-Item -LiteralPath $item.FullName -Destination (Join-Path $shadowAlignment $item.Name) -Recurse
    }
    $shadowStatePath = Join-Path $shadowAlignment 'state.json'
    $shadowState = Read-JsonFile -Path $shadowStatePath
    $shadowState.toolchain = @($newToolchain)
    if ($shadowState.PSObject.Properties.Name -notcontains 'completed_reopen_pending') { $shadowState | Add-Member -NotePropertyName completed_reopen_pending -NotePropertyValue @{ preflight=$true } }
    Write-JsonAtomic -Path $shadowStatePath -Value $shadowState
    & (Join-Path $scriptDir 'reopen_alignment_from_job.ps1') `
        -AlignmentDir $shadowAlignment -JobId $JobId -Reason ('Completed-run shadow preflight: ' + $Reason.Trim()) -PreserveFinalOutput -Apply
    $shadowAfter = Read-JsonFile -Path $shadowStatePath
    if ([bool]$shadowAfter.completed -or $shadowAfter.current_job_id -or
        [int]$shadowAfter.jp_next_index -ne [int]$targetEvent.jp_cursor_before -or
        [int]$shadowAfter.cn_next_index -ne [int]$targetEvent.cn_cursor_before) {
        throw 'Shadow preflight did not restore the expected completed-run cursors.'
    }
} finally {
    if (Test-Path -LiteralPath $preflightRoot -PathType Container) {
        Remove-Item -LiteralPath $preflightRoot -Recurse -Force
    }
}

Assert-HashSnapshotUnchanged -Root $resolvedAlignment -Snapshot $activeHashesBefore
if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore) {
    throw 'The completed alignment or book manifest changed during shadow preflight.'
}
foreach ($artifact in $finalArtifacts) {
    if ((Get-FileSha256 -Path ([string]$artifact.path)) -ne [string]$artifact.sha256) {
        throw "Completed final output changed during shadow preflight: $($artifact.name)"
    }
}

Write-Host ("Validated completed alignment reopen from: {0}" -f $JobId)
Write-Host ("Restore cursors: JP {0}; CN {1}." -f $targetEvent.jp_cursor_before, $targetEvent.cn_cursor_before)
Write-Host ("Toolchain changes: {0}" -f (@($toolchainDifferences.changed_or_added) -join ', '))
Write-Host ("Final outputs to archive: {0}" -f ($finalArtifactNames -join ', '))
if (-not $Apply) {
    Write-Host 'No formal files were changed. Re-run with -Apply after reviewing the target job and archive list.'
    return
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("completed-reopen-$stamp-$JobId")
$outputArchiveDir = Join-Path $revisionDir 'final-output-before'
New-Item -ItemType Directory -Force -Path $outputArchiveDir | Out-Null

if (-not $outputExists) {
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $finalOutputDir) | Out-Null
    Copy-Item -LiteralPath $restoreSourceDir -Destination $finalOutputDir -Recurse
    foreach ($artifact in $finalArtifacts) {
        if (-not (Test-Path -LiteralPath ([string]$artifact.target_path) -PathType Leaf) -or
            (Get-FileSha256 -Path ([string]$artifact.target_path)) -ne [string]$artifact.sha256) {
            throw "Restored final output does not match the preserved legacy artifact: $($artifact.name)"
        }
        $artifact.path = [string]$artifact.target_path
    }
}
Copy-Item -LiteralPath $statePath -Destination (Join-Path $revisionDir 'state.before.json')
Copy-Item -LiteralPath $bookPath -Destination (Join-Path $revisionDir 'book.json')
Copy-Item -LiteralPath $activityPath -Destination (Join-Path $revisionDir 'activity.before.jsonl')
foreach ($artifact in $finalArtifacts) {
    $destination = Join-Path $outputArchiveDir ([string]$artifact.name)
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
    Copy-Item -LiteralPath ([string]$artifact.path) -Destination $destination
    if ((Get-FileSha256 -Path $destination) -ne [string]$artifact.sha256) {
        throw "Archived final output hash mismatch: $($artifact.name)"
    }
}

$startedAt = (Get-Date).ToString('o')
$startManifest = [ordered]@{
    schema_version = 1
    action = 'completed_alignment_reopen_for_jp_image_recovery'
    phase = 'prepared'
    created_at = $startedAt
    run_id = [string]$state.run_id
    book_id = [string]$book.book_id
    alignment_dir = $resolvedAlignment
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    maintenance_script_path = $maintenanceScriptPath
    maintenance_script_sha256 = $maintenanceScriptHash
    state_before_sha256 = $stateHashBefore
    book_sha256 = $bookHashBefore
    previous_toolchain = @($previousToolchain)
    current_toolchain = @($newToolchain)
    changed_or_added_toolchain_files = @($toolchainDifferences.changed_or_added)
    removed_toolchain_files = @($toolchainDifferences.removed)
    expected_jp_cursor = [int]$targetEvent.jp_cursor_before
    expected_cn_cursor = [int]$targetEvent.cn_cursor_before
    archived_final_outputs = @($finalArtifacts | ForEach-Object { $_ })
    restore_output_from = $restoreSourceDir
}
$startManifestPath = Join-Path $revisionDir 'prepared.json'
Write-JsonAtomic -Path $startManifestPath -Value $startManifest

$migrationSummary = [ordered]@{
    started_at = $startedAt
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    revision_dir = $revisionDir
    maintenance_script_sha256 = $maintenanceScriptHash
    previous_toolchain_count = $previousToolchain.Count
    current_toolchain_count = $newToolchain.Count
}
$state.toolchain = @($newToolchain)
if (@($state.PSObject.Properties.Name) -contains 'completed_reopen_pending') {
    $state.completed_reopen_pending = $migrationSummary
} else {
    $state | Add-Member -MemberType NoteProperty -Name 'completed_reopen_pending' -Value $migrationSummary
}
$state.updated_at = (Get-Date).ToString('o')
Write-JsonAtomic -Path $statePath -Value $state
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'completed_alignment_reopen_started' -Data ([ordered]@{
    run_id = [string]$state.run_id
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    revision_dir = $revisionDir
    prepared_manifest_sha256 = Get-FileSha256 -Path $startManifestPath
    maintenance_script_sha256 = $maintenanceScriptHash
    changed_or_added_toolchain_files = @($toolchainDifferences.changed_or_added)
})

try {
    & (Join-Path $scriptDir 'reopen_alignment_from_job.ps1') `
        -AlignmentDir $resolvedAlignment -JobId $JobId -Reason $Reason.Trim() -PreserveFinalOutput -Apply
} catch {
    $failure = [ordered]@{
        schema_version = 1
        action = 'completed_alignment_reopen_for_jp_image_recovery'
        phase = 'failed_after_prepare'
        failed_at = (Get-Date).ToString('o')
        error = $_.Exception.Message
        final_outputs_remain_active = $true
    }
    Write-JsonAtomic -Path (Join-Path $revisionDir 'FAILED.json') -Value $failure
    throw
}

$reopenedState = Read-JsonFile -Path $statePath
if ([bool]$reopenedState.completed -or $reopenedState.current_job_id -or
    [int]$reopenedState.jp_next_index -ne [int]$targetEvent.jp_cursor_before -or
    [int]$reopenedState.cn_next_index -ne [int]$targetEvent.cn_cursor_before) {
    throw 'Completed alignment reopen finished with unexpected active state.'
}
$rewindEvents = @(Get-JsonlRecords -Path $activityPath | Where-Object {
    $_.event -eq 'alignment_rewound' -and [string]$_.target_job_id -eq $JobId
})
if ($rewindEvents.Count -eq 0) { throw 'The completed alignment reopen did not record an alignment_rewound event.' }
$rewindEvent = $rewindEvents[-1]

foreach ($artifact in $finalArtifacts) {
    $archivePath = Join-Path $outputArchiveDir ([string]$artifact.name)
    if ((Get-FileSha256 -Path $archivePath) -ne [string]$artifact.sha256 -or
        (Get-FileSha256 -Path ([string]$artifact.path)) -ne [string]$artifact.sha256) {
        throw "Final output changed before retirement: $($artifact.name)"
    }
    Remove-Item -LiteralPath ([string]$artifact.path) -Force
}

$historyRecord = [ordered]@{
    reopened_at = (Get-Date).ToString('o')
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    revision_dir = $revisionDir
    rewind_revision_dir = [string]$rewindEvent.revision_dir
    maintenance_script_sha256 = $maintenanceScriptHash
    archived_final_outputs = @($finalArtifacts | ForEach-Object { [string]$_.name })
}
$existingHistory = if (@($reopenedState.PSObject.Properties.Name) -contains 'completed_reopen_history') {
    @($reopenedState.completed_reopen_history)
} else { @() }
if (@($reopenedState.PSObject.Properties.Name) -contains 'completed_reopen_history') {
    $reopenedState.completed_reopen_history = @($existingHistory + $historyRecord)
} else {
    $reopenedState | Add-Member -MemberType NoteProperty -Name 'completed_reopen_history' -Value @($historyRecord)
}
if (@($reopenedState.PSObject.Properties.Name) -contains 'completed_reopen_pending') {
    $reopenedState.PSObject.Properties.Remove('completed_reopen_pending')
}
$reopenedState.updated_at = (Get-Date).ToString('o')
Write-JsonAtomic -Path $statePath -Value $reopenedState

$completedManifest = [ordered]@{
    schema_version = 1
    action = 'completed_alignment_reopen_for_jp_image_recovery'
    phase = 'reopened'
    completed_at = (Get-Date).ToString('o')
    run_id = [string]$reopenedState.run_id
    book_id = [string]$book.book_id
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    maintenance_script_path = $maintenanceScriptPath
    maintenance_script_sha256 = $maintenanceScriptHash
    state_before_sha256 = $stateHashBefore
    state_after_sha256 = Get-FileSha256 -Path $statePath
    previous_toolchain = @($previousToolchain)
    current_toolchain = @($newToolchain)
    changed_or_added_toolchain_files = @($toolchainDifferences.changed_or_added)
    removed_toolchain_files = @($toolchainDifferences.removed)
    restored_jp_index = [int]$reopenedState.jp_next_index
    restored_cn_index = [int]$reopenedState.cn_next_index
    rewind_revision_dir = [string]$rewindEvent.revision_dir
    archived_final_outputs = @($finalArtifacts | ForEach-Object { $_ })
}
$completedManifestPath = Join-Path $revisionDir 'completed-reopen.json'
Write-JsonAtomic -Path $completedManifestPath -Value $completedManifest
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'completed_alignment_reopened_for_jp_image_recovery' -Data ([ordered]@{
    run_id = [string]$reopenedState.run_id
    target_job_id = $JobId
    reason = $Reason.Trim()
    approval_reference = $ApprovalReference.Trim()
    revision_dir = $revisionDir
    completed_manifest_sha256 = Get-FileSha256 -Path $completedManifestPath
    rewind_revision_dir = [string]$rewindEvent.revision_dir
    jp_cursor = [int]$reopenedState.jp_next_index
    cn_cursor = [int]$reopenedState.cn_next_index
    archived_final_outputs = @($finalArtifactNames)
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'completed_reopened_for_image_recovery' `
    -Message ("Completed output archived; prepare the JP image transcription before replacement job {0}." -f $JobId)

Write-Host ("Reopened completed alignment from: {0}" -f $JobId)
Write-Host ("Maintenance archive: {0}" -f $revisionDir)
Write-Host ("Rewind archive: {0}" -f $rewindEvent.revision_dir)
Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $reopenedState.jp_next_index, $reopenedState.cn_next_index)
Write-Host 'The previous final outputs are archived and retired. Create the JP image transcription draft next; do not create a replacement job first.'
