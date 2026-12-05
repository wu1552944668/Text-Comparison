param(
    [string]$AlignmentDir = ".\alignment",
    [switch]$Approve,
    [string]$ReviewedDraftSha256 = '',
    [string]$ReviewedBoundarySha256 = '',
    [string]$ReviewReference = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-ReviewProjection {
    param([Parameter(Mandatory = $true)]$Record)
    return [ordered]@{
        job_id = [string]$Record.job_id
        seq = [int]$Record.seq
        result_record = $Record.result_record
        jp = @($Record.jp)
        cn = @($Record.cn)
    }
}

$script:BoundaryContextParagraphs = 4

function Get-BoundaryProjection {
    param([Parameter(Mandatory = $true)]$Boundary)
    $hasReviewMode = if ($Boundary -is [System.Collections.IDictionary]) { $Boundary.Contains('review_mode') } else { $Boundary.PSObject.Properties.Name -contains 'review_mode' }
    $hasReviewIteration = if ($Boundary -is [System.Collections.IDictionary]) { $Boundary.Contains('review_iteration') } else { $Boundary.PSObject.Properties.Name -contains 'review_iteration' }
    return [ordered]@{
        schema_version = [int]$Boundary.schema_version
        job_id = [string]$Boundary.job_id
        review_mode = if ($hasReviewMode) { [string]$Boundary.review_mode } else { 'per_mapping' }
        review_iteration = if ($hasReviewIteration) { [int]$Boundary.review_iteration } else { 0 }
        job_sha256 = [string]$Boundary.job_sha256
        result_sha256 = [string]$Boundary.result_sha256
        previous_anchors = @($Boundary.previous_anchors)
        first_mapping = $Boundary.first_mapping
        last_mapping = $Boundary.last_mapping
        next_unconsumed_jp = @($Boundary.next_unconsumed_jp)
        next_unconsumed_cn = @($Boundary.next_unconsumed_cn)
        risk_level = [string]$Boundary.risk_level
        risk_flags = @($Boundary.risk_flags)
        boundary_context_paragraphs = [int]$Boundary.boundary_context_paragraphs
    }
}

function Convert-RowsForReview {
    param([object[]]$Rows)
    return @($Rows | ForEach-Object {
        [ordered]@{
            id = [string]$_.ID
            index = [int]$_.Index
            text = [string]$_.Content
        }
    })
}

function Get-StructuralPreflightErrors {
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)]$Job,
        [Parameter(Mandatory = $true)][object[]]$Records,
        [Parameter(Mandatory = $true)]$Blocks,
        [Parameter(Mandatory = $true)]$Config
    )
    $errors = New-Object System.Collections.Generic.List[string]
    $requiredFields = @('job_id', 'seq', 'jp_start', 'jp_end', 'cn_start', 'cn_end', 'type', 'disposition', 'confidence', 'note')
    $allowedTypes = @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')
    $allowedDispositions = @('keep', 'drop_non_body', 'omit_user_approved', 'review')
    $jpAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $cnAllowed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($item in @($Job.jp_required)) { $jpAllowed.Add([string]$item.id) | Out-Null }
    foreach ($item in @($Job.cn_candidates)) { $cnAllowed.Add([string]$item.id) | Out-Null }
    $jpSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $cnSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    $previousJpEnd = 0
    $previousCnEnd = 0

    for ($recordIndex = 0; $recordIndex -lt $Records.Count; $recordIndex++) {
        $record = $Records[$recordIndex]
        $line = $recordIndex + 1
        $propertyNames = @($record.PSObject.Properties.Name)
        $missingFields = @($requiredFields | Where-Object { $propertyNames -notcontains $_ })
        foreach ($field in $missingFields) { $errors.Add("Line $line is missing field '$field'.") | Out-Null }
        if ($missingFields.Count -gt 0) { continue }
        if ([string]$record.job_id -ne [string]$Job.job_id) { $errors.Add("Line $line has the wrong job_id.") | Out-Null }
        try {
            if ([int]$record.seq -ne $line) { $errors.Add("Line $line must use seq=$line.") | Out-Null }
        } catch { $errors.Add("Line $line has a non-numeric seq.") | Out-Null }
        if ([string]$record.type -notin $allowedTypes) { $errors.Add("Line $line has invalid type '$($record.type)'.") | Out-Null }
        if ([string]$record.disposition -notin $allowedDispositions) { $errors.Add("Line $line has invalid disposition '$($record.disposition)'.") | Out-Null }
        try {
            $confidence = [double]$record.confidence
            if ($confidence -lt 0 -or $confidence -gt 1) { $errors.Add("Line $line confidence must be between 0 and 1.") | Out-Null }
        } catch { $confidence = -1; $errors.Add("Line $line has a non-numeric confidence.") | Out-Null }

        $jpRows = @()
        $cnRows = @()
        try { $jpRows = @(Expand-BlockRange -ById $Blocks.ById -ByLangIndex $Blocks.ByLangIndex -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP') }
        catch { $errors.Add("Line $line JP range: $($_.Exception.Message)") | Out-Null }
        try { $cnRows = @(Expand-BlockRange -ById $Blocks.ById -ByLangIndex $Blocks.ByLangIndex -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN') }
        catch { $errors.Add("Line $line CN range: $($_.Exception.Message)") | Out-Null }

        foreach ($row in $jpRows) {
            if (-not $jpAllowed.Contains([string]$row.ID)) { $errors.Add("Line $line uses JP ID outside jp_required: $($row.ID)") | Out-Null }
            if (-not $jpSeen.Add([string]$row.ID)) { $errors.Add("JP ID is used more than once: $($row.ID)") | Out-Null }
        }
        foreach ($row in $cnRows) {
            if (-not $cnAllowed.Contains([string]$row.ID)) { $errors.Add("Line $line uses CN ID outside cn_candidates: $($row.ID)") | Out-Null }
            if (-not $cnSeen.Add([string]$row.ID)) { $errors.Add("CN ID is used more than once: $($row.ID)") | Out-Null }
        }
        if ($jpRows.Count -gt 0) {
            $jpStart = [int]$jpRows[0].Index; $jpEnd = [int]$jpRows[-1].Index
            if ($jpStart -le $previousJpEnd) { $errors.Add("Line $line JP order is not strictly increasing.") | Out-Null }
            $previousJpEnd = $jpEnd
        }
        if ($cnRows.Count -gt 0) {
            $cnStart = [int]$cnRows[0].Index; $cnEnd = [int]$cnRows[-1].Index
            if ($cnStart -le $previousCnEnd) { $errors.Add("Line $line CN order is not strictly increasing.") | Out-Null }
            $previousCnEnd = $cnEnd
        }
        $jpCount = $jpRows.Count; $cnCount = $cnRows.Count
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
        if ([string]$record.type -eq 'unresolved' -and ($jpCount + $cnCount) -eq 0) { $errors.Add("Line $line unresolved mapping must contain at least one ID.") | Out-Null }
        if ([string]$record.type -in @('jp_only', 'cn_only') -and [string]$record.disposition -eq 'keep') {
            $errors.Add("Line $line one-sided content must be review or drop_non_body, not keep.") | Out-Null
        }
        if ([string]$record.type -eq 'unresolved' -and [string]$record.disposition -ne 'review') {
            $errors.Add("Line $line unresolved content must use disposition=review.") | Out-Null
        }
        if ([string]$record.disposition -eq 'keep' -and $confidence -lt [double]$Config.minimum_keep_confidence) {
            $errors.Add("Line $line keep confidence $confidence is below the configured minimum.") | Out-Null
        }
    }

    if ([string]$Job.mode -in @('normal', 'jp_tail')) {
        foreach ($item in @($Job.jp_required)) {
            if (-not $jpSeen.Contains([string]$item.id)) { $errors.Add("Required JP ID is not covered: $($item.id)") | Out-Null }
        }
    }
    if ([string]$Job.mode -eq 'cn_tail') {
        foreach ($item in @($Job.cn_candidates)) {
            if (-not $cnSeen.Contains([string]$item.id)) { $errors.Add("Required CN tail ID is not covered: $($item.id)") | Out-Null }
        }
    }
    if ($cnSeen.Count -gt 0) {
        $expectedCn = [int]$State.cn_next_index
        foreach ($index in @($cnSeen | ForEach-Object { [int]$Blocks.ById[$_].Index } | Sort-Object)) {
            if ($index -ne $expectedCn) { $errors.Add("CN IDs must form a contiguous prefix from index $($State.cn_next_index); expected $expectedCn, found $index.") | Out-Null; break }
            $expectedCn++
        }
        $lastCandidate = @($Job.cn_candidates)[-1]
        if ([string]$Job.mode -eq 'normal' -and $null -ne $lastCandidate -and -not [bool]$Job.cn_candidates_reach_end -and
            $expectedCn -gt [int]$State.cn_next_index -and
            $expectedCn - 1 -eq [int]$lastCandidate.index) {
            $errors.Add('CN candidate buffer was exhausted. Regenerate the same job with -ReplaceCurrent to expand the candidate window.') | Out-Null
        }
    }
    return @($errors | ForEach-Object { [string]$_ })
}

function Get-ExpectedReviewData {
    param($State, $Job, [object[]]$Records, $Blocks, [string]$JobHash, [string]$ResultHash)

    $reviewRows = New-Object System.Collections.Generic.List[object]
    $usedCnIndices = New-Object System.Collections.Generic.List[int]
    foreach ($record in $Records) {
        $jpRows = @(Expand-BlockRange -ById $Blocks.ById -ByLangIndex $Blocks.ByLangIndex `
            -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP')
        $cnRows = @(Expand-BlockRange -ById $Blocks.ById -ByLangIndex $Blocks.ByLangIndex `
            -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
        foreach ($row in $cnRows) { $usedCnIndices.Add([int]$row.Index) | Out-Null }
        $reviewRows.Add([ordered]@{
            job_id = [string]$Job.job_id
            seq = [int]$record.seq
            result_record = $record
            jp = @(Convert-RowsForReview -Rows $jpRows)
            cn = @(Convert-RowsForReview -Rows $cnRows)
            semantic_verdict = ''
            review_note = ''
        }) | Out-Null
    }

    if ($reviewRows.Count -eq 0) { throw 'The current result has no mappings to review.' }

    $nextJp = @()
    $requiredJp = @($Job.jp_required)
    if ($requiredJp.Count -gt 0) {
        $nextJpIndex = [int]$requiredJp[-1].index + 1
        for ($index = $nextJpIndex; $index -le [Math]::Min([int]$State.jp_end_index, $nextJpIndex + $script:BoundaryContextParagraphs - 1); $index++) {
            if ($Blocks.ByLangIndex.JP.ContainsKey($index)) { $nextJp += $Blocks.ByLangIndex.JP[$index] }
        }
    }

    $nextCnIndex = [int]$State.cn_next_index
    if ($usedCnIndices.Count -gt 0) {
        $nextCnIndex = [int](($usedCnIndices | Measure-Object -Maximum).Maximum + 1)
    }
    $nextCn = @()
    for ($index = $nextCnIndex; $index -le [Math]::Min([int]$State.cn_end_index, $nextCnIndex + $script:BoundaryContextParagraphs - 1); $index++) {
        if ($Blocks.ByLangIndex.CN.ContainsKey($index)) { $nextCn += $Blocks.ByLangIndex.CN[$index] }
    }

    $riskFlags = New-Object System.Collections.Generic.List[string]
    $lastResult = $reviewRows[-1].result_record
    if ([string]$lastResult.type -ne '1:1' -or [string]$lastResult.disposition -ne 'keep') {
        $riskFlags.Add('last_mapping_requires_boundary_attention') | Out-Null
    }
    $lastCnReviewRows = @($reviewRows[-1].cn)
    if ([string]$Job.mode -eq 'normal' -and $lastCnReviewRows.Count -gt 0 -and @($Job.cn_candidates).Count -gt 0 -and
        [int]$lastCnReviewRows[-1].index -eq [int]@($Job.cn_candidates)[-1].index -and -not [bool]$Job.cn_candidates_reach_end) {
        $riskFlags.Add('cn_candidate_edge_reached') | Out-Null
    }
    $sentenceEndPattern = '[。！？!?」』）】》〉]$'
    $lastJpText = (@($reviewRows[-1].jp | ForEach-Object { [string]$_.text }) -join '')
    $lastCnText = (@($reviewRows[-1].cn | ForEach-Object { [string]$_.text }) -join '')
    if ($nextJp.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($lastJpText) -and $lastJpText -notmatch $sentenceEndPattern) {
        $riskFlags.Add('jp_sentence_may_cross_job_boundary') | Out-Null
    }
    if ($nextCn.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($lastCnText) -and $lastCnText -notmatch $sentenceEndPattern) {
        $riskFlags.Add('cn_sentence_may_cross_job_boundary') | Out-Null
    }
    if ($nextJp.Count -gt 0 -and [string]$nextJp[0].Content -match '^[」』）】》〉，、。！？!?]') {
        $riskFlags.Add('next_jp_starts_with_continuation_punctuation') | Out-Null
    }
    if ($nextCn.Count -gt 0 -and [string]$nextCn[0].Content -match '^[」』）】》〉，、。！？!?]') {
        $riskFlags.Add('next_cn_starts_with_continuation_punctuation') | Out-Null
    }
    $riskLevel = if (@($riskFlags | Where-Object { $_ -match 'continuation|edge' }).Count -gt 0) { 'high' }
        elseif ($riskFlags.Count -gt 0) { 'medium' } else { 'low' }

    $boundary = [ordered]@{
        schema_version = 1
        job_id = [string]$Job.job_id
        review_mode = if ($Job.PSObject.Properties.Name -contains 'review_mode') { [string]$Job.review_mode } else { 'per_mapping' }
        review_iteration = 0
        job_sha256 = $JobHash
        result_sha256 = $ResultHash
        previous_anchors = @($Job.anchors_read_only)
        first_mapping = Get-ReviewProjection -Record $reviewRows[0]
        last_mapping = Get-ReviewProjection -Record $reviewRows[-1]
        next_unconsumed_jp = @(Convert-RowsForReview -Rows $nextJp)
        next_unconsumed_cn = @(Convert-RowsForReview -Rows $nextCn)
        risk_level = $riskLevel
        risk_flags = @($riskFlags)
        boundary_context_paragraphs = $script:BoundaryContextParagraphs
        head_checked = $false
        tail_checked = $false
        handoff_checked = $false
        window_checked = $false
        recheck_completed = $false
        issues = @()
        review_note = ''
    }
    return [pscustomobject]@{ Rows = @($reviewRows | ForEach-Object { $_ }); Boundary = $boundary }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$resultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$draftPath = Join-Path $resolvedAlignment 'current_semantic_review.jsonl'
$boundaryPath = Join-Path $resolvedAlignment 'current_semantic_boundary.json'
$approvalPath = Join-Path $resolvedAlignment 'current_semantic_approval.json'

$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if (-not $state.current_job_id) { throw 'No current alignment job is registered in state.json.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
$job = Read-JsonFile -Path $jobPath
if ([string]$job.job_id -ne [string]$state.current_job_id) { throw 'Current job does not match state.json.' }
$records = @(Get-JsonlRecords -Path $resultPath)
$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$config = Read-JsonFile -Path $state.config_path
$preflightErrors = @(Get-StructuralPreflightErrors -State $state -Job $job -Records $records -Blocks $blocks -Config $config)
if ($preflightErrors.Count -gt 0) {
    throw ("Structural preflight failed:`r`n- " + ($preflightErrors -join "`r`n- "))
}
$jobHash = Get-FileSha256 -Path $jobPath
$resultHash = Get-FileSha256 -Path $resultPath
$expected = Get-ExpectedReviewData -State $state -Job $job -Records $records -Blocks $blocks -JobHash $jobHash -ResultHash $resultHash
$reviewMode = if ($job.PSObject.Properties.Name -contains 'review_mode') { [string]$job.review_mode } else { 'per_mapping' }
if ($reviewMode -eq 'holistic' -and (Test-Path -LiteralPath $boundaryPath -PathType Leaf)) {
    try {
        $previousBoundary = Read-JsonFile -Path $boundaryPath
        if ([string]$previousBoundary.job_id -eq [string]$job.job_id -and
            [string]$previousBoundary.result_sha256 -ne $resultHash) {
            $expected.Boundary.review_iteration = [Math]::Max(1, [int]$previousBoundary.review_iteration + 1)
        } elseif ([string]$previousBoundary.job_id -eq [string]$job.job_id) {
            $expected.Boundary.review_iteration = [Math]::Max(0, [int]$previousBoundary.review_iteration)
        }
    } catch { }
}

if (-not $Approve) {
    $draftText = (@($expected.Rows | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n"
    Write-Utf8NoBom -Path $draftPath -Text $draftText
    Write-JsonAtomic -Path $boundaryPath -Value $expected.Boundary
    if (Test-Path -LiteralPath $approvalPath -PathType Leaf) { Remove-Item -LiteralPath $approvalPath -Force }
    Write-Host ("Semantic review draft: {0}" -f $draftPath)
    Write-Host ("Boundary review: {0}" -f $boundaryPath)
    Write-Host ("Draft SHA256: {0}" -f (Get-FileSha256 -Path $draftPath))
    Write-Host ("Boundary SHA256: {0}" -f (Get-FileSha256 -Path $boundaryPath))
    if ($reviewMode -eq 'holistic') {
        Write-Host 'Inspect the complete window once. Keep issues in boundary.issues; after all ID/range corrections, regenerate this review and perform the whole-window recheck.'
    } else {
        Write-Host 'Review every row. Edit only semantic_verdict/review_note, then set the three boundary checks and boundary review_note.'
    }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($ReviewedDraftSha256) -or $ReviewedDraftSha256 -notmatch '^[0-9a-fA-F]{64}$') {
    throw '-ReviewedDraftSha256 must be the final 64-character SHA256 of current_semantic_review.jsonl.'
}
if ([string]::IsNullOrWhiteSpace($ReviewedBoundarySha256) -or $ReviewedBoundarySha256 -notmatch '^[0-9a-fA-F]{64}$') {
    throw '-ReviewedBoundarySha256 must be the final 64-character SHA256 of current_semantic_boundary.json.'
}
if ([string]::IsNullOrWhiteSpace($ReviewReference)) { throw '-ReviewReference must describe the completed paragraph and boundary review.' }
if ((Get-FileSha256 -Path $draftPath) -ne $ReviewedDraftSha256.ToLowerInvariant()) { throw 'Semantic review draft hash does not match -ReviewedDraftSha256.' }
if ((Get-FileSha256 -Path $boundaryPath) -ne $ReviewedBoundarySha256.ToLowerInvariant()) { throw 'Boundary review hash does not match -ReviewedBoundarySha256.' }

$reviewRows = @(Get-JsonlRecords -Path $draftPath)
if ($reviewRows.Count -ne $expected.Rows.Count) { throw 'Semantic review row count does not match current_result.jsonl.' }
for ($i = 0; $i -lt $reviewRows.Count; $i++) {
    $actualProjection = Convert-RecordToJsonLine -Record (Get-ReviewProjection -Record $reviewRows[$i])
    $expectedProjection = Convert-RecordToJsonLine -Record (Get-ReviewProjection -Record $expected.Rows[$i])
    if ($actualProjection -ne $expectedProjection) { throw "Read-only semantic review fields changed on line $($i + 1)." }
    $resultRecord = $expected.Rows[$i].result_record
    if ([string]$resultRecord.disposition -eq 'review' -or [string]$resultRecord.type -eq 'unresolved') {
        throw "Line $($i + 1) is unresolved/review and cannot receive semantic approval."
    }
    if ($reviewMode -eq 'holistic') {
        if (([string]$resultRecord.type -ne '1:1' -or [string]$resultRecord.disposition -ne 'keep') -and
            [string]::IsNullOrWhiteSpace([string]$reviewRows[$i].review_note)) {
            throw "Line $($i + 1) is a split/merge/one-sided mapping and requires a review_note in holistic mode."
        }
        continue
    }
    $requiredVerdict = switch ([string]$resultRecord.disposition) {
        'keep' { 'aligned' }
        'drop_non_body' { 'non_body' }
        'omit_user_approved' { 'approved_omission' }
        default { throw "Unsupported disposition on line $($i + 1): $($resultRecord.disposition)" }
    }
    if ([string]$reviewRows[$i].semantic_verdict -ne $requiredVerdict) {
        throw "Line $($i + 1) must use semantic_verdict='$requiredVerdict'."
    }
    if (([string]$resultRecord.type -ne '1:1' -or [string]$resultRecord.disposition -ne 'keep') -and
        [string]::IsNullOrWhiteSpace([string]$reviewRows[$i].review_note)) {
        throw "Line $($i + 1) is a split/merge/one-sided mapping and requires a review_note."
    }
}

$boundary = Read-JsonFile -Path $boundaryPath
$actualBoundaryProjection = Convert-RecordToJsonLine -Record (Get-BoundaryProjection -Boundary $boundary)
$expectedBoundaryProjection = Convert-RecordToJsonLine -Record (Get-BoundaryProjection -Boundary $expected.Boundary)
if ($actualBoundaryProjection -ne $expectedBoundaryProjection) { throw 'Read-only boundary review fields changed.' }
foreach ($field in @('head_checked', 'tail_checked', 'handoff_checked')) {
    if (-not [bool]$boundary.$field) { throw "Boundary review requires $field=true." }
}
if ([string]::IsNullOrWhiteSpace([string]$boundary.review_note)) { throw 'Boundary review_note must describe the head, tail, and handoff check.' }
if ([string]$expected.Boundary.risk_level -eq 'high') {
    throw ('High-risk boundary detected; resolve the current mapping/window before approval: ' + (@($expected.Boundary.risk_flags) -join ', '))
}
if ($reviewMode -eq 'holistic') {
    if ([string]$boundary.review_mode -ne 'holistic') { throw 'Boundary review_mode must be holistic for a holistic job.' }
    if (-not [bool]$boundary.window_checked) { throw 'Holistic review requires window_checked=true after inspecting the complete window.' }
    $issues = @($boundary.issues | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    if ($issues.Count -gt 0) { throw ('Holistic review still lists unresolved issues: ' + ($issues -join '; ')) }
    if ([int]$expected.Boundary.review_iteration -gt 0 -and -not [bool]$boundary.recheck_completed) {
        throw 'This result changed after the previous review. Complete a second whole-window recheck and set recheck_completed=true.'
    }
}

$approval = [ordered]@{
    schema_version = 1
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    blocks_sha256 = [string]$state.blocks_sha256
    job_sha256 = $jobHash
    result_sha256 = $resultHash
    semantic_review_sha256 = Get-FileSha256 -Path $draftPath
    boundary_review_sha256 = Get-FileSha256 -Path $boundaryPath
    reviewed_mapping_records = $reviewRows.Count
    review_mode = $reviewMode
    review_iteration = [int]$expected.Boundary.review_iteration
    window_checked = if ($reviewMode -eq 'holistic') { [bool]$boundary.window_checked } else { $false }
    recheck_completed = if ($reviewMode -eq 'holistic') { [bool]$boundary.recheck_completed } else { $false }
    head_checked = $true
    tail_checked = $true
    handoff_checked = $true
    boundary_risk_level = [string]$expected.Boundary.risk_level
    boundary_risk_flags = @($expected.Boundary.risk_flags)
    review_reference = $ReviewReference
    approved_at = (Get-Date).ToString('o')
}
Write-JsonAtomic -Path $approvalPath -Value $approval
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'job_semantic_review_approved' -Data ([ordered]@{
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    result_sha256 = $resultHash
    semantic_review_sha256 = [string]$approval.semantic_review_sha256
    boundary_review_sha256 = [string]$approval.boundary_review_sha256
    reviewed_mapping_records = $reviewRows.Count
    review_reference = $ReviewReference
})
Write-Host ("Semantic review approved for: {0}" -f $job.job_id)
Write-Host ("Approval: {0}" -f $approvalPath)
