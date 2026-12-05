param(
    [string]$AlignmentDir = ".\alignment",
    [switch]$AllowReview
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir "alignment_common.ps1")

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$resultPlanPath = Join-Path $resolvedAlignment 'current_result_plan.jsonl'
$resultPlanManifestPath = Join-Path $resolvedAlignment 'current_result_plan.expansion.json'
$resultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$candidateDraftPath = Join-Path $resolvedAlignment 'current_candidate_draft.json'
$candidateResultPath = Join-Path $resolvedAlignment 'current_candidate_result.jsonl'
$semanticReviewPath = Join-Path $resolvedAlignment 'current_semantic_review.jsonl'
$semanticBoundaryPath = Join-Path $resolvedAlignment 'current_semantic_boundary.json'
$semanticApprovalPath = Join-Path $resolvedAlignment 'current_semantic_approval.json'
$blockedPath = Join-Path $resolvedAlignment 'BLOCKED.md'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw "No current alignment job is registered in state.json." }
$currentJobId = [string]$state.current_job_id
if (Test-Path -LiteralPath $blockedPath -PathType Leaf) {
    throw "Alignment is blocked for current job $currentJobId. Resolve the finding and replace the current job before retrying."
}
$runId = Get-StateRunId -State $state
$jpCursorBefore = [int]$state.jp_next_index
$cnCursorBefore = [int]$state.cn_next_index
$committedBatchNumber = [int]$state.batch_number
$job = Read-JsonFile -Path $jobPath
if ($job.job_id -ne $state.current_job_id) { throw "Current job does not match state.json." }
if ((Get-FileSha256 -Path $state.blocks_path) -ne $state.blocks_sha256) { throw "blocks.tsv changed after initialization." }
if ((Get-FileSha256 -Path $state.config_path) -ne $state.config_sha256) { throw "alignment_config.json changed after initialization." }
$jpRequired = @($job.jp_required | Where-Object { $null -ne $_ })
$cnCandidates = @($job.cn_candidates | Where-Object { $null -ne $_ })

$config = Read-JsonFile -Path $state.config_path
$blocks = Get-BlocksData -BlocksPath $state.blocks_path

function Get-TextSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-ValidationErrorSignature {
    param([Parameter(Mandatory = $true)][string[]]$Messages)
    $canonical = @($Messages | ForEach-Object { [string]$_ } | Sort-Object) -join "`n"
    return Get-TextSha256 -Text $canonical
}

function Get-PriorFailureCount {
    param(
        [Parameter(Mandatory = $true)][string]$JobId,
        [Parameter(Mandatory = $true)][string]$ResultSha256,
        [Parameter(Mandatory = $true)][string]$ErrorSignature
    )
    $activityPath = Join-Path $resolvedAlignment 'activity.jsonl'
    if (-not (Test-Path -LiteralPath $activityPath -PathType Leaf)) { return 0 }
    $count = 0
    foreach ($line in [IO.File]::ReadAllLines($activityPath, [Text.Encoding]::UTF8)) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        try { $event = $line | ConvertFrom-Json } catch { continue }
        $eventJobId = if ($event.PSObject.Properties.Name -contains 'job_id') { [string]$event.job_id } else { '' }
        $eventResultSha256 = if ($event.PSObject.Properties.Name -contains 'result_sha256') { [string]$event.result_sha256 } else { '' }
        $eventName = if ($event.PSObject.Properties.Name -contains 'event') { [string]$event.event } else { '' }
        if ($eventJobId -ne $JobId -or $eventResultSha256 -ne $ResultSha256) { continue }
        if ($eventName -notin @('job_validation_failed', 'job_result_unreadable')) { continue }
        $eventSignature = if ($event.PSObject.Properties.Name -contains 'error_signature') { [string]$event.error_signature } else { '' }
        if ([string]::IsNullOrWhiteSpace($eventSignature)) {
            if ($event.PSObject.Properties.Name -contains 'errors' -and $null -ne $event.errors) {
                $eventSignature = Get-ValidationErrorSignature -Messages @($event.errors)
            } elseif ($event.PSObject.Properties.Name -contains 'error' -and $null -ne $event.error) {
                $eventSignature = Get-ValidationErrorSignature -Messages @([string]$event.error)
            }
        }
        if ($eventSignature -eq $ErrorSignature) { $count++ }
    }
    return $count
}

