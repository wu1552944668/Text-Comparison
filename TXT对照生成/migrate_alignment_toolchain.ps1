param(
    [string]$AlignmentDir = ".\alignment",
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$PreserveCurrentJob,
    [switch]$InvalidateCurrentJob,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

if (-not $Apply) {
    throw 'This changes the frozen toolchain manifest. Re-run with -Apply after reviewing the target alignment.'
}
if ($PreserveCurrentJob -and $InvalidateCurrentJob) {
    throw 'PreserveCurrentJob and InvalidateCurrentJob are mutually exclusive.'
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
$stateHashBefore = Get-FileSha256 -Path $statePath
if ([bool]$state.completed) { throw 'Completed alignments do not need toolchain migration.' }
if ($state.current_job_id -and -not $PreserveCurrentJob -and -not $InvalidateCurrentJob) {
    throw "Cannot migrate while a current job exists without -PreserveCurrentJob or -InvalidateCurrentJob: $($state.current_job_id)"
}
if (-not $state.current_job_id -and $PreserveCurrentJob) {
    throw '-PreserveCurrentJob was requested, but state.json has no current job.'
}
if (-not $state.current_job_id -and $InvalidateCurrentJob) {
    throw '-InvalidateCurrentJob was requested, but state.json has no current job.'
}
if ((Get-FileSha256 -Path $state.blocks_path) -ne $state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.config_path) -ne $state.config_sha256) { throw 'alignment_config.json changed after initialization.' }

$newToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
$oldToolchain = @($state.toolchain)
if ($oldToolchain.Count -eq 0) { throw 'The alignment has no frozen toolchain manifest.' }
$oldByPath = @{}
foreach ($entry in $oldToolchain) { $oldByPath[[string]$entry.path] = [string]$entry.sha256 }
$changed = @($newToolchain | Where-Object {
    -not $oldByPath.ContainsKey([string]$_.path) -or $oldByPath[[string]$_.path] -ne [string]$_.sha256
})
# A user-approved body omission may need the same controlled archive even after
# the toolchain is current; the existing current-job validation still applies.
$allowUnchangedInvalidation = [bool]$state.current_job_id -and [bool]$InvalidateCurrentJob
if ($changed.Count -eq 0 -and -not $allowUnchangedInvalidation) { throw 'The alignment already uses the current toolchain.' }

$currentJobId = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'
$currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$currentJobHashBefore = $null
$currentResultHashBefore = $null
$currentResultExistsBefore = $false
$currentReviewHashesBefore = @{}
$currentAuxiliaryHashesBefore = @{}
$currentJobFiles = New-Object System.Collections.Generic.List[string]
$currentJobFileHashes = @{}
if ($currentJobId) {
    $unsafeChanged = @($changed | Where-Object { [string]$_.name -notin @('make_alignment_job.ps1') })
    if ($unsafeChanged.Count -gt 0 -and -not $InvalidateCurrentJob) {
        throw "Cannot preserve a current job when changed files include: $(@($unsafeChanged | ForEach-Object { $_.name }) -join ', ')"
    }
    if (-not (Test-Path -LiteralPath $currentJobPath -PathType Leaf)) { throw 'state.json registers a current job, but current_job.json is missing.' }
    $currentJob = Read-JsonFile -Path $currentJobPath
    if ([string]$currentJob.job_id -ne $currentJobId) { throw 'current_job.json does not match state.json.' }
    if ([string]$currentJob.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'current_job.json uses a different blocks hash.' }
    $currentJobHashBefore = Get-FileSha256 -Path $currentJobPath
    $currentJobFiles.Add($currentJobPath) | Out-Null
    $currentResultExistsBefore = Test-Path -LiteralPath $currentResultPath -PathType Leaf
    if ($currentResultExistsBefore) {
        $currentResultHashBefore = Get-FileSha256 -Path $currentResultPath
        $currentJobFiles.Add($currentResultPath) | Out-Null
    }
    foreach ($reviewName in @('current_semantic_review.jsonl', 'current_semantic_boundary.json', 'current_semantic_approval.json')) {
        $reviewPath = Join-Path $resolvedAlignment $reviewName
        if (Test-Path -LiteralPath $reviewPath -PathType Leaf) {
            $currentReviewHashesBefore[$reviewPath] = Get-FileSha256 -Path $reviewPath
            $currentJobFiles.Add($reviewPath) | Out-Null
        }
    }
    foreach ($artifactName in @('current_result_plan.jsonl', 'current_result_plan.expansion.json', 'current_candidate_draft.json', 'current_candidate_result.jsonl')) {
        $artifactPath = Join-Path $resolvedAlignment $artifactName
        if (Test-Path -LiteralPath $artifactPath -PathType Leaf) {
            $currentAuxiliaryHashesBefore[$artifactPath] = Get-FileSha256 -Path $artifactPath
            $currentJobFiles.Add($artifactPath) | Out-Null
        }
    }
    if ($PreserveCurrentJob -and $currentAuxiliaryHashesBefore.Count -gt 0) {
        throw 'Cannot preserve a current job while compact-plan or candidate auxiliary artifacts exist; their state hash would become stale. Use -InvalidateCurrentJob so the artifacts are archived with the job.'
    }
    if ($InvalidateCurrentJob) {
        foreach ($directoryName in @('jobs', 'results', 'validated')) {
            $directory = Join-Path $resolvedAlignment $directoryName
            foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) {
                if (-not $currentJobFiles.Contains($file.FullName)) { $currentJobFiles.Add($file.FullName) | Out-Null }
            }
        }
        foreach ($path in $currentJobFiles) { $currentJobFileHashes[$path] = Get-FileSha256 -Path $path }
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("toolchain-migration-$stamp")
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$beforeStatePath = Join-Path $revisionDir 'state.before.json'
Copy-Item -LiteralPath $statePath -Destination $beforeStatePath
if ($currentJobId) {
    Copy-Item -LiteralPath $currentJobPath -Destination (Join-Path $revisionDir 'current_job.before.json')
    if ($currentResultExistsBefore) {
        Copy-Item -LiteralPath $currentResultPath -Destination (Join-Path $revisionDir 'current_result.before.jsonl')
    }
    foreach ($reviewPath in $currentReviewHashesBefore.Keys) {
        Copy-Item -LiteralPath $reviewPath -Destination (Join-Path $revisionDir (([IO.Path]::GetFileName($reviewPath)) + '.before'))
    }
    foreach ($artifactPath in $currentAuxiliaryHashesBefore.Keys) {
        Copy-Item -LiteralPath $artifactPath -Destination (Join-Path $revisionDir (([IO.Path]::GetFileName($artifactPath)) + '.before'))
    }
    if ($InvalidateCurrentJob) {
        $invalidatedDir = Join-Path $revisionDir 'invalidated_current_job'
        foreach ($path in $currentJobFiles) {
            New-Item -ItemType Directory -Force -Path $invalidatedDir | Out-Null
            Copy-Item -LiteralPath $path -Destination (Join-Path $invalidatedDir ([IO.Path]::GetFileName($path)))
        }
    }
}

if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore) { throw 'state.json changed during migration preparation; no active state was updated.' }
if ($currentJobId -and (Get-FileSha256 -Path $currentJobPath) -ne $currentJobHashBefore) {
    throw 'current_job.json changed during migration preparation; no active state was updated.'
}
if ($currentJobId) {
    $currentResultExistsNow = Test-Path -LiteralPath $currentResultPath -PathType Leaf
    if ($currentResultExistsNow -ne $currentResultExistsBefore) {
        throw 'current_result.jsonl appeared or disappeared during migration preparation; no active state was updated.'
    }
    if ($currentResultExistsNow -and (Get-FileSha256 -Path $currentResultPath) -ne $currentResultHashBefore) {
        throw 'current_result.jsonl changed during migration preparation; no active state was updated.'
    }
    foreach ($reviewPath in $currentReviewHashesBefore.Keys) {
        if (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf)) {
            throw "Current semantic review artifact disappeared during migration preparation: $reviewPath"
        }
        if ((Get-FileSha256 -Path $reviewPath) -ne [string]$currentReviewHashesBefore[$reviewPath]) {
            throw "Current semantic review artifact changed during migration preparation: $reviewPath"
        }
    }
    foreach ($artifactPath in $currentAuxiliaryHashesBefore.Keys) {
        if (-not (Test-Path -LiteralPath $artifactPath -PathType Leaf)) {
            throw "Current auxiliary artifact disappeared during migration preparation: $artifactPath"
        }
        if ((Get-FileSha256 -Path $artifactPath) -ne [string]$currentAuxiliaryHashesBefore[$artifactPath]) {
            throw "Current auxiliary artifact changed during migration preparation: $artifactPath"
        }
    }
}
if ($InvalidateCurrentJob) {
    foreach ($path in $currentJobFiles) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Invalidated current-job file disappeared during migration preparation: $path" }
        if ((Get-FileSha256 -Path $path) -ne [string]$currentJobFileHashes[$path]) {
            throw "Invalidated current-job file changed during migration preparation: $path"
        }
    }
}

