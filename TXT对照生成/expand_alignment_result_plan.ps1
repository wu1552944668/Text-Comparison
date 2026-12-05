param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-PropertyNames {
    param([Parameter(Mandatory = $true)]$Value)
    return @($Value.PSObject.Properties.Name)
}

function Assert-RequiredProperties {
    param(
        [Parameter(Mandatory = $true)]$Record,
        [Parameter(Mandatory = $true)][string[]]$Names,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $properties = Get-PropertyNames -Value $Record
    $missing = @($Names | Where-Object { $properties -notcontains $_ })
    if ($missing.Count -gt 0) { throw "$Label is missing field(s): $($missing -join ', ')." }
}

function Get-ExpectedMappingType {
    param([int]$JpCount, [int]$CnCount)
    if ($JpCount -eq 1 -and $CnCount -eq 1) { return '1:1' }
    if ($JpCount -eq 1 -and $CnCount -gt 1) { return '1:N' }
    if ($JpCount -gt 1 -and $CnCount -eq 1) { return 'N:1' }
    if ($JpCount -gt 1 -and $CnCount -gt 1) { return 'N:M' }
    if ($JpCount -gt 0 -and $CnCount -eq 0) { return 'jp_only' }
    if ($JpCount -eq 0 -and $CnCount -gt 0) { return 'cn_only' }
    return $null
}

function Get-FileSnapshot {
    param([Parameter(Mandatory = $true)][string[]]$Paths)
    $snapshot = @{}
    foreach ($path in $Paths) {
        $snapshot[$path] = if (Test-Path -LiteralPath $path -PathType Leaf) { [IO.File]::ReadAllBytes($path) } else { $null }
    }
    return $snapshot
}

function Restore-FileSnapshot {
    param([Parameter(Mandatory = $true)]$Snapshot)
    foreach ($path in $Snapshot.Keys) {
        $bytes = $Snapshot[$path]
        if ($null -eq $bytes) {
            if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path -Force }
        } else {
            [IO.File]::WriteAllBytes($path, [byte[]]$bytes)
        }
    }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$planPath = Join-Path $resolvedAlignment 'current_result_plan.jsonl'
$manifestPath = Join-Path $resolvedAlignment 'current_result_plan.expansion.json'
$resultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$reviewPath = Join-Path $resolvedAlignment 'current_semantic_review.jsonl'
$boundaryPath = Join-Path $resolvedAlignment 'current_semantic_boundary.json'
$approvalPath = Join-Path $resolvedAlignment 'current_semantic_approval.json'

$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
$job = Read-JsonFile -Path $jobPath
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
if ([string]$job.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'Current job uses a different blocks hash.' }

$planRecords = @(Get-JsonlRecords -Path $planPath)
$meta = $planRecords[0]
Assert-RequiredProperties -Record $meta -Names @('kind', 'schema_version', 'plan_type', 'run_id', 'job_id', 'state_sha256', 'job_sha256', 'blocks_sha256') -Label 'Plan metadata'
if ([string]$meta.kind -ne 'meta' -or [int]$meta.schema_version -ne 1 -or [string]$meta.plan_type -ne 'alignment_result_plan') {
    throw 'The first plan line must be schema-version 1 alignment_result_plan metadata.'
}
if ([string]$meta.run_id -ne [string]$state.run_id -or [string]$meta.job_id -ne [string]$job.job_id) { throw 'Plan metadata does not belong to the active run/job.' }
if ([string]$meta.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'Plan metadata blocks hash does not match state.json.' }
if ([string]$meta.state_sha256 -ne (Get-FileSha256 -Path $statePath) -or [string]$meta.job_sha256 -ne (Get-FileSha256 -Path $jobPath)) {
    throw 'State or current job changed since plan creation; replace the current job and create a new plan.'
}
if ($planRecords.Count -lt 2) { throw 'The result plan contains only metadata. Add at least one zip_1to1 or mapping record.' }
if (@($planRecords | Select-Object -Skip 1 | Where-Object { [string]$_.kind -eq 'meta' }).Count -gt 0) { throw 'Plan metadata is allowed only on the first line.' }

$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$config = Read-JsonFile -Path $state.config_path
$allowedTypes = @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')
$allowedDispositions = @('keep', 'drop_non_body', 'omit_user_approved', 'review')
$jpAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$cnAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
foreach ($item in @($job.jp_required)) { $jpAllowed.Add([string]$item.id) | Out-Null }
foreach ($item in @($job.cn_candidates)) { $cnAllowed.Add([string]$item.id) | Out-Null }
$jpSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$cnSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$expanded = New-Object System.Collections.Generic.List[object]
$previousJpEnd = 0
$previousCnEnd = 0
$expandedSeq = 1

for ($planIndex = 1; $planIndex -lt $planRecords.Count; $planIndex++) {
    $record = $planRecords[$planIndex]
    $planLine = $planIndex + 1
    Assert-RequiredProperties -Record $record -Names @('kind', 'seq', 'jp_start', 'jp_end', 'cn_start', 'cn_end', 'disposition', 'confidence', 'note') -Label "Plan line $planLine"
    if ([int]$record.seq -ne $planIndex) { throw "Plan line $planLine must use seq=$planIndex." }
    $kind = [string]$record.kind
    if ($kind -notin @('zip_1to1', 'mapping')) { throw "Plan line $planLine has unsupported kind '$kind'." }
    if ([string]$record.disposition -notin $allowedDispositions) { throw "Plan line $planLine has invalid disposition '$($record.disposition)'." }
    try { $confidence = [double]$record.confidence } catch { throw "Plan line $planLine has a non-numeric confidence." }
    if ($confidence -lt 0 -or $confidence -gt 1) { throw "Plan line $planLine confidence must be between 0 and 1." }
    if ([string]$record.disposition -eq 'keep' -and $confidence -lt [double]$config.minimum_keep_confidence) {
        throw "Plan line $planLine keep confidence $confidence is below the configured minimum."
    }

    $jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP')
    $cnRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
    foreach ($row in $jpRows) {
        if (-not $jpAllowed.Contains([string]$row.ID)) { throw "Plan line $planLine uses JP ID outside jp_required: $($row.ID)" }
        if (-not $jpSeen.Add([string]$row.ID)) { throw "JP ID is used more than once in the plan: $($row.ID)" }
    }
    foreach ($row in $cnRows) {
        if (-not $cnAllowed.Contains([string]$row.ID)) { throw "Plan line $planLine uses CN ID outside cn_candidates: $($row.ID)" }
        if (-not $cnSeen.Add([string]$row.ID)) { throw "CN ID is used more than once in the plan: $($row.ID)" }
    }
    if ($jpRows.Count -gt 0) {
        if ([int]$jpRows[0].Index -le $previousJpEnd) { throw "Plan line $planLine JP order is not strictly increasing." }
        $previousJpEnd = [int]$jpRows[-1].Index
    }
    if ($cnRows.Count -gt 0) {
        if ([int]$cnRows[0].Index -le $previousCnEnd) { throw "Plan line $planLine CN order is not strictly increasing." }
        $previousCnEnd = [int]$cnRows[-1].Index
    }

    if ($kind -eq 'zip_1to1') {
        if ($jpRows.Count -eq 0 -or $cnRows.Count -eq 0 -or $jpRows.Count -ne $cnRows.Count) {
            throw "Plan line $planLine zip_1to1 requires non-empty JP/CN ranges with equal paragraph counts."
        }
        foreach ($offset in 0..($jpRows.Count - 1)) {
            $expanded.Add([ordered]@{
                job_id = [string]$job.job_id
                seq = $expandedSeq
                jp_start = [string]$jpRows[$offset].ID
                jp_end = [string]$jpRows[$offset].ID
                cn_start = [string]$cnRows[$offset].ID
                cn_end = [string]$cnRows[$offset].ID
                type = '1:1'
                disposition = [string]$record.disposition
                confidence = $confidence
                note = [string]$record.note
            }) | Out-Null
            $expandedSeq++
        }
        continue
    }

    Assert-RequiredProperties -Record $record -Names @('type') -Label "Plan line $planLine mapping"
    $mappingType = [string]$record.type
    if ($mappingType -notin $allowedTypes) { throw "Plan line $planLine has invalid mapping type '$mappingType'." }
    $expectedType = Get-ExpectedMappingType -JpCount $jpRows.Count -CnCount $cnRows.Count
    if ($mappingType -ne 'unresolved' -and $mappingType -ne $expectedType) {
        throw "Plan line $planLine type '$mappingType' does not match its ranges (expected '$expectedType')."
    }
    if ($mappingType -eq 'unresolved' -and ($jpRows.Count + $cnRows.Count) -eq 0) { throw "Plan line $planLine unresolved mapping must contain at least one ID." }
    if ($mappingType -in @('jp_only', 'cn_only') -and [string]$record.disposition -eq 'keep') { throw "Plan line $planLine one-sided content cannot use disposition=keep." }
    if ($mappingType -eq 'unresolved' -and [string]$record.disposition -ne 'review') { throw "Plan line $planLine unresolved content must use disposition=review." }
    $expanded.Add([ordered]@{
        job_id = [string]$job.job_id
        seq = $expandedSeq
        jp_start = if ($jpRows.Count -gt 0) { [string]$jpRows[0].ID } else { $null }
        jp_end = if ($jpRows.Count -gt 0) { [string]$jpRows[-1].ID } else { $null }
        cn_start = if ($cnRows.Count -gt 0) { [string]$cnRows[0].ID } else { $null }
        cn_end = if ($cnRows.Count -gt 0) { [string]$cnRows[-1].ID } else { $null }
        type = $mappingType
        disposition = [string]$record.disposition
        confidence = $confidence
        note = [string]$record.note
    }) | Out-Null
    $expandedSeq++
}

if ([string]$job.mode -in @('normal', 'jp_tail')) {
    foreach ($item in @($job.jp_required)) {
        if (-not $jpSeen.Contains([string]$item.id)) { throw "Required JP ID is not covered by the plan: $($item.id)" }
    }
}
if ([string]$job.mode -eq 'cn_tail') {
    foreach ($item in @($job.cn_candidates)) {
        if (-not $cnSeen.Contains([string]$item.id)) { throw "Required CN tail ID is not covered by the plan: $($item.id)" }
    }
}
if ($cnSeen.Count -gt 0) {
    $expectedCn = [int]$state.cn_next_index
    foreach ($index in @($cnSeen | ForEach-Object { [int]$blocks.ById[$_].Index } | Sort-Object)) {
        if ($index -ne $expectedCn) { throw "CN IDs in the plan must form a contiguous prefix from index $($state.cn_next_index); expected $expectedCn, found $index." }
        $expectedCn++
    }
    $lastCandidate = @($job.cn_candidates)[-1]
    if ([string]$job.mode -eq 'normal' -and $null -ne $lastCandidate -and -not [bool]$job.cn_candidates_reach_end -and
        $expectedCn -gt [int]$state.cn_next_index -and $expectedCn - 1 -eq [int]$lastCandidate.index) {
        throw 'CN candidate buffer was exhausted. Replace the current job to expand the candidate window.'
    }
}

$resultText = (@($expanded | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n"
$planHash = Get-FileSha256 -Path $planPath
$stateHash = Get-FileSha256 -Path $statePath
$jobHash = Get-FileSha256 -Path $jobPath
$priorIteration = 0
if (Test-Path -LiteralPath $manifestPath -PathType Leaf) {
    $priorManifest = Read-JsonFile -Path $manifestPath
    if ([string]$priorManifest.job_id -ne [string]$job.job_id -or [string]$priorManifest.run_id -ne [string]$state.run_id) {
        throw 'The existing expansion manifest belongs to a different run/job.'
    }
    $priorIteration = if ($priorManifest.PSObject.Properties.Name -contains 'expansion_iteration') { [int]$priorManifest.expansion_iteration } else { 1 }
}

Write-Host ("Validated compact plan: {0} plan record(s) -> {1} formal mapping record(s)." -f ($planRecords.Count - 1), $expanded.Count)
Write-Host 'No semantic correspondence was inferred. Every expanded pair still requires the normal complete-window review.'
if (-not $Apply) {
    Write-Host 'No files were changed. Re-run with -Apply to write current_result.jsonl and generate semantic review drafts.'
    exit 0
}

$activePaths = @($resultPath, $manifestPath, $reviewPath, $boundaryPath, $approvalPath)
$snapshot = Get-FileSnapshot -Paths $activePaths
try {
    if ((Get-FileSha256 -Path $statePath) -ne $stateHash -or (Get-FileSha256 -Path $jobPath) -ne $jobHash -or (Get-FileSha256 -Path $planPath) -ne $planHash) {
        throw 'State, current job, or result plan changed during expansion preparation.'
    }
    Write-Utf8NoBom -Path $resultPath -Text $resultText
    $manifest = [ordered]@{
        schema_version = 1
        manifest_type = 'alignment_result_plan_expansion'
        run_id = [string]$state.run_id
        job_id = [string]$job.job_id
        state_sha256 = $stateHash
        job_sha256 = $jobHash
        blocks_sha256 = [string]$state.blocks_sha256
        plan_sha256 = $planHash
        expanded_result_sha256 = Get-FileSha256 -Path $resultPath
        plan_records = $planRecords.Count - 1
        expanded_mapping_records = $expanded.Count
        expansion_iteration = $priorIteration + 1
        expander_name = [IO.Path]::GetFileName($MyInvocation.MyCommand.Path)
        expander_sha256 = Get-FileSha256 -Path $MyInvocation.MyCommand.Path
        expanded_at = (Get-Date).ToString('o')
    }
    Write-JsonAtomic -Path $manifestPath -Value $manifest
    & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $resolvedAlignment
} catch {
    Restore-FileSnapshot -Snapshot $snapshot
    throw "Result-plan expansion failed and active artifacts were restored: $($_.Exception.Message)"
}

Write-Host ("Formal result: {0}" -f $resultPath)
Write-Host ("Expansion manifest: {0}" -f $manifestPath)
Write-Host 'Complete the full-window semantic review. If mappings change, edit the plan and run this expander again so the binding remains valid.'