function Register-ValidationFailure {
    param(
        [Parameter(Mandatory = $true)][string]$Event,
        [Parameter(Mandatory = $true)][string[]]$Messages,
        [Parameter(Mandatory = $true)][string]$ResultSha256
    )
    $signature = Get-ValidationErrorSignature -Messages $Messages
    $failureCount = (Get-PriorFailureCount -JobId $currentJobId -ResultSha256 $ResultSha256 -ErrorSignature $signature) + 1
    $isBlocked = $failureCount -ge 3
    $data = [ordered]@{
        run_id = $runId
        job_id = $currentJobId
        batch_number = $committedBatchNumber
        jp_cursor_unchanged = $jpCursorBefore
        cn_cursor_unchanged = $cnCursorBefore
        result_sha256 = $ResultSha256
        error_signature = $signature
        failure_count = $failureCount
        errors = @($Messages)
    }
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event $Event -Data $data
    if ($isBlocked) {
        $blockedLines = @(
            '# Alignment blocked',
            '',
            ('- Job: `{0}`' -f $currentJobId),
            ('- Result SHA256: `{0}`' -f $ResultSha256),
            ('- Error signature: `{0}`' -f $signature),
            ('- Consecutive identical failures: {0}' -f $failureCount),
            '- Finding:',
            @($Messages | ForEach-Object { ('  - {0}' -f $_) }),
            '- Required action: resolve the finding, then replace this current job before retrying.'
        )
        Write-Utf8NoBom -Path $blockedPath -Text (($blockedLines -join "`r`n") + "`r`n")
        Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'alignment_auto_blocked' -Data ([ordered]@{
            run_id = $runId
            job_id = $currentJobId
            batch_number = $committedBatchNumber
            result_sha256 = $ResultSha256
            error_signature = $signature
            failure_count = $failureCount
            blocked_path = $blockedPath
        })
    }
    return [pscustomobject]@{ error_signature = $signature; failure_count = $failureCount; blocked = $isBlocked }
}

try { $records = Get-JsonlRecords -Path $resultPath }
catch {
    $resultSha256 = if (Test-Path -LiteralPath $resultPath -PathType Leaf) { Get-FileSha256 -Path $resultPath } else { 'missing' }
    $failure = Register-ValidationFailure -Event 'job_result_unreadable' -Messages @($_.Exception.Message) -ResultSha256 $resultSha256
    $status = if ($failure.blocked) { 'blocked' } else { 'validation_failed' }
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status $status -Message $_.Exception.Message
    throw
}
$errors = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$requiredFields = @('job_id', 'seq', 'jp_start', 'jp_end', 'cn_start', 'cn_end', 'type', 'disposition', 'confidence', 'note')
$allowedTypes = @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')
$allowedDispositions = @('keep', 'drop_non_body', 'omit_user_approved', 'review')
$resultPlanExists = Test-Path -LiteralPath $resultPlanPath -PathType Leaf
$resultPlanManifestExists = Test-Path -LiteralPath $resultPlanManifestPath -PathType Leaf
$resultPlanHash = if ($resultPlanExists) { Get-FileSha256 -Path $resultPlanPath } else { $null }
$resultPlanManifestHash = if ($resultPlanManifestExists) { Get-FileSha256 -Path $resultPlanManifestPath } else { $null }
$resultPlan = $null
$resultPlanManifest = $null
if ($resultPlanExists -ne $resultPlanManifestExists) {
    $errors.Add('current_result_plan.jsonl and current_result_plan.expansion.json must either both exist or both be absent.') | Out-Null
} elseif ($resultPlanExists) {
    try {
        $resultPlanRecords = @(Get-JsonlRecords -Path $resultPlanPath)
        $resultPlan = $resultPlanRecords[0]
        $resultPlanManifest = Read-JsonFile -Path $resultPlanManifestPath
        if ([string]$resultPlan.kind -ne 'meta' -or [int]$resultPlan.schema_version -ne 1 -or [string]$resultPlan.plan_type -ne 'alignment_result_plan') {
            $errors.Add('Result-plan metadata is invalid.') | Out-Null
        }
        if ([string]$resultPlan.run_id -ne [string]$state.run_id -or [string]$resultPlan.job_id -ne [string]$job.job_id) {
            $errors.Add('Result-plan metadata does not belong to the active run/job.') | Out-Null
        }
        if ([string]$resultPlan.state_sha256 -ne (Get-FileSha256 -Path $statePath) -or
            [string]$resultPlan.job_sha256 -ne (Get-FileSha256 -Path $jobPath) -or
            [string]$resultPlan.blocks_sha256 -ne [string]$state.blocks_sha256) {
            $errors.Add('Result-plan metadata hashes do not match the active state/job/blocks.') | Out-Null
        }
        if ([string]$resultPlanManifest.manifest_type -ne 'alignment_result_plan_expansion' -or [int]$resultPlanManifest.schema_version -ne 1) {
            $errors.Add('Result-plan expansion manifest is invalid.') | Out-Null
        }
        $manifestChecks = @(
            @('run_id', [string]$resultPlanManifest.run_id, [string]$state.run_id),
            @('job_id', [string]$resultPlanManifest.job_id, [string]$job.job_id),
            @('state_sha256', [string]$resultPlanManifest.state_sha256, (Get-FileSha256 -Path $statePath)),
            @('job_sha256', [string]$resultPlanManifest.job_sha256, (Get-FileSha256 -Path $jobPath)),
            @('blocks_sha256', [string]$resultPlanManifest.blocks_sha256, [string]$state.blocks_sha256),
            @('plan_sha256', [string]$resultPlanManifest.plan_sha256, [string]$resultPlanHash),
            @('expanded_result_sha256', [string]$resultPlanManifest.expanded_result_sha256, (Get-FileSha256 -Path $resultPath))
        )
        foreach ($check in $manifestChecks) {
            if ([string]$check[1] -ne [string]$check[2]) { $errors.Add("Result-plan expansion $($check[0]) does not match the active artifacts.") | Out-Null }
        }
        if ([int]$resultPlanManifest.plan_records -ne ($resultPlanRecords.Count - 1)) {
            $errors.Add('Result-plan expansion plan-record count does not match current_result_plan.jsonl.') | Out-Null
        }
        if ([int]$resultPlanManifest.expanded_mapping_records -ne $records.Count) {
            $errors.Add('Result-plan expansion mapping count does not match current_result.jsonl.') | Out-Null
        }
        $expanderPath = Join-Path $scriptDir 'expand_alignment_result_plan.ps1'
        if ([string]$resultPlanManifest.expander_name -ne 'expand_alignment_result_plan.ps1' -or
            [string]$resultPlanManifest.expander_sha256 -ne (Get-FileSha256 -Path $expanderPath)) {
            $errors.Add('Result-plan expansion was not produced by the active frozen expander.') | Out-Null
        }
    } catch {
        $errors.Add("Result-plan binding is unreadable: $($_.Exception.Message)") | Out-Null
    }
}
$bodyOmissionApprovals = @()
$approvalsDir = Join-Path $resolvedAlignment 'approvals'
if (Test-Path -LiteralPath $approvalsDir -PathType Container) {
    foreach ($file in @(Get-ChildItem -LiteralPath $approvalsDir -File -Filter 'body-omission-*.json')) {
        $approval = Read-JsonFile -Path $file.FullName
        if (
            [string]$approval.run_id -eq [string]$state.run_id -and
            [string]$approval.blocks_sha256 -eq [string]$state.blocks_sha256 -and
            [string]$approval.disposition -eq 'omit_user_approved'
        ) {
            $bodyOmissionApprovals += $approval
        }
    }
}
$jpAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$cnAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
foreach ($item in $jpRequired) { $jpAllowed.Add([string]$item.id) | Out-Null }
foreach ($item in $cnCandidates) { $cnAllowed.Add([string]$item.id) | Out-Null }
$jpSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$cnSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$normalized = New-Object System.Collections.Generic.List[object]
$previousJpEnd = 0
$previousCnEnd = 0

