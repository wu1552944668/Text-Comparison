param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [ValidateRange(0, 1)][double]$MinimumStructureScore = 0.7,
    [ValidateRange(2, 150)][int]$MinimumRunLength = 2,
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$draftPath = if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    Join-Path $resolvedAlignment 'current_plan_suggestion.jsonl'
} else {
    [System.IO.Path]::GetFullPath($OutputPath)
}

$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Alignment is already complete.' }
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }

$job = Read-JsonFile -Path $jobPath
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
if ([string]$job.mode -ne 'normal') { throw 'Plan suggestions currently support normal-mode jobs only.' }
$jpRows = @($job.jp_required)
$cnRows = @($job.cn_candidates)
if ($jpRows.Count -eq 0 -or $cnRows.Count -eq 0) { throw 'Plan suggestions require JP and CN candidates.' }

function Get-SuggestionStructureScore {
    param([Parameter(Mandatory = $true)]$Jp, [Parameter(Mandatory = $true)]$Cn)
    $jpText = [string]$Jp.content
    $cnText = [string]$Cn.content
    if ([string]::IsNullOrWhiteSpace($jpText) -or [string]::IsNullOrWhiteSpace($cnText)) { return 0.0 }
    $score = 0.0
    $jpTerminal = $jpText -match '[。！？!?」』）】》〉]$'
    $cnTerminal = $cnText -match '[。！？!?」』）】》〉]$'
    if ($jpTerminal -eq $cnTerminal) { $score += 0.35 }
    $jpQuoteBalance = ([regex]::Matches($jpText, '[「」『』（）()]')).Count % 2
    $cnQuoteBalance = ([regex]::Matches($cnText, "[\u201C\u201D\u2018\u2019\uFF08\uFF09()]")).Count % 2
    if ($jpQuoteBalance -eq $cnQuoteBalance) { $score += 0.2 }
    $jpNumbers = @([regex]::Matches($jpText, '\d+') | ForEach-Object { $_.Value }) -join ','
    $cnNumbers = @([regex]::Matches($cnText, '\d+') | ForEach-Object { $_.Value }) -join ','
    if ($jpNumbers -eq $cnNumbers -and $jpNumbers) { $score += 0.2 }
    elseif (-not $jpNumbers -and -not $cnNumbers) { $score += 0.1 }
    $ratio = [Math]::Max($jpText.Length, $cnText.Length) / [double][Math]::Max(1, [Math]::Min($jpText.Length, $cnText.Length))
    if ($ratio -le 4.0) { $score += 0.25 }
    return [Math]::Round($score, 3)
}

$pairCount = [Math]::Min($jpRows.Count, $cnRows.Count)
$stable = New-Object System.Collections.Generic.List[int]
$scores = New-Object System.Collections.Generic.List[double]
for ($index = 0; $index -lt $pairCount; $index++) {
    $score = Get-SuggestionStructureScore -Jp $jpRows[$index] -Cn $cnRows[$index]
    $scores.Add($score) | Out-Null
    if ($score -ge $MinimumStructureScore) { $stable.Add($index) | Out-Null }
}

$suggestions = New-Object System.Collections.Generic.List[object]
$runs = New-Object System.Collections.Generic.List[object]
$index = 0
while ($index -lt $stable.Count) {
    $runStart = $index
    while (($index + 1) -lt $stable.Count -and ($stable[$index + 1] - $stable[$index]) -eq 1) { $index++ }
    $runLength = $index - $runStart + 1
    if ($runLength -ge $MinimumRunLength) {
        $first = $stable[$runStart]
        $last = $stable[$index]
        $runs.Add([ordered]@{
            start = $first
            end = $last
            jp_start = [string]$jpRows[$first].id
            jp_end = [string]$jpRows[$last].id
            cn_start = [string]$cnRows[$first].id
            cn_end = [string]$cnRows[$last].id
            count = $runLength
            minimum_score = [Math]::Round((@($scores[$first..$last] | ForEach-Object { [double]$_ }) | Measure-Object -Minimum).Minimum, 3)
        }) | Out-Null
    }
    $index++
}

foreach ($run in $runs) {
    $suggestions.Add([ordered]@{
        kind = 'suggested_zip_1to1'
        schema_version = 1
        job_id = [string]$job.job_id
        jp_start = [string]$run.jp_start
        jp_end = [string]$run.jp_end
        cn_start = [string]$run.cn_start
        cn_end = [string]$run.cn_end
        count = [int]$run.count
        structure_score = [double]$run.minimum_score
        confirmation = 'unconfirmed'
        review_note = 'Positional structural evidence only; confirm every paragraph semantically before using as a zip_1to1 plan record.'
    }) | Out-Null
}

$uncoveredStart = if ($runs.Count -gt 0) { [int]$runs[-1].end + 1 } else { 0 }
$remainingJp = [Math]::Max(0, $jpRows.Count - $uncoveredStart)
$remainingCn = [Math]::Max(0, $cnRows.Count - $uncoveredStart)
if ($remainingJp -gt 0 -or $remainingCn -gt 0) {
    $suggestions.Add([ordered]@{
        kind = 'unreviewed_range'
        schema_version = 1
        job_id = [string]$job.job_id
        jp_start = if ($remainingJp -gt 0) { [string]$jpRows[$uncoveredStart].id } else { $null }
        jp_end = if ($remainingJp -gt 0) { [string]$jpRows[$jpRows.Count - 1].id } else { $null }
        cn_start = if ($remainingCn -gt 0) { [string]$cnRows[$uncoveredStart].id } else { $null }
        cn_end = if ($remainingCn -gt 0) { [string]$cnRows[$cnRows.Count - 1].id } else { $null }
        jp_count = $remainingJp
        cn_count = $remainingCn
        review_note = 'No stable positional run was suggested for this range; map it only after semantic reading.'
    }) | Out-Null
}

$stateHash = Get-FileSha256 -Path $statePath
$jobHash = Get-FileSha256 -Path $jobPath
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
    kind = 'meta'
    schema_version = 1
    suggestion_type = 'alignment_plan_suggestion'
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    state_sha256 = $stateHash
    job_sha256 = $jobHash
    blocks_sha256 = [string]$state.blocks_sha256
    minimum_structure_score = $MinimumStructureScore
    minimum_run_length = $MinimumRunLength
    policy = [ordered]@{
        suggestions_are_not_formal_results = $true
        positional_structure_is_not_semantic_alignment = $true
        full_window_semantic_read_required = $true
        suggestions_must_be_manually_confirmed = $true
        suggested_zip_1to1_must_be_verified_pair_by_pair = $true
    }
    generated_at = (Get-Date).ToString('o')
}))) | Out-Null
foreach ($suggestion in $suggestions) { $lines.Add((Convert-RecordToJsonLine -Record $suggestion)) | Out-Null }

Write-Utf8NoBom -Path $draftPath -Text (($lines -join "`r`n") + "`r`n")
Write-Host ("Plan suggestion path: {0}" -f $draftPath)
Write-Host ("Stable runs: {0}; unreviewed JP: {1}; CN: {2}." -f $runs.Count, $remainingJp, $remainingCn)
Write-Host 'This file is not accepted by the expander or commit; manually confirm and copy verified ranges into current_result_plan.jsonl.'
