param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [ValidateRange(3, 64)][int]$MaxOneToOneMappings = 32,
    [ValidateRange(1000, 50000)][int]$MaxOneToOneCharacters = 12000,
    [ValidateRange(2, 24)][int]$MaxMixedReviewMappings = 12,
    [ValidateRange(4, 16)][int]$CheckpointStride = 8,
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$state = Read-JsonFile -Path (Join-Path $resolvedAlignment 'state.json')
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
$job = Read-JsonFile -Path (Join-Path $resolvedAlignment 'current_job.json')
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
if ([string]$job.mode -ne 'normal') { throw 'Candidate draft currently supports normal-mode jobs only.' }

$jp = @($job.jp_required)
$cn = @($job.cn_candidates)
if ($jp.Count -eq 0 -or $cn.Count -eq 0) { throw 'Candidate draft requires both JP and CN candidates.' }

function Get-StructuralScore {
    param([Parameter(Mandatory = $true)]$Jp, [Parameter(Mandatory = $true)]$Cn)
    $jpText = [string]$Jp.content
    $cnText = [string]$Cn.content
    $score = 0.0
    $signals = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($jpText) -or [string]::IsNullOrWhiteSpace($cnText)) { return [pscustomobject]@{ score = 0.0; signals = @('empty_text') } }
    $jpTerminal = $jpText -match '[。！？!?」』）】》〉]$'
    $cnTerminal = $cnText -match '[。！？!?」』）】》〉]$'
    if ($jpTerminal -eq $cnTerminal) { $score += 0.35; $signals.Add('terminal_shape_match') | Out-Null }
    else { $signals.Add('terminal_shape_mismatch') | Out-Null }
    $jpQuote = ([regex]::Matches($jpText, '[「」『』（）()]')).Count % 2
    $cnQuote = ([regex]::Matches($cnText, '[“”‘’（）()]')).Count % 2
    if ($jpQuote -eq $cnQuote) { $score += 0.2; $signals.Add('quote_balance_match') | Out-Null }
    $jpDigits = (@([regex]::Matches($jpText, '\d+') | ForEach-Object { $_.Value }) -join ',')
    $cnDigits = (@([regex]::Matches($cnText, '\d+') | ForEach-Object { $_.Value }) -join ',')
    if ($jpDigits -eq $cnDigits -and $jpDigits) { $score += 0.2; $signals.Add('number_sequence_match') | Out-Null }
    elseif (-not $jpDigits -and -not $cnDigits) { $score += 0.1; $signals.Add('no_numbers') | Out-Null }
    $ratio = [Math]::Max($jpText.Length, $cnText.Length) / [double][Math]::Max(1, [Math]::Min($jpText.Length, $cnText.Length))
    if ($ratio -le 4.0) { $score += 0.25; $signals.Add('length_ratio_plausible') | Out-Null }
    else { $signals.Add('length_ratio_extreme') | Out-Null }
    return [pscustomobject]@{ score = [Math]::Round($score, 3); signals = @($signals); length_ratio = [Math]::Round($ratio, 3) }
}

function Get-LocalOffsetEvidence {
    param(
        [Parameter(Mandatory = $true)][object[]]$JpRows,
        [Parameter(Mandatory = $true)][object[]]$CnRows,
        [Parameter(Mandatory = $true)][int]$Position
    )
    $base = Get-StructuralScore -Jp $JpRows[$Position] -Cn $CnRows[$Position]
    $bestOffset = 0
    $bestScore = [double]$base.score
    foreach ($offset in @(-2, -1, 1, 2)) {
        $cnPosition = $Position + $offset
        if ($cnPosition -lt 0 -or $cnPosition -ge $CnRows.Count) { continue }
        $candidate = Get-StructuralScore -Jp $JpRows[$Position] -Cn $CnRows[$cnPosition]
        if ([double]$candidate.score -gt $bestScore) {
            $bestScore = [double]$candidate.score
            $bestOffset = $offset
        }
    }
    $improvement = [Math]::Round($bestScore - [double]$base.score, 3)
    return [pscustomobject]@{
        best_offset = $bestOffset
        best_offset_score = [Math]::Round($bestScore, 3)
        offset_improvement = $improvement
        local_offset_risk = ($bestOffset -ne 0 -and $improvement -ge 0.2)
    }
}