for ($recordIndex = 0; $recordIndex -lt $records.Count; $recordIndex++) {
    $record = $records[$recordIndex]
    $line = $recordIndex + 1
    $propertyNames = @($record.PSObject.Properties.Name)
    $missingFields = @($requiredFields | Where-Object { $propertyNames -notcontains $_ })
    foreach ($field in $missingFields) { $errors.Add("Line $line is missing field '$field'.") | Out-Null }
    if ($missingFields.Count -gt 0) { continue }

    if ([string]$record.job_id -ne [string]$job.job_id) {
        $errors.Add("Line $line has the wrong job_id.") | Out-Null
    }
    if ([int]$record.seq -ne $line) {
        $errors.Add("Line $line must use seq=$line.") | Out-Null
    }
    if ([string]$record.type -notin $allowedTypes) {
        $errors.Add("Line $line has invalid type '$($record.type)'.") | Out-Null
    }
    if ([string]$record.disposition -notin $allowedDispositions) {
        $errors.Add("Line $line has invalid disposition '$($record.disposition)'.") | Out-Null
    }

    try { $confidence = [double]$record.confidence }
    catch {
        $confidence = -1
        $errors.Add("Line $line has a non-numeric confidence.") | Out-Null
    }
    if ($confidence -lt 0 -or $confidence -gt 1) {
        $errors.Add("Line $line confidence must be between 0 and 1.") | Out-Null
    }

    $jpRows = @()
    $cnRows = @()
    try {
        $jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP')
    } catch { $errors.Add("Line $line JP range: $($_.Exception.Message)") | Out-Null }
    try {
        $cnRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
    } catch { $errors.Add("Line $line CN range: $($_.Exception.Message)") | Out-Null }

    foreach ($row in $jpRows) {
        if (-not $jpAllowed.Contains([string]$row.ID)) {
            $errors.Add("Line $line uses JP ID outside jp_required: $($row.ID)") | Out-Null
        }
        if (-not $jpSeen.Add([string]$row.ID)) {
            $errors.Add("JP ID is used more than once: $($row.ID)") | Out-Null
        }
    }
    foreach ($row in $cnRows) {
        if (-not $cnAllowed.Contains([string]$row.ID)) {
            $errors.Add("Line $line uses CN ID outside cn_candidates: $($row.ID)") | Out-Null
        }
        if (-not $cnSeen.Add([string]$row.ID)) {
            $errors.Add("CN ID is used more than once: $($row.ID)") | Out-Null
        }
    }

    if ($jpRows.Count -gt 0) {
        $jpStartIndex = [int]$jpRows[0].Index
        $jpEndIndex = [int]$jpRows[-1].Index
        if ($jpStartIndex -le $previousJpEnd) { $errors.Add("Line $line JP order is not strictly increasing.") | Out-Null }
        $previousJpEnd = $jpEndIndex
    }
    if ($cnRows.Count -gt 0) {
        $cnStartIndex = [int]$cnRows[0].Index
        $cnEndIndex = [int]$cnRows[-1].Index
        if ($cnStartIndex -le $previousCnEnd) { $errors.Add("Line $line CN order is not strictly increasing.") | Out-Null }
        $previousCnEnd = $cnEndIndex
    }

    $jpCount = $jpRows.Count
    $cnCount = $cnRows.Count
    $expectedType = if ($jpCount -eq 1 -and $cnCount -eq 1) { '1:1' }
        elseif ($jpCount -eq 1 -and $cnCount -gt 1) { '1:N' }
        elseif ($jpCount -gt 1 -and $cnCount -eq 1) { 'N:1' }
        elseif ($jpCount -gt 1 -and $cnCount -gt 1) { 'N:M' }
        elseif ($jpCount -gt 0 -and $cnCount -eq 0) { 'jp_only' }
        elseif ($jpCount -eq 0 -and $cnCount -gt 0) { 'cn_only' }
        else { $null }
    if ([string]$record.type -ne 'unresolved' -and [string]$record.type -ne $expectedType) {
        $errors.Add("Line $line type '$($record.type)' does not match its ranges (expected '$expectedType').") | Out-Null
    }
    if ([string]$record.type -eq 'unresolved' -and ($jpCount + $cnCount) -eq 0) {
        $errors.Add("Line $line unresolved mapping must contain at least one ID.") | Out-Null
    }
    if ([string]$record.type -in @('jp_only', 'cn_only') -and [string]$record.disposition -eq 'keep') {
        $errors.Add("Line $line one-sided content must be review or drop_non_body, not keep.") | Out-Null
    }
    if ([string]$record.type -eq 'unresolved' -and [string]$record.disposition -ne 'review') {
        $errors.Add("Line $line unresolved content must use disposition=review.") | Out-Null
    }
    if ([string]$record.disposition -eq 'keep' -and $confidence -lt [double]$config.minimum_keep_confidence) {
        $errors.Add("Line $line keep confidence $confidence is below the configured minimum.") | Out-Null
    }
    if ([string]$record.disposition -eq 'drop_non_body' -and $confidence -lt 0.9) {
        $warnings.Add("Line $line drops non-body content with confidence $confidence.") | Out-Null
    }
    if ([string]$record.disposition -eq 'omit_user_approved') {
        $omissionSide = if ($jpCount -gt 0 -and $cnCount -eq 0) { 'JP' }
            elseif ($jpCount -eq 0 -and $cnCount -gt 0) { 'CN' }
            else { $null }
        if ($null -eq $omissionSide) {
            $errors.Add("Line $line omit_user_approved must be one JP-only or CN-only range.") | Out-Null
        } else {
            $matchingApprovals = @($bodyOmissionApprovals | Where-Object {
                $approvalSide = if ($_.PSObject.Properties.Name -contains 'omission_side') {
                    ([string]$_.omission_side).ToUpperInvariant()
                } else { 'JP' }
                if ($approvalSide -ne $omissionSide) { return $false }
                if ($omissionSide -eq 'JP') {
                    return [string]$_.jp_start_id -eq [string]$jpRows[0].ID -and
                        [string]$_.jp_end_id -eq [string]$jpRows[-1].ID -and
                        [int]$_.jp_paragraphs -eq $jpCount
                }
                return [string]$_.cn_start_id -eq [string]$cnRows[0].ID -and
                    [string]$_.cn_end_id -eq [string]$cnRows[-1].ID -and
                    [int]$_.cn_paragraphs -eq $cnCount
            })
            if ($matchingApprovals.Count -ne 1) {
                $errors.Add("Line $line does not exactly match one active user-approved $omissionSide body-omission range.") | Out-Null
            }
        }
    }

    $normalized.Add([ordered]@{
        job_id = [string]$record.job_id
        seq = [int]$record.seq
        jp_start = if ($jpRows.Count -gt 0) { [string]$jpRows[0].ID } else { $null }
        jp_end = if ($jpRows.Count -gt 0) { [string]$jpRows[-1].ID } else { $null }
        cn_start = if ($cnRows.Count -gt 0) { [string]$cnRows[0].ID } else { $null }
        cn_end = if ($cnRows.Count -gt 0) { [string]$cnRows[-1].ID } else { $null }
        type = [string]$record.type
        disposition = [string]$record.disposition
        confidence = $confidence
        note = (([string]$record.note) -replace "`t", ' ' -replace "`r?`n", ' ')
    }) | Out-Null
}

