param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$planPath = Join-Path $resolvedAlignment 'current_result_plan.jsonl'
$manifestPath = Join-Path $resolvedAlignment 'current_result_plan.expansion.json'
$resultPath = Join-Path $resolvedAlignment 'current_result.jsonl'

$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
if ([bool]$state.completed) { throw 'Alignment is already complete.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
$job = Read-JsonFile -Path $jobPath
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
if ([string]$job.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'Current job uses a different blocks hash.' }
if (Test-Path -LiteralPath $resultPath -PathType Leaf) { throw 'current_result.jsonl already exists. Keep using the direct-result workflow or replace the current job.' }
if (Test-Path -LiteralPath $manifestPath -PathType Leaf) { throw 'An expansion manifest already exists without a formal result. Replace the current job to clear inconsistent active artifacts.' }

$meta = [ordered]@{
    kind = 'meta'
    schema_version = 1
    plan_type = 'alignment_result_plan'
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    review_mode = if ($job.PSObject.Properties.Name -contains 'review_mode') { [string]$job.review_mode } else { 'per_mapping' }
    state_sha256 = Get-FileSha256 -Path $statePath
    job_sha256 = Get-FileSha256 -Path $jobPath
    blocks_sha256 = [string]$state.blocks_sha256
    jp_required_count = @($job.jp_required).Count
    cn_candidate_count = @($job.cn_candidates).Count
    allowed_record_kinds = @('zip_1to1', 'mapping')
    policy = [ordered]@{
        compact_plan_is_not_semantic_alignment = $true
        zip_1to1_requires_full_window_semantic_read = $true
        all_jp_required_must_be_covered_once = $true
        cn_must_be_a_contiguous_prefix = $true
        expanded_result_requires_normal_semantic_review = $true
        corrections_must_update_and_reexpand_the_plan = $true
    }
    generated_at = (Get-Date).ToString('o')
}
$text = (Convert-RecordToJsonLine -Record $meta) + "`r`n"

Write-Host ("Validated compact result-plan creation for job {0}." -f $job.job_id)
Write-Host ("Plan path: {0}" -f $planPath)
if (-not $Apply) {
    Write-Host 'No files were changed. Re-run with -Apply to write the metadata line.'
    exit 0
}
if (Test-Path -LiteralPath $planPath -PathType Leaf) { throw 'current_result_plan.jsonl already exists; edit the existing plan instead of overwriting it.' }
Write-Utf8NoBom -Path $planPath -Text $text
Write-Host 'Add ordered zip_1to1 or mapping records after the metadata line, then run expand_alignment_result_plan.ps1.'
Write-Host 'zip_1to1 only removes repetitive ID entry; every expanded pair still requires full-window semantic reading.'