function New-Checkpoint {
    param([string]$Name, [int]$Offset, $Pair)
    return [ordered]@{
        name = $Name
        jp_id = [string]$Pair.jp_id
        cn_id = [string]$Pair.cn_id
        jp_index = [int]$Pair.jp_index
        cn_index = [int]$Pair.cn_index
        offset = $Offset
        semantic_verdict = 'pending'
        checked = $false
    }
}

$pairs = New-Object System.Collections.Generic.List[object]
$pairCount = [Math]::Min($jp.Count, $cn.Count)
for ($i = 0; $i -lt $pairCount; $i++) {
    $signal = Get-StructuralScore -Jp $jp[$i] -Cn $cn[$i]
    $offsetEvidence = Get-LocalOffsetEvidence -JpRows $jp -CnRows $cn -Position $i
    $pairs.Add([pscustomobject]@{
        jp_id = [string]$jp[$i].id
        cn_id = [string]$cn[$i].id
        jp_index = [int]$jp[$i].index
        cn_index = [int]$cn[$i].index
        structural_score = $signal.score
        structural_signals = @($signal.signals)
        length_ratio = $signal.length_ratio
        best_offset = $offsetEvidence.best_offset
        best_offset_score = $offsetEvidence.best_offset_score
        offset_improvement = $offsetEvidence.offset_improvement
        local_offset_risk = $offsetEvidence.local_offset_risk
        candidate_type = if ([double]$signal.score -ge 0.8) { '1:1_candidate' } else { 'manual_candidate' }
    }) | Out-Null
}

