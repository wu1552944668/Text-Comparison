param(
    [string]$AlignmentDir = ".\alignment",
    [int]$ExtraCnCandidates = 0,
    [ValidateRange(0, 1000)][int]$ExtraJpParagraphs = 0,
    [ValidateRange(0, 150)][int]$MaxJpParagraphs = 150,
    [ValidateRange(0, 1000)][int]$MaxCnTailParagraphs = 0,
    [ValidateSet('holistic', 'per_mapping')][string]$ReviewMode = 'holistic',
    [switch]$ReplaceCurrent
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir "alignment_common.ps1")

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment "state.json"
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw "Alignment is already complete." }
if ($state.current_job_id -and -not $ReplaceCurrent) { throw "A current job already exists: $($state.current_job_id)" }
$extraCnCandidatesWasBound = $PSBoundParameters.ContainsKey('ExtraCnCandidates')
$extraJpParagraphsWasBound = $PSBoundParameters.ContainsKey('ExtraJpParagraphs')
$maxJpParagraphsWasBound = $PSBoundParameters.ContainsKey('MaxJpParagraphs')
$maxCnTailParagraphsWasBound = $PSBoundParameters.ContainsKey('MaxCnTailParagraphs')
$reviewModeWasBound = $PSBoundParameters.ContainsKey('ReviewMode')
$replacedJobId = $null
$blockedArchived = $false
$requestedExtraCnCandidates = [Math]::Max(0, $ExtraCnCandidates)
$effectiveRequestedExtraCnCandidates = $requestedExtraCnCandidates
$effectiveExtraCnCandidates = $requestedExtraCnCandidates
$effectiveExtraCnCandidatesWasExplicit = $extraCnCandidatesWasBound
$effectiveExtraJpParagraphs = [Math]::Max(0, $ExtraJpParagraphs)
$effectiveMaxJpParagraphs = $MaxJpParagraphs
$effectiveMaxCnTailParagraphs = $MaxCnTailParagraphs
$effectiveReviewMode = $ReviewMode
$autoCnExpansion = $false
$autoCnExpansionReason = $null
$previousExtraCnCandidates = $null
if ($state.current_job_id -and $ReplaceCurrent) {
    $replacedJobId = [string]$state.current_job_id
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $oldJobPath = Join-Path $resolvedAlignment 'current_job.json'
    $oldResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
    $blockedPath = Join-Path $resolvedAlignment 'BLOCKED.md'
    $oldJob = if (Test-Path -LiteralPath $oldJobPath -PathType Leaf) { Read-JsonFile -Path $oldJobPath } else { $null }
    if (-not $maxJpParagraphsWasBound -and $null -ne $oldJob) {
        $effectiveMaxJpParagraphs = if ($oldJob.PSObject.Properties.Name -contains 'max_jp_paragraphs') {
            [int]$oldJob.max_jp_paragraphs
        } else { 0 }
    }
    if (-not $maxCnTailParagraphsWasBound -and $null -ne $oldJob -and
        $oldJob.PSObject.Properties.Name -contains 'max_cn_tail_paragraphs') {
        $effectiveMaxCnTailParagraphs = [int]$oldJob.max_cn_tail_paragraphs
    }
    if (-not $reviewModeWasBound -and $null -ne $oldJob) {
        $effectiveReviewMode = if ($oldJob.PSObject.Properties.Name -contains 'review_mode') {
            [string]$oldJob.review_mode
        } else { 'per_mapping' }
    }
    if (-not $extraJpParagraphsWasBound -and $null -ne $oldJob -and
        $oldJob.PSObject.Properties.Name -contains 'extra_jp_paragraphs') {
        $effectiveExtraJpParagraphs = [Math]::Max(0, [int]$oldJob.extra_jp_paragraphs)
    }
    if ($maxJpParagraphsWasBound -and $effectiveMaxJpParagraphs -gt 0 -and -not $extraJpParagraphsWasBound) {
        $effectiveExtraJpParagraphs = 0
    }
    if ($null -ne $oldJob -and $oldJob.PSObject.Properties.Name -contains 'extra_cn_candidates') {
        $previousExtraCnCandidates = [Math]::Max(0, [int]$oldJob.extra_cn_candidates)
    } else { $previousExtraCnCandidates = 0 }
    if (-not $extraCnCandidatesWasBound) {
        $effectiveExtraCnCandidates = $previousExtraCnCandidates
        $effectiveRequestedExtraCnCandidates = if ($null -ne $oldJob -and
            $oldJob.PSObject.Properties.Name -contains 'requested_extra_cn_candidates') {
            [Math]::Max(0, [int]$oldJob.requested_extra_cn_candidates)
        } else { 0 }
        $effectiveExtraCnCandidatesWasExplicit = if ($null -ne $oldJob -and
            $oldJob.PSObject.Properties.Name -contains 'extra_cn_candidates_explicit') {
            [bool]$oldJob.extra_cn_candidates_explicit
        } elseif ($effectiveRequestedExtraCnCandidates -gt 0) {
            $true
        } elseif ($previousExtraCnCandidates -gt 0 -and $null -ne $oldJob -and
            -not [bool]$oldJob.auto_cn_expansion -and -not [bool]$oldJob.history_based_cn_window) {
            $true
        } else { $false }
        if (-not $effectiveExtraCnCandidatesWasExplicit -and $effectiveRequestedExtraCnCandidates -eq 0) {
            $validationPath = Join-Path (Join-Path $resolvedAlignment 'results') ($replacedJobId + '.validation.json')
            if (Test-Path -LiteralPath $validationPath -PathType Leaf) {
                $validation = Read-JsonFile -Path $validationPath
                $exhausted = @($validation.errors | Where-Object { [string]$_ -match 'CN candidate buffer was exhausted' }).Count -gt 0
                if ($exhausted) {
                    $cnExpansionStep = 25
                    $cnExpansionMax = 300
                    if ($previousExtraCnCandidates -ge $cnExpansionMax) {
                        throw "CN candidate buffer was exhausted after the maximum automatic expansion of $cnExpansionMax. Specify a reviewed -ExtraCnCandidates value or inspect the source boundary."
                    }
                    $effectiveExtraCnCandidates = [Math]::Min($cnExpansionMax, $previousExtraCnCandidates + $cnExpansionStep)
                    $autoCnExpansion = $true
                    $autoCnExpansionReason = 'previous_validation_report: CN candidate buffer was exhausted'
                }
            }
        }
    }
}
if ($effectiveReviewMode -notin @('holistic', 'per_mapping')) {
    throw "Unsupported inherited review mode: $effectiveReviewMode"
}
if ((Get-FileSha256 -Path $state.blocks_path) -ne $state.blocks_sha256) { throw "blocks.tsv changed after initialization." }
if ((Get-FileSha256 -Path $state.config_path) -ne $state.config_sha256) { throw "alignment_config.json changed after initialization." }