if ([string]$job.mode -in @('normal', 'jp_tail')) {
    foreach ($item in $jpRequired) {
        if (-not $jpSeen.Contains([string]$item.id)) { $errors.Add("Required JP ID is not covered: $($item.id)") | Out-Null }
    }
}
if ([string]$job.mode -eq 'cn_tail') {
    foreach ($item in $cnCandidates) {
        if (-not $cnSeen.Contains([string]$item.id)) { $errors.Add("Required CN tail ID is not covered: $($item.id)") | Out-Null }
    }
}

if ($cnSeen.Count -gt 0) {
    $usedCnIndices = @($cnSeen | ForEach-Object { [int]$blocks.ById[$_].Index } | Sort-Object)
    $expectedCn = [int]$state.cn_next_index
    foreach ($index in $usedCnIndices) {
        if ($index -ne $expectedCn) {
            $errors.Add("CN IDs must form a contiguous prefix from index $($state.cn_next_index); expected $expectedCn, found $index.") | Out-Null
            break
        }
        $expectedCn++
    }
    if ([string]$job.mode -eq 'normal' -and -not [bool]$job.cn_candidates_reach_end) {
        $lastCandidateIndex = [int]$cnCandidates[-1].index
        if ($usedCnIndices[-1] -eq $lastCandidateIndex) {
            $errors.Add("CN candidate buffer was exhausted. Regenerate the same job with -ExtraCnCandidates before committing.") | Out-Null
        }
    }
}