$windows = @()
$cursor = 0
$windowNumber = 0
while ($cursor -lt $pairs.Count) {
    $isStable = [string]$pairs[$cursor].candidate_type -eq '1:1_candidate'
    $start = $cursor
    $characters = 0
    while ($cursor -lt $pairs.Count) {
        $sameKind = ([string]$pairs[$cursor].candidate_type -eq '1:1_candidate') -eq $isStable
        $pairChars = ([string]$jp[$cursor].content).Length + ([string]$cn[$cursor].content).Length
        $reachedFastLimit = $isStable -and (($cursor - $start -ge $MaxOneToOneMappings) -or ($characters + $pairChars -gt $MaxOneToOneCharacters))
        $reachedMixedLimit = (-not $isStable) -and ($cursor - $start -ge $MaxMixedReviewMappings)
        if ($cursor -gt $start -and (-not $sameKind -or $reachedFastLimit -or $reachedMixedLimit)) { break }
        $characters += $pairChars
        $cursor++
    }
    $end = $cursor - 1
    $windowPairs = @($pairs[$start..$end])
    $windowNumber++
    $checkpoints = New-Object System.Collections.Generic.List[object]
    $checkpointOffsets = New-Object System.Collections.Generic.List[int]
    $checkpointOffsets.Add(0) | Out-Null
    $middleOffset = if ($windowPairs.Count -gt 2) { [int][Math]::Floor(($windowPairs.Count - 1) / 2) } else { -1 }
    if ($middleOffset -ge 0) { $checkpointOffsets.Add($middleOffset) | Out-Null }
    if ($windowPairs.Count -gt 1) { $checkpointOffsets.Add($windowPairs.Count - 1) | Out-Null }
    for ($guard = $CheckpointStride; $guard -lt ($windowPairs.Count - 1); $guard += $CheckpointStride) { $checkpointOffsets.Add($guard) | Out-Null }
    foreach ($offset in @($checkpointOffsets | Sort-Object -Unique)) {
        $name = if ($offset -eq 0) { 'start' } elseif ($offset -eq ($windowPairs.Count - 1)) { 'end' } elseif ($offset -eq $middleOffset) { 'middle' } else { 'guard-{0:00}' -f $offset }
        $checkpoints.Add((New-Checkpoint -Name $name -Offset ([int]$offset) -Pair $windowPairs[$offset])) | Out-Null
    }
    $jpIndexDelta = [int]$windowPairs[-1].jp_index - [int]$windowPairs[0].jp_index
    $cnIndexDelta = [int]$windowPairs[-1].cn_index - [int]$windowPairs[0].cn_index
    $idsContinuous = ($jpIndexDelta -eq ($windowPairs.Count - 1)) -and ($cnIndexDelta -eq ($windowPairs.Count - 1))
    $touchesCandidateEnd = ($end -eq ($pairCount - 1)) -or ($end -eq ($cn.Count - 1))
    $windowHasOffsetRisk = @($windowPairs | Where-Object { [bool]$_.local_offset_risk }).Count -gt 0
    $isFast = $isStable -and $windowPairs.Count -ge 3 -and $idsContinuous -and (-not $touchesCandidateEnd) -and (-not $windowHasOffsetRisk)
    $hasStableBefore = $start -gt 0 -and [string]$pairs[$start - 1].candidate_type -eq '1:1_candidate'
    $hasStableAfter = $cursor -lt $pairs.Count -and [string]$pairs[$cursor].candidate_type -eq '1:1_candidate'
    $isMixedReview = (-not $isStable) -and $windowPairs.Count -ge 2 -and $windowPairs.Count -le $MaxMixedReviewMappings -and
        $hasStableBefore -and $hasStableAfter -and (-not $touchesCandidateEnd)
    $route = if ($isFast) { 'one_to_one_fast' } elseif ($isMixedReview) { 'mixed_review' } else { 'manual' }
    $riskLevel = if ($windowHasOffsetRisk -or -not $isStable) { 'high' } elseif (-not $idsContinuous -or $touchesCandidateEnd) { 'medium' } else { 'low' }
    $reason = if ($isFast) {
        'structurally stable positional group; still read every pair in the complete semantic window'
    } elseif ($isMixedReview) {
        'short structural exception bounded by stable groups; assign 1:N, N:1, or N:M only after full semantic review'
    } else {
        'not enough contiguous structural evidence for a low-risk internal grouping'
    }
    $pairRecords = @($windowPairs | ForEach-Object { $_ })
    $checkpointRecords = @($checkpoints | ForEach-Object { $_ })
    $window = [ordered]@{
        window_id = 'candidate-window-{0:000}' -f $windowNumber
        route = $route
        jp_start = [string]$windowPairs[0].jp_id
        jp_end = [string]$windowPairs[-1].jp_id
        cn_start = [string]$windowPairs[0].cn_id
        cn_end = [string]$windowPairs[-1].cn_id
        mapping_count = $windowPairs.Count
        jp_index_delta = $jpIndexDelta
        cn_index_delta = $cnIndexDelta
        ids_continuous = $idsContinuous
        touches_candidate_end = $touchesCandidateEnd
        local_offset_risk = $windowHasOffsetRisk
        unpaired_cn_in_window = @()
        risk_level = $riskLevel
        structural_only = $true
        requires_human_confirmation = $true
        pairs = $pairRecords
        checkpoints = $checkpointRecords
        reason = $reason
    }
    $windows += ,$window
}

$unpairedCn = if ($cn.Count -gt $pairCount) { @($cn[$pairCount..($cn.Count - 1)] | ForEach-Object { [string]$_.id }) } else { @() }
$unpairedJp = if ($jp.Count -gt $pairCount) { @($jp[$pairCount..($jp.Count - 1)] | ForEach-Object { [string]$_.id }) } else { @() }
$riskIndex = New-Object System.Collections.Generic.List[object]
$riskNumber = 0
function Add-RiskIndexItem {
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$Code,
        [Parameter(Mandatory = $true)][string]$Scope,
        [AllowNull()][string]$WindowId,
        [string[]]$JpIds = @(),
        [string[]]$CnIds = @(),
        $Evidence = $null,
        [Parameter(Mandatory = $true)][string]$Action
    )
    $script:riskNumber++
    $riskIndex.Add([ordered]@{
        risk_id = 'risk-{0:0000}' -f $script:riskNumber
        level = $Level
        code = $Code
        scope = $Scope
        window_id = $WindowId
        jp_ids = @($JpIds)
        cn_ids = @($CnIds)
        evidence = $Evidence
        required_attention = $Action
    }) | Out-Null
}