$config = Read-JsonFile -Path $state.config_path
$formalJpParagraphLimit = 150
if ($effectiveMaxJpParagraphs -lt 0 -or $effectiveMaxJpParagraphs -gt $formalJpParagraphLimit) {
    throw "Effective MaxJpParagraphs must be between 0 and $formalJpParagraphLimit."
}
if ($effectiveExtraJpParagraphs -gt 0 -and $effectiveMaxJpParagraphs -gt 0) {
    throw "ExtraJpParagraphs is only supported for a legacy job with max_jp_paragraphs=0. Formal windows are capped at $formalJpParagraphLimit; use MaxJpParagraphs to end the replacement window before a cross-boundary mapping."
}
$legacyExpandedJpMax = [int]$config.jp_core_paragraphs + $effectiveExtraJpParagraphs
if ($effectiveMaxJpParagraphs -eq 0 -and $legacyExpandedJpMax -gt $formalJpParagraphLimit) {
    throw "ExtraJpParagraphs would create a $legacyExpandedJpMax-paragraph JP window, above the formal limit of $formalJpParagraphLimit. Re-segment the replacement jobs instead."
}
if ($replacedJobId) {
    if (Test-Path -LiteralPath $oldJobPath) {
        Copy-Item -LiteralPath $oldJobPath -Destination (Join-Path (Join-Path $resolvedAlignment 'jobs') ($state.current_job_id + ".replaced-$stamp.json"))
    }
    if (Test-Path -LiteralPath $oldResultPath) {
        Copy-Item -LiteralPath $oldResultPath -Destination (Join-Path (Join-Path $resolvedAlignment 'results') ($state.current_job_id + ".rejected-$stamp.jsonl"))
    }
    foreach ($reviewName in @('current_semantic_review.jsonl', 'current_semantic_boundary.json', 'current_semantic_approval.json')) {
        $reviewPath = Join-Path $resolvedAlignment $reviewName
        if (Test-Path -LiteralPath $reviewPath -PathType Leaf) {
            Copy-Item -LiteralPath $reviewPath -Destination (Join-Path (Join-Path $resolvedAlignment 'results') ($state.current_job_id + ".rejected-$stamp-$reviewName"))
        }
    }
    foreach ($artifactName in @('current_result_plan.jsonl', 'current_result_plan.expansion.json', 'current_candidate_draft.json', 'current_candidate_result.jsonl')) {
        $artifactPath = Join-Path $resolvedAlignment $artifactName
        if (Test-Path -LiteralPath $artifactPath -PathType Leaf) {
            Copy-Item -LiteralPath $artifactPath -Destination (Join-Path (Join-Path $resolvedAlignment 'results') ($state.current_job_id + ".rejected-$stamp-$artifactName"))
        }
    }
    if (Test-Path -LiteralPath $blockedPath -PathType Leaf) {
        Copy-Item -LiteralPath $blockedPath -Destination (Join-Path (Join-Path $resolvedAlignment 'results') ($state.current_job_id + ".blocked-$stamp.md"))
        Remove-Item -LiteralPath $blockedPath -Force
        $blockedArchived = $true
    }
    $state.current_job_id = $null
    $state.current_job_path = $null
}
$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$allMappingFiles = @(Get-ChildItem -LiteralPath (Join-Path $resolvedAlignment 'batches') -File -Filter 'batch-*.mapping.jsonl' -ErrorAction SilentlyContinue | Sort-Object Name)
$priorRecords = New-Object System.Collections.Generic.List[object]
foreach ($file in $allMappingFiles) {
    foreach ($record in (Get-JsonlRecords -Path $file.FullName)) { $priorRecords.Add($record) | Out-Null }
}
$historyJpCount = 0
$historyCnCount = 0
$historyRecordCount = 0
foreach ($record in @($priorRecords | Select-Object -Last 120)) {
    if ([string]::IsNullOrWhiteSpace([string]$record.jp_start) -or [string]::IsNullOrWhiteSpace([string]$record.jp_end) -or
        [string]::IsNullOrWhiteSpace([string]$record.cn_start) -or [string]::IsNullOrWhiteSpace([string]$record.cn_end)) { continue }
    if (-not $blocks.ById.ContainsKey([string]$record.jp_start) -or -not $blocks.ById.ContainsKey([string]$record.jp_end) -or
        -not $blocks.ById.ContainsKey([string]$record.cn_start) -or -not $blocks.ById.ContainsKey([string]$record.cn_end)) { continue }
    $jpSpan = [Math]::Abs([int]$blocks.ById[[string]$record.jp_end].Index - [int]$blocks.ById[[string]$record.jp_start].Index) + 1
    $cnSpan = [Math]::Abs([int]$blocks.ById[[string]$record.cn_end].Index - [int]$blocks.ById[[string]$record.cn_start].Index) + 1
    if ($jpSpan -gt 0 -and $cnSpan -gt 0) {
        $historyJpCount += $jpSpan
        $historyCnCount += $cnSpan
        $historyRecordCount++
    }
}
$observedCnPerJp = if ($historyJpCount -gt 0) { [Math]::Round($historyCnCount / [double]$historyJpCount, 3) } else { $null }
$historyBasedExtraCnCandidates = 0
$historyWindowTargetCnCandidates = $null
$cnCandidateParagraphLimit = [int]$config.cn_candidate_paragraphs
$jpRemaining = [int]$state.jp_next_index -le [int]$state.jp_end_index
$cnRemaining = [int]$state.cn_next_index -le [int]$state.cn_end_index

