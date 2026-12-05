param(
    [string]$AlignmentDir = ".\alignment",
    [Parameter(Mandatory = $true)][ValidatePattern('^batch-\d{4}-job-\d{6}$')][string]$JobId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply,
    [switch]$PreserveFinalOutput
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

if (-not $Apply) {
    throw 'Reopening committed work changes active alignment state. Re-run with -Apply after identifying the earliest affected job.'
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if ($PreserveFinalOutput -and ($state.PSObject.Properties.Name -notcontains 'completed_reopen_pending')) { throw 'PreserveFinalOutput is reserved for the controlled completed-run maintenance transaction.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne $state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.config_path) -ne $state.config_sha256) { throw 'alignment_config.json changed after initialization.' }

$jobMatch = [regex]::Match($JobId, '^batch-(?<batch>\d{4})-job-(?<job>\d{6})$')
$targetBatch = [int]$jobMatch.Groups['batch'].Value
$targetJobNumber = [int]$jobMatch.Groups['job'].Value
$activityPath = Join-Path $resolvedAlignment 'activity.jsonl'
$activity = @(Get-JsonlRecords -Path $activityPath)
$commitEvents = @($activity | Where-Object { $_.event -eq 'job_committed' })
$targetEvents = @($commitEvents | Where-Object { [string]$_.job_id -eq $JobId })
if ($targetEvents.Count -eq 0) { throw "No committed event exists for job: $JobId" }
$targetEvent = $targetEvents[-1]

$batchDir = Join-Path $resolvedAlignment 'batches'
$targetMappingPath = Join-Path $batchDir ('batch-{0:0000}.mapping.jsonl' -f $targetBatch)
if (-not (Test-Path -LiteralPath $targetMappingPath -PathType Leaf)) {
    throw "The active target batch mapping does not exist: $targetMappingPath"
}
$targetRecords = @(Get-JsonlRecords -Path $targetMappingPath)
if (@($targetRecords | Where-Object { [string]$_.job_id -eq $JobId }).Count -eq 0) {
    throw "The target job is not present in the active batch mapping: $JobId"
}

function Get-JobNumberFromName {
    param([string]$Name)
    $match = [regex]::Match($Name, 'job-(?<job>\d{6})')
    if (-not $match.Success) { return $null }
    return [int]$match.Groups['job'].Value
}

$remainingTargetRecords = @($targetRecords | Where-Object {
    (Get-JobNumberFromName -Name ([string]$_.job_id)) -lt $targetJobNumber
})
$activeRecords = New-Object System.Collections.Generic.List[object]
foreach ($file in @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' | Sort-Object Name)) {
    foreach ($record in (Get-JsonlRecords -Path $file.FullName)) { $activeRecords.Add($record) | Out-Null }
}
$invalidatedJobIds = @($activeRecords | Where-Object {
    (Get-JobNumberFromName -Name ([string]$_.job_id)) -ge $targetJobNumber
} | ForEach-Object { [string]$_.job_id } | Sort-Object -Unique)
if ($state.current_job_id -and (Get-JobNumberFromName -Name ([string]$state.current_job_id)) -ge $targetJobNumber) {
    $invalidatedJobIds = @($invalidatedJobIds + [string]$state.current_job_id | Sort-Object -Unique)
}

$targetReportPath = Join-Path $batchDir ('batch-{0:0000}.report.json' -f $targetBatch)
$targetReport = if (Test-Path -LiteralPath $targetReportPath -PathType Leaf) {
    Read-JsonFile -Path $targetReportPath
} else { $null }
if ($null -ne $targetReport) {
    $batchStartJp = [int]$targetReport.start_jp_index
    $batchStartCn = [int]$targetReport.start_cn_index
} else {
    $batchEvents = @($commitEvents | Where-Object { [int]$_.batch_number -eq $targetBatch } | Sort-Object timestamp)
    if ($batchEvents.Count -eq 0) { throw "Cannot determine start cursors for batch $targetBatch." }
    $batchStartJp = [int]$batchEvents[0].jp_cursor_before
    $batchStartCn = [int]$batchEvents[0].cn_cursor_before
}

$priorJobIds = @($remainingTargetRecords | ForEach-Object { [string]$_.job_id } | Sort-Object -Unique)
$priorCommitEvents = @(
    foreach ($priorJobId in $priorJobIds) {
        @($commitEvents | Where-Object { [string]$_.job_id -eq $priorJobId })[-1]
    }
)
$batchJpParagraphs = if ($priorCommitEvents.Count -gt 0) {
    [int](($priorCommitEvents | Measure-Object -Property jp_ids -Sum).Sum)
} else { 0 }
$batchInputCharacters = if ($priorCommitEvents.Count -gt 0) {
    [int](($priorCommitEvents | Measure-Object -Property input_characters -Sum).Sum)
} else { 0 }

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("rewind-$stamp-$JobId")
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$archived = New-Object System.Collections.Generic.List[object]

function Move-ToRevision {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $relative = [System.IO.Path]::GetRelativePath($resolvedAlignment, [System.IO.Path]::GetFullPath($Path))
    $destination = Join-Path $revisionDir $relative
    $parent = Split-Path -Parent $destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $hash = Get-FileSha256 -Path $Path
    Move-Item -LiteralPath $Path -Destination $destination
    $archived.Add([ordered]@{ path = $relative; sha256 = $hash }) | Out-Null
}

foreach ($directoryName in @('jobs', 'results', 'validated')) {
    $directory = Join-Path $resolvedAlignment $directoryName
    foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -ErrorAction SilentlyContinue)) {
        $number = Get-JobNumberFromName -Name $file.Name
        if ($null -ne $number -and $number -ge $targetJobNumber) { Move-ToRevision -Path $file.FullName }
    }
}
foreach ($fileName in @((Get-CurrentAlignmentArtifactNames) + @('BLOCKED.md', 'POST_RUN_AUDIT.md'))) {
    Move-ToRevision -Path (Join-Path $resolvedAlignment $fileName)
}
foreach ($file in @(Get-ChildItem -LiteralPath $batchDir -File -ErrorAction SilentlyContinue)) {
    $batchMatch = [regex]::Match($file.Name, '^batch-(?<batch>\d{4})\.(mapping\.jsonl|report\.json)$')
    if ($batchMatch.Success -and [int]$batchMatch.Groups['batch'].Value -ge $targetBatch) {
        Move-ToRevision -Path $file.FullName
    }
}
foreach ($directoryName in @('merged', 'output')) {
    $directory = Join-Path $resolvedAlignment $directoryName
    foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Recurse -ErrorAction SilentlyContinue)) {
        Move-ToRevision -Path $file.FullName
    }
}
if (-not $PreserveFinalOutput) {
    $layout = Get-AlignmentExportLayout -AlignmentDir $resolvedAlignment
    foreach ($path in @(Get-AlignmentExportArtifactPaths -AlignmentDir $resolvedAlignment)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        $relative = [IO.Path]::GetRelativePath($layout.OutputDir, $path)
        $destination = Join-Path $revisionDir ('final-output-before\' + $relative)
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        $hash = Get-FileSha256 -Path $path
        Copy-Item -LiteralPath $path -Destination $destination
        if ((Get-FileSha256 -Path $destination) -ne $hash -or (Get-FileSha256 -Path $path) -ne $hash) { throw 'Rewind output archive hash mismatch.' }
        Remove-Item -LiteralPath $path -Force
        $archived.Add([ordered]@{ path=('final-output-before\' + $relative); original_path=$path; sha256=$hash }) | Out-Null
    }
}

if ($remainingTargetRecords.Count -gt 0) {
    $remainingText = (@($remainingTargetRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n"
    Write-Utf8NoBom -Path $targetMappingPath -Text $remainingText
}

$state.jp_next_index = [int]$targetEvent.jp_cursor_before
$state.cn_next_index = [int]$targetEvent.cn_cursor_before
$state.job_number = $targetJobNumber
$state.batch_number = $targetBatch
$state.batch_start_jp_index = $batchStartJp
$state.batch_start_cn_index = $batchStartCn
$state.batch_jobs = $priorJobIds.Count
$state.batch_jp_paragraphs = $batchJpParagraphs
$state.batch_input_characters = $batchInputCharacters
$state.current_job_id = $null
$state.current_job_path = $null
$state.completed = $false
$state.updated_at = (Get-Date).ToString('o')
Write-JsonAtomic -Path $statePath -Value $state

$revisionManifest = [ordered]@{
    schema_version = 1
    run_id = $state.run_id
    created_at = (Get-Date).ToString('o')
    action = 'alignment_rewind'
    target_job_id = $JobId
    reason = $Reason
    restored_jp_index = [int]$state.jp_next_index
    restored_cn_index = [int]$state.cn_next_index
    invalidated_job_ids = $invalidatedJobIds
    archived_files = @($archived | ForEach-Object { $_ })
}
$revisionManifestPath = Join-Path $revisionDir 'revision.json'
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'alignment_rewound' -Data ([ordered]@{
    run_id = $state.run_id
    target_job_id = $JobId
    reason = $Reason
    revision_dir = $revisionDir
    revision_manifest_sha256 = Get-FileSha256 -Path $revisionManifestPath
    invalidated_job_ids = $invalidatedJobIds
    jp_cursor_after = [int]$state.jp_next_index
    cn_cursor_after = [int]$state.cn_next_index
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'alignment_rewound' -Message ("Reopened from {0}; continue by creating the replacement job." -f $JobId)

Write-Host ("Reopened alignment from: {0}" -f $JobId)
Write-Host ("Archived superseded artifacts: {0}" -f $revisionDir)
Write-Host ("Restored JP index: {0}; CN index: {1}" -f $state.jp_next_index, $state.cn_next_index)
Write-Host 'Run make_alignment_job.ps1 with the same AlignmentDir to create the replacement job.'