$reviewRecords = @($normalized | Where-Object { $_.disposition -eq 'review' })
if ($reviewRecords.Count -gt 0 -and -not $AllowReview) {
    $errors.Add("$($reviewRecords.Count) review mapping(s) remain. Resolve them before committing, or use -AllowReview only for a diagnostic run.") | Out-Null
}

$semanticApproval = $null
if (-not (Test-Path -LiteralPath $semanticApprovalPath -PathType Leaf)) {
    $errors.Add('Missing current_semantic_approval.json. Generate and complete the per-mapping semantic review before committing.') | Out-Null
} elseif (-not (Test-Path -LiteralPath $semanticReviewPath -PathType Leaf)) {
    $errors.Add('Semantic approval exists, but current_semantic_review.jsonl is missing.') | Out-Null
} elseif (-not (Test-Path -LiteralPath $semanticBoundaryPath -PathType Leaf)) {
    $errors.Add('Semantic approval exists, but current_semantic_boundary.json is missing.') | Out-Null
} else {
    try { $semanticApproval = Read-JsonFile -Path $semanticApprovalPath }
    catch { $errors.Add("Semantic approval is unreadable: $($_.Exception.Message)") | Out-Null }
    if ($null -ne $semanticApproval) {
        $approvalChecks = @(
            @('run_id', [string]$semanticApproval.run_id, [string]$state.run_id),
            @('job_id', [string]$semanticApproval.job_id, [string]$job.job_id),
            @('blocks_sha256', [string]$semanticApproval.blocks_sha256, [string]$state.blocks_sha256),
            @('job_sha256', [string]$semanticApproval.job_sha256, (Get-FileSha256 -Path $jobPath)),
            @('result_sha256', [string]$semanticApproval.result_sha256, (Get-FileSha256 -Path $resultPath)),
            @('semantic_review_sha256', [string]$semanticApproval.semantic_review_sha256, (Get-FileSha256 -Path $semanticReviewPath)),
            @('boundary_review_sha256', [string]$semanticApproval.boundary_review_sha256, (Get-FileSha256 -Path $semanticBoundaryPath))
        )
        foreach ($check in $approvalChecks) {
            if ([string]$check[1] -ne [string]$check[2]) {
                $errors.Add("Semantic approval $($check[0]) does not match the active job artifacts.") | Out-Null
            }
        }
        if ([int]$semanticApproval.reviewed_mapping_records -ne $records.Count) {
            $errors.Add('Semantic approval mapping count does not match current_result.jsonl.') | Out-Null
        }
        $approvalReviewMode = if ($semanticApproval.PSObject.Properties.Name -contains 'review_mode') { [string]$semanticApproval.review_mode } else { 'per_mapping' }
        $jobReviewMode = if ($job.PSObject.Properties.Name -contains 'review_mode') { [string]$job.review_mode } else { 'per_mapping' }
        if ($approvalReviewMode -ne $jobReviewMode) {
            $errors.Add('Semantic approval review_mode does not match the current job.') | Out-Null
        }
        if ($approvalReviewMode -eq 'holistic') {
            if (-not [bool]$semanticApproval.window_checked) { $errors.Add('Holistic approval requires window_checked=true.') | Out-Null }
            if ([int]$semanticApproval.review_iteration -gt 0 -and -not [bool]$semanticApproval.recheck_completed) {
                $errors.Add('Holistic approval for a corrected result requires recheck_completed=true.') | Out-Null
            }
        }
        foreach ($field in @('head_checked', 'tail_checked', 'handoff_checked')) {
            if (-not [bool]$semanticApproval.$field) { $errors.Add("Semantic approval requires $field=true.") | Out-Null }
        }
        if ([string]$semanticApproval.boundary_risk_level -eq 'high') {
            $errors.Add('High-risk boundary approval is not allowed. Resolve the current mapping/window and regenerate the review.') | Out-Null
        }
        if ([string]::IsNullOrWhiteSpace([string]$semanticApproval.review_reference)) {
            $errors.Add('Semantic approval review_reference is empty.') | Out-Null
        }
    }
}