foreach ($window in $windows) {
    if ([string]$window.risk_level -ne 'low') {
        Add-RiskIndexItem -Level ([string]$window.risk_level) -Code 'window_structural_risk' -Scope 'window' `
            -WindowId ([string]$window.window_id) -JpIds @([string]$window.jp_start, [string]$window.jp_end) `
            -CnIds @([string]$window.cn_start, [string]$window.cn_end) `
            -Evidence ([ordered]@{ route = [string]$window.route; touches_candidate_end = [bool]$window.touches_candidate_end; ids_continuous = [bool]$window.ids_continuous; local_offset_risk = [bool]$window.local_offset_risk }) `
            -Action 'Inspect the complete window and its handoff boundary; do not infer mappings from the route label.'
    }
    if ([bool]$window.touches_candidate_end) {
        Add-RiskIndexItem -Level 'medium' -Code 'candidate_window_end' -Scope 'window' -WindowId ([string]$window.window_id) `
            -JpIds @([string]$window.jp_end) -CnIds @([string]$window.cn_end) `
            -Evidence ([ordered]@{ mapping_count = [int]$window.mapping_count }) `
            -Action 'Check the next unconsumed JP/CN context before deciding the final mapping boundary.'
    }
    if (-not [bool]$window.ids_continuous) {
        Add-RiskIndexItem -Level 'high' -Code 'non_contiguous_candidate_ids' -Scope 'window' -WindowId ([string]$window.window_id) `
            -JpIds @([string]$window.jp_start, [string]$window.jp_end) -CnIds @([string]$window.cn_start, [string]$window.cn_end) `
            -Evidence ([ordered]@{ jp_index_delta = [int]$window.jp_index_delta; cn_index_delta = [int]$window.cn_index_delta; mapping_count = [int]$window.mapping_count }) `
            -Action 'Do not materialize positional mappings; inspect the missing or repeated candidate range.'
    }
    foreach ($pair in @($window.pairs)) {
        $pairSignals = @($pair.structural_signals | ForEach-Object { [string]$_ })
        if ([bool]$pair.local_offset_risk) {
            Add-RiskIndexItem -Level 'high' -Code 'local_offset_risk' -Scope 'pair' -WindowId ([string]$window.window_id) `
                -JpIds @([string]$pair.jp_id) -CnIds @([string]$pair.cn_id) `
                -Evidence ([ordered]@{ best_offset = [int]$pair.best_offset; offset_improvement = [double]$pair.offset_improvement; positional_score = [double]$pair.structural_score; offset_score = [double]$pair.best_offset_score }) `
                -Action 'Re-evaluate nearby split/merge boundaries before accepting any positional pairing.'
        }
        if ($pairSignals -contains 'length_ratio_extreme') {
            Add-RiskIndexItem -Level 'high' -Code 'length_ratio_extreme' -Scope 'pair' -WindowId ([string]$window.window_id) `
                -JpIds @([string]$pair.jp_id) -CnIds @([string]$pair.cn_id) -Evidence ([ordered]@{ length_ratio = [double]$pair.length_ratio }) `
                -Action 'Check for omitted, inserted, split, or merged body content.'
        }
        if ($pairSignals -contains 'terminal_shape_mismatch') {
            Add-RiskIndexItem -Level 'medium' -Code 'terminal_shape_mismatch' -Scope 'pair' -WindowId ([string]$window.window_id) `
                -JpIds @([string]$pair.jp_id) -CnIds @([string]$pair.cn_id) -Evidence ([ordered]@{ structural_score = [double]$pair.structural_score }) `
                -Action 'Check whether the sentence boundary crosses adjacent physical paragraphs.'
        }
        if ([double]$pair.structural_score -lt 0.8) {
            $lowScoreLevel = if ([double]$pair.structural_score -lt 0.5) { 'high' } else { 'medium' }
            Add-RiskIndexItem -Level $lowScoreLevel -Code 'low_structural_score' -Scope 'pair' -WindowId ([string]$window.window_id) `
                -JpIds @([string]$pair.jp_id) -CnIds @([string]$pair.cn_id) `
                -Evidence ([ordered]@{ structural_score = [double]$pair.structural_score; signals = $pairSignals }) `
                -Action 'Use semantic reading to determine the actual mapping range.'
        }
    }
}
foreach ($id in $unpairedJp) {
    Add-RiskIndexItem -Level 'high' -Code 'unpaired_jp_candidate' -Scope 'candidate' -WindowId $null -JpIds @($id) `
        -Action 'Determine whether CN candidates are insufficient or the JP paragraph is genuinely one-sided.'
}
foreach ($id in $unpairedCn) {
    Add-RiskIndexItem -Level 'high' -Code 'unpaired_cn_candidate' -Scope 'candidate' -WindowId $null -CnIds @($id) `
        -Action 'Do not consume or discard it automatically; resolve its relation to the current or next JP range.'
}
$riskLevels = [ordered]@{ high = 0; medium = 0; low = 0 }
$riskCodes = [ordered]@{}
foreach ($item in $riskIndex) {
    $level = [string]$item.level
    if ($riskLevels.Contains($level)) { $riskLevels[$level] = [int]$riskLevels[$level] + 1 }
    $code = [string]$item.code
    if (-not $riskCodes.Contains($code)) { $riskCodes[$code] = 0 }
    $riskCodes[$code] = [int]$riskCodes[$code] + 1
}
$draft = [ordered]@{
    schema_version = 1
    draft_type = 'alignment_candidate_draft'
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    state_sha256 = Get-FileSha256 -Path (Join-Path $resolvedAlignment 'state.json')
    job_sha256 = Get-FileSha256 -Path (Join-Path $resolvedAlignment 'current_job.json')
    blocks_sha256 = [string]$state.blocks_sha256
    generated_at = (Get-Date).ToString('o')
    policy = [ordered]@{
        automatic_candidates_are_not_formal_results = $true
        requires_human_confirmation = $true
        one_to_one_requires_start_middle_end_confirmation = $true
        full_window_semantic_read_required = $true
        risk_index_does_not_authorize_skipping = $true
        positional_pairing_is_not_semantic_evidence = $true
        route_labels_are_internal_structure_groups = $true
        max_one_to_one_mappings = $MaxOneToOneMappings
        max_one_to_one_characters = $MaxOneToOneCharacters
        max_mixed_review_mappings = $MaxMixedReviewMappings
        checkpoint_stride = $CheckpointStride
    }
    jp_candidates = $jp.Count
    cn_candidates = $cn.Count
    unpaired_jp_candidate_ids = $unpairedJp
    unpaired_cn_candidate_ids = $unpairedCn
    risk_summary = [ordered]@{
        total = $riskIndex.Count
        levels = $riskLevels
        codes = $riskCodes
    }
    risk_index = @($riskIndex | ForEach-Object { $_ })
    windows = @($windows)
}
$target = if ([string]::IsNullOrWhiteSpace($OutputPath)) { Join-Path $resolvedAlignment 'current_candidate_draft.json' } else { Resolve-AlignmentPath -ScriptDir $scriptDir -Path $OutputPath }
Write-JsonAtomic -Path $target -Value $draft
Write-Host ("Candidate draft: {0}" -f $target)
Write-Host ("Windows: {0}; one_to_one_fast: {1}; mixed_review: {2}; manual: {3}" -f $windows.Count,
    @($windows | Where-Object { $_.route -eq 'one_to_one_fast' }).Count,
    @($windows | Where-Object { $_.route -eq 'mixed_review' }).Count,
    @($windows | Where-Object { $_.route -eq 'manual' }).Count)
Write-Host ("Risk index: {0} high; {1} medium." -f $riskLevels.high, $riskLevels.medium)
Write-Host 'Routes are compatibility labels for internal structural grouping only. The risk index prioritizes attention but never authorizes skipping any pair.'
Write-Host 'This is a structural candidate only. It does not advance cursors or create formal mappings.'