$migrationInfo = [ordered]@{
    migrated_at = (Get-Date).ToString('o')
    reason = $Reason
    preserved_current_job = [bool]$currentJobId -and -not $InvalidateCurrentJob
    invalidated_current_job = [bool]$currentJobId -and [bool]$InvalidateCurrentJob
    current_job_id = $currentJobId
    previous_toolchain = @($oldToolchain)
    migration_revision_dir = $revisionDir
}
$state.toolchain = @($newToolchain)
if ($InvalidateCurrentJob) {
    $state.current_job_id = $null
    $state.current_job_path = $null
}
if (@($state.PSObject.Properties.Name) -contains 'toolchain_migration') {
    $state.toolchain_migration = $migrationInfo
} else {
    $state | Add-Member -MemberType NoteProperty -Name 'toolchain_migration' -Value $migrationInfo
}
$state.updated_at = (Get-Date).ToString('o')
Write-JsonAtomic -Path $statePath -Value $state

$manifest = [ordered]@{
    schema_version = 1
    run_id = [string]$state.run_id
    action = 'toolchain_migration'
    created_at = (Get-Date).ToString('o')
    reason = $Reason
    alignment_dir = $resolvedAlignment
    state_before_sha256 = Get-FileSha256 -Path $beforeStatePath
    previous_toolchain = @($oldToolchain)
    current_toolchain = @($newToolchain)
    changed_files = @($changed | ForEach-Object { $_.name })
    preserved_current_job = [bool]$currentJobId -and -not $InvalidateCurrentJob
    invalidated_current_job = [bool]$currentJobId -and [bool]$InvalidateCurrentJob
    current_job_id = $currentJobId
    current_job_sha256 = $currentJobHashBefore
    current_result_sha256 = $currentResultHashBefore
    invalidated_files = @($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
}
$manifestPath = Join-Path $revisionDir 'migration.json'
Write-JsonAtomic -Path $manifestPath -Value $manifest
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'toolchain_migrated' -Data ([ordered]@{
    run_id = [string]$state.run_id
    revision_dir = $revisionDir
    migration_manifest_sha256 = Get-FileSha256 -Path $manifestPath
    reason = $Reason
    changed_files = @($changed | ForEach-Object { $_.name })
    preserved_current_job = [bool]$currentJobId -and -not $InvalidateCurrentJob
    invalidated_current_job = [bool]$currentJobId -and [bool]$InvalidateCurrentJob
    current_job_id = $currentJobId
    current_job_sha256 = $currentJobHashBefore
    current_result_sha256 = $currentResultHashBefore
    invalidated_files = @($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    jp_cursor = [int]$state.jp_next_index
    cn_cursor = [int]$state.cn_next_index
})
$progressMessage = if ($currentJobId -and -not $InvalidateCurrentJob) {
    "Toolchain migration recorded; current job $currentJobId was preserved and may be committed."
} elseif ($currentJobId -and $InvalidateCurrentJob) {
    "Toolchain migration recorded; current job $currentJobId was invalidated and archived. Create its replacement."
} else {
    'Toolchain migration recorded; create the replacement job with the required JP lookahead.'
}
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'toolchain_migrated' -Message $progressMessage
Write-Host ("Toolchain migration applied: {0}" -f $revisionDir)
Write-Host ("Changed files: {0}" -f (@($changed | ForEach-Object { $_.name }) -join ', '))
if ($currentJobId -and -not $InvalidateCurrentJob) {
    Write-Host ("Preserved current job: {0}" -f $currentJobId)
    Write-Host 'The previous state, current job, and current result (if present) are archived. Review the migration record, then commit the preserved job.'
} elseif ($currentJobId -and $InvalidateCurrentJob) {
    foreach ($path in $currentJobFiles) { Remove-Item -LiteralPath $path -Force }
    Write-Host ("Invalidated and archived current job: {0}" -f $currentJobId)
    Write-Host 'Create the replacement job from the unchanged cursors.'
} else {
    Write-Host 'The previous state is archived. Create the replacement job only after reviewing the migration record.'
}