$validationReport = [ordered]@{
    schema_version = 1
    job_id = $job.job_id
    valid = ($errors.Count -eq 0)
    errors = @($errors)
    warnings = @($warnings)
    raw_result_sha256 = Get-FileSha256 -Path $resultPath
    result_plan_sha256 = $resultPlanHash
    result_plan_expansion_sha256 = $resultPlanManifestHash
    error_signature = $null
    failure_count = $null
    auto_blocked = $false
    validated_result_sha256 = $null
    checked_at = (Get-Date).ToString('o')
}
$reportPath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.validation.json')
Write-JsonAtomic -Path $reportPath -Value $validationReport
if ($errors.Count -gt 0) {
    $resultSha256 = [string]$validationReport.raw_result_sha256
    $failure = Register-ValidationFailure -Event 'job_validation_failed' `
        -Messages @($errors) -ResultSha256 $resultSha256
    $validationReport.error_signature = $failure.error_signature
    $validationReport.failure_count = $failure.failure_count
    $validationReport.auto_blocked = $failure.blocked
    $validationReport.warnings = @($warnings)
    Write-JsonAtomic -Path $reportPath -Value $validationReport
    $status = if ($failure.blocked) { 'blocked' } else { 'validation_failed' }
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status $status -Message $errors[0]
    Write-Host ("Validation failed for {0}:" -f $job.job_id)
    foreach ($message in $errors) { Write-Host ("- {0}" -f $message) }
    if ($failure.blocked) { Write-Host ("Automatic block after {0} identical failures. Replace the current job after resolving the finding." -f $failure.failure_count) }
    throw "Alignment result did not pass validation. State was not changed."
}

$rawArchivePath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.raw.jsonl')
Copy-Item -LiteralPath $resultPath -Destination $rawArchivePath -Force
$resultPlanArchivePath = $null
$resultPlanManifestArchivePath = $null
if ($resultPlanExists) {
    $resultPlanArchivePath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.result-plan.jsonl')
    $resultPlanManifestArchivePath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.result-plan-expansion.json')
    Copy-Item -LiteralPath $resultPlanPath -Destination $resultPlanArchivePath -Force
    Copy-Item -LiteralPath $resultPlanManifestPath -Destination $resultPlanManifestArchivePath -Force
}
$candidateDraftArchivePath = $null
$candidateResultArchivePath = $null
if (Test-Path -LiteralPath $candidateDraftPath -PathType Leaf) {
    $candidateDraftArchivePath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.candidate-draft.json')
    Copy-Item -LiteralPath $candidateDraftPath -Destination $candidateDraftArchivePath -Force
}
if (Test-Path -LiteralPath $candidateResultPath -PathType Leaf) {
    $candidateResultArchivePath = Join-Path (Join-Path $resolvedAlignment 'results') ($job.job_id + '.candidate-result.jsonl')
    Copy-Item -LiteralPath $candidateResultPath -Destination $candidateResultArchivePath -Force
}
$validatedPath = Join-Path (Join-Path $resolvedAlignment 'validated') ($job.job_id + '.jsonl')
$validatedText = (@($normalized | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n"
Write-Utf8NoBom -Path $validatedPath -Text $validatedText
$reviewsDir = Join-Path $resolvedAlignment 'reviews'
New-Item -ItemType Directory -Force -Path $reviewsDir | Out-Null
$semanticReviewArchivePath = Join-Path $reviewsDir ($job.job_id + '.semantic-review.jsonl')
$semanticBoundaryArchivePath = Join-Path $reviewsDir ($job.job_id + '.semantic-boundary.json')
$semanticApprovalArchivePath = Join-Path $reviewsDir ($job.job_id + '.semantic-approval.json')
Copy-Item -LiteralPath $semanticReviewPath -Destination $semanticReviewArchivePath -Force
Copy-Item -LiteralPath $semanticBoundaryPath -Destination $semanticBoundaryArchivePath -Force
Copy-Item -LiteralPath $semanticApprovalPath -Destination $semanticApprovalArchivePath -Force
$validationReport.validated_result_sha256 = Get-FileSha256 -Path $validatedPath
$validationReport.semantic_review_sha256 = Get-FileSha256 -Path $semanticReviewArchivePath
$validationReport.semantic_boundary_sha256 = Get-FileSha256 -Path $semanticBoundaryArchivePath
$validationReport.semantic_approval_sha256 = Get-FileSha256 -Path $semanticApprovalArchivePath
if ($null -ne $resultPlanArchivePath) {
    $validationReport.result_plan_sha256 = Get-FileSha256 -Path $resultPlanArchivePath
    $validationReport.result_plan_expansion_sha256 = Get-FileSha256 -Path $resultPlanManifestArchivePath
}
Write-JsonAtomic -Path $reportPath -Value $validationReport

$batchMappingPath = Join-Path (Join-Path $resolvedAlignment 'batches') ('batch-{0:0000}.mapping.jsonl' -f [int]$state.batch_number)
$writer = New-Object System.IO.StreamWriter($batchMappingPath, $true, (New-Object System.Text.UTF8Encoding($false)))
try {
    foreach ($record in $normalized) { $writer.WriteLine((Convert-RecordToJsonLine -Record $record)) }
} finally { $writer.Dispose() }

$issuesPath = Join-Path $resolvedAlignment 'issues.tsv'
if (-not (Test-Path -LiteralPath $issuesPath)) {
    Write-Utf8NoBom -Path $issuesPath -Text "Batch`tJob`tSeq`tType`tDisposition`tConfidence`tJP`tCN`tNote`r`n"
}
$issueWriter = New-Object System.IO.StreamWriter($issuesPath, $true, (New-Object System.Text.UTF8Encoding($false)))
try {
    foreach ($record in $normalized | Where-Object { $_.disposition -in @('review', 'omit_user_approved') -or $_.confidence -lt [double]$config.minimum_keep_confidence }) {
        $issueWriter.WriteLine(("{0}`t{1}`t{2}`t{3}`t{4}`t{5}`t{6}..{7}`t{8}..{9}`t{10}" -f
            $state.batch_number, $job.job_id, $record.seq, $record.type, $record.disposition, $record.confidence,
            $record.jp_start, $record.jp_end, $record.cn_start, $record.cn_end, $record.note))
    }
} finally { $issueWriter.Dispose() }

$jpCommitted = $jpSeen.Count
$inputCharacters = 0
foreach ($item in $jpRequired) { $inputCharacters += ([string]$item.content).Length }
foreach ($item in $cnCandidates) { $inputCharacters += ([string]$item.content).Length }
if ($jpSeen.Count -gt 0) {
    $state.jp_next_index = (@($jpSeen | ForEach-Object { [int]$blocks.ById[$_].Index } | Measure-Object -Maximum).Maximum + 1)
}
if ($cnSeen.Count -gt 0) {
    $state.cn_next_index = (@($cnSeen | ForEach-Object { [int]$blocks.ById[$_].Index } | Measure-Object -Maximum).Maximum + 1)
}
$state.batch_jobs = [int]$state.batch_jobs + 1
$state.batch_jp_paragraphs = [int]$state.batch_jp_paragraphs + $jpCommitted
$state.batch_input_characters = [int]$state.batch_input_characters + $inputCharacters
$state.job_number = [int]$state.job_number + 1
$state.current_job_id = $null
$state.current_job_path = $null
$state.completed = ([int]$state.jp_next_index -gt [int]$state.jp_end_index -and [int]$state.cn_next_index -gt [int]$state.cn_end_index)
$state.updated_at = (Get-Date).ToString('o')

$closeBatch = [bool]$state.completed -or [int]$state.batch_jobs -ge [int]$config.max_batch_jobs -or
    [int]$state.batch_jp_paragraphs -ge [int]$config.max_batch_jp_paragraphs -or
    [int]$state.batch_input_characters -ge [int]$config.max_batch_input_characters
if ([int]$state.batch_input_characters -gt [int]$config.absolute_batch_input_characters) {
    $warnings.Add("Batch exceeded the absolute character target while finishing a complete job.") | Out-Null
}

$batchReportPath = $null
if ($closeBatch) {
    $batchReport = [ordered]@{
        schema_version = 1
        batch_number = [int]$state.batch_number
        mapping_file = $batchMappingPath
        mapping_sha256 = Get-FileSha256 -Path $batchMappingPath
        start_jp_index = [int]$state.batch_start_jp_index
        end_jp_index = [int]$state.jp_next_index - 1
        start_cn_index = [int]$state.batch_start_cn_index
        end_cn_index = [int]$state.cn_next_index - 1
        jobs = [int]$state.batch_jobs
        jp_paragraphs = [int]$state.batch_jp_paragraphs
        input_characters = [int]$state.batch_input_characters
        completed_book_range = [bool]$state.completed
        closed_at = (Get-Date).ToString('o')
    }
    $batchReportPath = Join-Path (Join-Path $resolvedAlignment 'batches') ('batch-{0:0000}.report.json' -f [int]$state.batch_number)
    Write-JsonAtomic -Path $batchReportPath -Value $batchReport
    if (-not [bool]$state.completed) {
        $state.batch_number = [int]$state.batch_number + 1
        $state.batch_start_jp_index = [int]$state.jp_next_index
        $state.batch_start_cn_index = [int]$state.cn_next_index
        $state.batch_jobs = 0
        $state.batch_jp_paragraphs = 0
        $state.batch_input_characters = 0
    }
}

Write-JsonAtomic -Path $statePath -Value $state
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'job_committed' -Data ([ordered]@{
    run_id = $runId
    job_id = $job.job_id
    batch_number = $committedBatchNumber
    jp_cursor_before = $jpCursorBefore
    jp_cursor_after = [int]$state.jp_next_index
    cn_cursor_before = $cnCursorBefore
    cn_cursor_after = [int]$state.cn_next_index
    mapping_records = $normalized.Count
    jp_ids = $jpSeen.Count
    cn_ids = $cnSeen.Count
    input_characters = $inputCharacters
    types = [ordered]@{
        '1:1' = @($normalized | Where-Object { $_.type -eq '1:1' }).Count
        '1:N' = @($normalized | Where-Object { $_.type -eq '1:N' }).Count
        'N:1' = @($normalized | Where-Object { $_.type -eq 'N:1' }).Count
        'N:M' = @($normalized | Where-Object { $_.type -eq 'N:M' }).Count
        jp_only = @($normalized | Where-Object { $_.type -eq 'jp_only' }).Count
        cn_only = @($normalized | Where-Object { $_.type -eq 'cn_only' }).Count
        unresolved = @($normalized | Where-Object { $_.type -eq 'unresolved' }).Count
    }
    user_approved_omissions = @($normalized | Where-Object { $_.disposition -eq 'omit_user_approved' }).Count
    raw_result_sha256 = Get-FileSha256 -Path $rawArchivePath
    validated_result_sha256 = Get-FileSha256 -Path $validatedPath
    semantic_review_sha256 = Get-FileSha256 -Path $semanticReviewArchivePath
    semantic_boundary_sha256 = Get-FileSha256 -Path $semanticBoundaryArchivePath
    semantic_approval_sha256 = Get-FileSha256 -Path $semanticApprovalArchivePath
    result_plan_sha256 = if ($null -ne $resultPlanArchivePath) { Get-FileSha256 -Path $resultPlanArchivePath } else { $null }
    result_plan_expansion_sha256 = if ($null -ne $resultPlanManifestArchivePath) { Get-FileSha256 -Path $resultPlanManifestArchivePath } else { $null }
    candidate_draft_sha256 = if ($null -ne $candidateDraftArchivePath) { Get-FileSha256 -Path $candidateDraftArchivePath } else { $null }
    candidate_result_sha256 = if ($null -ne $candidateResultArchivePath) { Get-FileSha256 -Path $candidateResultArchivePath } else { $null }
})
if ($closeBatch) {
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'batch_closed' -Data ([ordered]@{
        run_id = $runId
        batch_number = $committedBatchNumber
        report_path = $batchReportPath
        mapping_sha256 = Get-FileSha256 -Path $batchMappingPath
        jp_cursor_after = [int]$state.jp_next_index
        cn_cursor_after = [int]$state.cn_next_index
        completed_range = [bool]$state.completed
    })
}
$progressStatus = if ([bool]$state.completed) { 'alignment_complete' } elseif ($closeBatch) { 'batch_closed' } else { 'job_committed' }
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status $progressStatus -Message ("Committed {0}." -f $job.job_id)
Remove-Item -LiteralPath $jobPath -Force
Remove-Item -LiteralPath $resultPath -Force
if (Test-Path -LiteralPath $resultPlanPath -PathType Leaf) { Remove-Item -LiteralPath $resultPlanPath -Force }
if (Test-Path -LiteralPath $resultPlanManifestPath -PathType Leaf) { Remove-Item -LiteralPath $resultPlanManifestPath -Force }
if (Test-Path -LiteralPath $candidateDraftPath -PathType Leaf) { Remove-Item -LiteralPath $candidateDraftPath -Force }
if (Test-Path -LiteralPath $candidateResultPath -PathType Leaf) { Remove-Item -LiteralPath $candidateResultPath -Force }
Remove-Item -LiteralPath $semanticReviewPath -Force
Remove-Item -LiteralPath $semanticBoundaryPath -Force
Remove-Item -LiteralPath $semanticApprovalPath -Force

Write-Host ("Committed job: {0}" -f $job.job_id)
Write-Host ("Next JP index: {0}; next CN index: {1}" -f $state.jp_next_index, $state.cn_next_index)
if ($closeBatch) { Write-Host "Logical batch closed." }
if ([bool]$state.completed) { Write-Host "Alignment range is complete. Run merge_alignment_batches.ps1 next." }
