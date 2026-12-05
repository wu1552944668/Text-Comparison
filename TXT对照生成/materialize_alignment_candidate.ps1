param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][string[]]$WindowId,
    [string]$CandidateDraftPath = '',
    [string]$OutputPath = '',
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
$job = Read-JsonFile -Path $jobPath
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
if ([string]$job.mode -ne 'normal') { throw 'Candidate materialization supports normal-mode jobs only.' }
$draftPath = if ([string]::IsNullOrWhiteSpace($CandidateDraftPath)) { Join-Path $resolvedAlignment 'current_candidate_draft.json' } else { Resolve-AlignmentPath -ScriptDir $scriptDir -Path $CandidateDraftPath }
$draft = Read-JsonFile -Path $draftPath
if ([string]$draft.job_id -ne [string]$job.job_id -or [string]$draft.run_id -ne [string]$state.run_id) { throw 'Candidate draft does not belong to the active run/job.' }
if ([string]$draft.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'Candidate draft blocks hash does not match state.json.' }
if ($draft.PSObject.Properties.Name -notcontains 'state_sha256' -or $draft.PSObject.Properties.Name -notcontains 'job_sha256') { throw 'Candidate draft lacks state/job hashes; regenerate it with the current candidate tool.' }
if ([string]$draft.state_sha256 -ne (Get-FileSha256 -Path $statePath) -or [string]$draft.job_sha256 -ne (Get-FileSha256 -Path $jobPath)) { throw 'State or current job changed since candidate draft generation; regenerate the candidate draft.' }
if ($draft.policy.PSObject.Properties.Name -contains 'full_window_semantic_read_required' -and -not [bool]$draft.policy.full_window_semantic_read_required) {
    throw 'Candidate draft policy does not require complete-window semantic reading; regenerate it with the current candidate tool.'
}

$selected = @($draft.windows | Where-Object { $WindowId -contains [string]$_.window_id })
if ($selected.Count -ne @($WindowId).Count) { throw 'Every -WindowId must identify a window in the candidate draft.' }
if (@($selected | Where-Object { $_.route -ne 'one_to_one_fast' }).Count -gt 0) { throw 'Only one_to_one_fast windows can be materialized automatically; mixed/manual windows require semantic range selection.' }
if (@($selected | Where-Object { [bool]$_.local_offset_risk -or [string]$_.risk_level -ne 'low' -or -not [bool]$_.ids_continuous -or [bool]$_.touches_candidate_end }).Count -gt 0) { throw 'Selected candidate window has a boundary or local-offset risk.' }
if (@($selected | Where-Object { @($_.checkpoints).Count -lt 3 }).Count -gt 0) { throw 'Selected candidate window lacks the required start/middle/end checkpoints.' }

$resultPath = if ([string]::IsNullOrWhiteSpace($OutputPath)) { Join-Path $resolvedAlignment 'current_candidate_result.jsonl' } else { Resolve-AlignmentPath -ScriptDir $scriptDir -Path $OutputPath }
$records = New-Object System.Collections.Generic.List[string]
$seq = 1
foreach ($window in $selected) {
    foreach ($pair in @($window.pairs)) {
        $record = [ordered]@{
            job_id = [string]$job.job_id
            seq = $seq
            jp_start = [string]$pair.jp_id
            jp_end = [string]$pair.jp_id
            cn_start = [string]$pair.cn_id
            cn_end = [string]$pair.cn_id
            type = '1:1'
            disposition = 'review'
            confidence = 0.0
            note = 'Structural candidate only; read every pair in the complete semantic window before creating a formal result.'
        }
        $records.Add((Convert-RecordToJsonLine -Record $record)) | Out-Null
        $seq++
    }
}
if (-not $Apply) {
    Write-Host ("Validated {0} candidate 1:1 mapping(s) across {1} fast window(s)." -f $records.Count, $selected.Count)
    Write-Host 'No files were changed. Re-run with -Apply to write current_candidate_result.jsonl.'
    exit 0
}
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'current_result.jsonl') -PathType Leaf) { throw 'current_result.jsonl already exists; do not overwrite an active formal result.' }
Write-Utf8NoBom -Path $resultPath -Text ((@($records) -join "`r`n") + "`r`n")
Write-Host ("Candidate result draft: {0}" -f $resultPath)
Write-Host 'The records are disposition=review and cannot be submitted. Route labels and risk scores do not authorize skipping; create a formal result only after complete-window semantic reading, then run the normal review and submit gates.'