if ($jpRemaining -and $cnRemaining) {
    $mode = 'normal'
    $jpMaxCount = if ($effectiveMaxJpParagraphs -gt 0) { $effectiveMaxJpParagraphs } else { $legacyExpandedJpMax }
    $jpCharacterExpansion = [Math]::Max(0, $jpMaxCount - [int]$config.jp_core_paragraphs)
    $jpMaxCharacters = [int]$config.jp_core_characters + ($jpCharacterExpansion * 300)
    $jpRows = Select-LimitedRows -Rows $blocks.JP -StartIndex ([int]$state.jp_next_index) `
        -EndIndex ([int]$state.jp_end_index) -MaxCount $jpMaxCount `
        -MaxCharacters $jpMaxCharacters
    if (-not $effectiveExtraCnCandidatesWasExplicit -and $effectiveRequestedExtraCnCandidates -eq 0 -and
        ($historyJpCount -ge 20 -or $effectiveMaxJpParagraphs -gt [int]$config.jp_core_paragraphs)) {
        $observedRatioForWindow = if ($historyJpCount -ge 20) { [Math]::Max(1.0, [double]$observedCnPerJp) } else { 1.0 }
        $safetyMargin = [Math]::Max(5, [Math]::Ceiling($jpRows.Count * 0.1))
        $historyWindowTargetCnCandidates = [Math]::Min(300, [Math]::Ceiling($jpRows.Count * $observedRatioForWindow * 1.2 + $safetyMargin))
        $historyBasedExtraCnCandidates = [Math]::Max(0, [int]$historyWindowTargetCnCandidates - [int]$config.cn_candidate_paragraphs)
        $cnCandidateParagraphLimit = [Math]::Min([int]$config.cn_candidate_paragraphs, [int]$historyWindowTargetCnCandidates)
        $effectiveExtraCnCandidates = [Math]::Max($effectiveExtraCnCandidates, $historyBasedExtraCnCandidates)
    }
    $cnMaxCount = $cnCandidateParagraphLimit + $effectiveExtraCnCandidates
    $cnMaxCharacters = [int]$config.cn_candidate_characters + ($effectiveExtraCnCandidates * 300)
    $cnRows = Select-LimitedRows -Rows $blocks.CN -StartIndex ([int]$state.cn_next_index) `
        -EndIndex ([int]$state.cn_end_index) -MaxCount $cnMaxCount -MaxCharacters $cnMaxCharacters
} elseif ($jpRemaining) {
    $mode = 'jp_tail'
    $jpMaxCount = if ($effectiveMaxJpParagraphs -gt 0) { $effectiveMaxJpParagraphs } else { $legacyExpandedJpMax }
    $jpCharacterExpansion = [Math]::Max(0, $jpMaxCount - [int]$config.jp_core_paragraphs)
    $jpMaxCharacters = [int]$config.jp_core_characters + ($jpCharacterExpansion * 300)
    $jpRows = Select-LimitedRows -Rows $blocks.JP -StartIndex ([int]$state.jp_next_index) `
        -EndIndex ([int]$state.jp_end_index) -MaxCount $jpMaxCount `
        -MaxCharacters $jpMaxCharacters
    $cnRows = @()
} elseif ($cnRemaining) {
    $mode = 'cn_tail'
    $jpRows = @()
    $cnTailMaxCount = [int]$config.cn_candidate_paragraphs + [int]$effectiveExtraCnCandidates
    if ($effectiveMaxCnTailParagraphs -gt 0) {
        $cnTailMaxCount = [Math]::Min($cnTailMaxCount, $effectiveMaxCnTailParagraphs)
        $cnCandidateParagraphLimit = [Math]::Min($cnCandidateParagraphLimit, $effectiveMaxCnTailParagraphs)
    }
    $cnTailMaxCharacters = [int]$config.cn_candidate_characters + ([int]$effectiveExtraCnCandidates * 300)
    $cnRows = Select-LimitedRows -Rows $blocks.CN -StartIndex ([int]$state.cn_next_index) `
        -EndIndex ([int]$state.cn_end_index) -MaxCount $cnTailMaxCount `
        -MaxCharacters $cnTailMaxCharacters
} else {
    throw "No remaining rows, but state is not marked complete."
}
if ($maxCnTailParagraphsWasBound -and $effectiveMaxCnTailParagraphs -gt 0 -and $mode -ne 'cn_tail') {
    throw '-MaxCnTailParagraphs is supported only when generating a cn_tail job.'
}

$jobId = 'batch-{0:0000}-job-{1:000000}' -f [int]$state.batch_number, [int]$state.job_number
$anchors = @()
if ($priorRecords.Count -gt 0) {
    $anchorCount = [Math]::Min([int]$config.anchor_mappings, $priorRecords.Count)
    $anchors = @($priorRecords | Select-Object -Last $anchorCount | ForEach-Object {
        $jpAnchorRows = Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $_.jp_start -EndId $_.jp_end -ExpectedLang 'JP'
        $cnAnchorRows = Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $_.cn_start -EndId $_.cn_end -ExpectedLang 'CN'
        [ordered]@{
            mapping = $_
            jp = @(Convert-BlockRowsForJob -Rows $jpAnchorRows)
            cn = @(Convert-BlockRowsForJob -Rows $cnAnchorRows)
        }
    })
}

$job = [ordered]@{
    schema_version = 1
    job_id = $jobId
    mode = $mode
    review_mode = $effectiveReviewMode
    batch_number = [int]$state.batch_number
    job_number = [int]$state.job_number
    blocks_sha256 = $state.blocks_sha256
    extra_jp_paragraphs = $effectiveExtraJpParagraphs
    max_jp_paragraphs = $effectiveMaxJpParagraphs
    max_cn_tail_paragraphs = $effectiveMaxCnTailParagraphs
    extra_cn_candidates = $effectiveExtraCnCandidates
    requested_extra_cn_candidates = $effectiveRequestedExtraCnCandidates
    extra_cn_candidates_explicit = $effectiveExtraCnCandidatesWasExplicit
    auto_cn_expansion = $autoCnExpansion
    auto_cn_expansion_reason = $autoCnExpansionReason
    history_based_cn_window = ($null -ne $historyWindowTargetCnCandidates)
    history_window_target_cn_candidates = $historyWindowTargetCnCandidates
    cn_candidate_paragraph_limit = $cnCandidateParagraphLimit
    observed_cn_per_jp = $observedCnPerJp
    history_mapping_records_sampled = $historyRecordCount
    jp_required = @(Convert-BlockRowsForJob -Rows $jpRows)
    cn_candidates = @(Convert-BlockRowsForJob -Rows $cnRows)
    cn_candidates_reach_end = ($cnRows.Count -gt 0 -and [int]$cnRows[-1].Index -eq [int]$state.cn_end_index)
    anchors_read_only = $anchors
    output_fields = @('job_id', 'seq', 'jp_start', 'jp_end', 'cn_start', 'cn_end', 'type', 'disposition', 'confidence', 'note')
    allowed_types = @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')
    allowed_dispositions = @('keep', 'drop_non_body', 'omit_user_approved', 'review')
    instructions = @(
        'Write only ID mappings. You may write current_result.jsonl directly, or use current_result_plan.jsonl plus expand_alignment_result_plan.ps1 to reduce repetitive 1:1 ID entry.',
        'A zip_1to1 plan range is only deterministic ID expansion, never semantic evidence; read every expanded pair during the complete-window review.',
        'Do not copy or rewrite body text. Use only the supplied IDs.',
        'Never output anchors_read_only.',
        'In normal mode, cover every jp_required ID exactly once.',
        'Formal jobs contain at most 150 JP paragraphs. If a real mapping crosses a prior boundary, re-segment the replacement jobs so the complete mapping fits inside one window.',
        'CN IDs may be used only as a contiguous prefix of cn_candidates; an unused suffix is expected.',
        'Use ranges for real paragraph splitting or merging. Do not force 1:1 by position.',
        'Use drop_non_body only for directories, copyright notices, notes, profiles, or conversion artifacts.',
        'Use omit_user_approved only for one exact JP-only or CN-only range recorded by approve_body_omission.ps1; never split or invent an approval.',
        'Use review for uncertain body text or a one-sided body paragraph. Do not silently drop body text.',
        'If this replacement was automatically expanded after CN candidate exhaustion, review the larger CN window and the recorded expansion reason before writing the result.',
        'If CN context is insufficient, do not guess at the candidate edge; report the validator failure and regenerate a larger job.',
        'In holistic review mode, inspect the entire window, collect every discovered ID/range issue before editing, then regenerate the review and recheck the complete corrected window.'
    )
    created_at = (Get-Date).ToString('o')
}

$jobsDir = Join-Path $resolvedAlignment 'jobs'
$jobArchivePath = Join-Path $jobsDir ($jobId + '.json')
$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'
Write-JsonAtomic -Path $jobArchivePath -Value $job
Write-JsonAtomic -Path $currentJobPath -Value $job
$currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
if (Test-Path -LiteralPath $currentResultPath) { Remove-Item -LiteralPath $currentResultPath -Force }
foreach ($artifactName in @(Get-CurrentAlignmentArtifactNames | Where-Object { $_ -ne 'current_job.json' })) {
    $artifactPath = Join-Path $resolvedAlignment $artifactName
    if (Test-Path -LiteralPath $artifactPath -PathType Leaf) { Remove-Item -LiteralPath $artifactPath -Force }
}

$state.current_job_id = $jobId
$state.current_job_path = $currentJobPath
$state.updated_at = (Get-Date).ToString('o')
Write-JsonAtomic -Path $statePath -Value $state
if ($replacedJobId) {
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'job_replaced' -Data ([ordered]@{
        run_id = $state.run_id
        job_id = $replacedJobId
        extra_cn_candidates = $effectiveExtraCnCandidates
        requested_extra_cn_candidates = $effectiveRequestedExtraCnCandidates
        extra_cn_candidates_explicit = $effectiveExtraCnCandidatesWasExplicit
        auto_cn_expansion = $autoCnExpansion
        auto_cn_expansion_reason = $autoCnExpansionReason
        previous_extra_cn_candidates = $previousExtraCnCandidates
        extra_jp_paragraphs = $effectiveExtraJpParagraphs
        max_jp_paragraphs = $effectiveMaxJpParagraphs
        max_cn_tail_paragraphs = $effectiveMaxCnTailParagraphs
        review_mode = $effectiveReviewMode
        inherited_generation_settings = (-not $maxJpParagraphsWasBound -or -not $maxCnTailParagraphsWasBound -or -not $reviewModeWasBound -or -not $extraJpParagraphsWasBound -or -not $extraCnCandidatesWasBound)
        jp_cursor_unchanged = [int]$state.jp_next_index
        cn_cursor_unchanged = [int]$state.cn_next_index
        blocked_archived = $blockedArchived
    })
}
$jobCharacters = 0
foreach ($item in @($job.jp_required)) { $jobCharacters += ([string]$item.content).Length }
foreach ($item in @($job.cn_candidates)) { $jobCharacters += ([string]$item.content).Length }
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'job_created' -Data ([ordered]@{
    run_id = $state.run_id
    job_id = $jobId
    batch_number = [int]$state.batch_number
    mode = $mode
    jp_cursor = [int]$state.jp_next_index
    cn_cursor = [int]$state.cn_next_index
    jp_required = $jpRows.Count
    cn_candidates = $cnRows.Count
    cn_candidate_paragraph_limit = $cnCandidateParagraphLimit
    input_characters = $jobCharacters
    extra_cn_candidates = $effectiveExtraCnCandidates
    requested_extra_cn_candidates = $effectiveRequestedExtraCnCandidates
    extra_cn_candidates_explicit = $effectiveExtraCnCandidatesWasExplicit
    auto_cn_expansion = $autoCnExpansion
    auto_cn_expansion_reason = $autoCnExpansionReason
    history_based_cn_window = ($null -ne $historyWindowTargetCnCandidates)
    history_window_target_cn_candidates = $historyWindowTargetCnCandidates
    observed_cn_per_jp = $observedCnPerJp
    history_mapping_records_sampled = $historyRecordCount
    extra_jp_paragraphs = $effectiveExtraJpParagraphs
    max_jp_paragraphs = $effectiveMaxJpParagraphs
    max_cn_tail_paragraphs = $effectiveMaxCnTailParagraphs
    review_mode = $effectiveReviewMode
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'job_ready' -Message ("Job {0} is ready." -f $jobId)

Write-Host ("Created job: {0}" -f $jobId)
Write-Host ("Mode: {0}" -f $mode)
Write-Host ("JP required: {0}; CN candidates: {1}; extra CN candidates: {2}{3}{4}" -f $jpRows.Count, $cnRows.Count, $effectiveExtraCnCandidates, $(if ($autoCnExpansion) { ' (automatic)' } else { '' }), $(if ($historyBasedExtraCnCandidates -gt 0) { ' (history-based)' } else { '' }))
Write-Host ("Job file: {0}" -f $currentJobPath)
Write-Host ("Write alignment result to: {0}" -f $currentResultPath)
