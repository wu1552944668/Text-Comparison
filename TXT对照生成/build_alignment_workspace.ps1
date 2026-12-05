param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [ValidateRange(1, 8)][int]$HandoffContextParagraphs = 4,
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$draftPath = Join-Path $resolvedAlignment 'current_candidate_draft.json'
$workspacePath = if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    Join-Path $resolvedAlignment 'current_alignment_workspace.json'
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
$jpRows = @($job.jp_required)
$cnRows = @($job.cn_candidates)
if ($jpRows.Count -eq 0 -or $cnRows.Count -eq 0) { throw 'Workspace requires JP and CN candidates.' }

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
$jobIndex = [int]$state.job_number
$jpStartIndex = [int]$jpRows[0].index
$jpEndIndex = [int]$jpRows[$jpRows.Count - 1].index
$cnStartIndex = [int]$cnRows[0].index
$cnEndIndex = [int]$cnRows[$cnRows.Count - 1].index

function Get-ContextRows {
    param(
        [Parameter(Mandatory = $true)]$Blocks,
        [Parameter(Mandatory = $true)][string]$Lang,
        [Parameter(Mandatory = $true)][int]$EndIndex,
        [Parameter(Mandatory = $true)][int]$Count
    )
    $rows = New-Object System.Collections.Generic.List[object]
    if ($EndIndex -le 0) { return @() }
    $start = [Math]::Max(1, $EndIndex - $Count + 1)
    for ($i = $start; $i -le $EndIndex; $i++) {
        if ($Blocks.ByLangIndex[$Lang].ContainsKey($i)) {
            $row = $Blocks.ByLangIndex[$Lang][$i]
            $rows.Add([ordered]@{ id = [string]$row.ID; index = [int]$row.Index; lang = $Lang; content = [string]$row.Content }) | Out-Null
        }
    }
    return @($rows.ToArray())
}

$previousJpEnd = $jpStartIndex - 1
$previousCnEnd = $cnStartIndex - 1
$handoffJp = @(Get-ContextRows -Blocks $blocks -Lang 'JP' -EndIndex $previousJpEnd -Count $HandoffContextParagraphs)
$handoffCn = @(Get-ContextRows -Blocks $blocks -Lang 'CN' -EndIndex $previousCnEnd -Count $HandoffContextParagraphs)

$nextJpStart = $jpEndIndex + 1
$nextCnStart = $cnEndIndex + 1
$nextJp = New-Object System.Collections.Generic.List[object]
$nextCn = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -lt $HandoffContextParagraphs; $i++) {
    $jpIdx = $nextJpStart + $i
    $cnIdx = $nextCnStart + $i
    if ($blocks.ByLangIndex['JP'].ContainsKey($jpIdx)) {
        $row = $blocks.ByLangIndex['JP'][$jpIdx]
        $nextJp.Add([ordered]@{ id = [string]$row.ID; index = [int]$row.Index; lang = 'JP'; content = [string]$row.Content }) | Out-Null
    }
    if ($blocks.ByLangIndex['CN'].ContainsKey($cnIdx)) {
        $row = $blocks.ByLangIndex['CN'][$cnIdx]
        $nextCn.Add([ordered]@{ id = [string]$row.ID; index = [int]$row.Index; lang = 'CN'; content = [string]$row.Content }) | Out-Null
    }
}

$riskIndex = $null
$riskSummary = $null
if (Test-Path -LiteralPath $draftPath -PathType Leaf) {
    $candidateDraft = Read-JsonFile -Path $draftPath
    if ([string]$candidateDraft.job_id -eq [string]$job.job_id) {
        $riskIndex = @($candidateDraft.risk_index)
        $riskSummary = $candidateDraft.risk_summary
    }
}

$jpPairs = New-Object System.Collections.Generic.List[object]
foreach ($jp in $jpRows) {
    $idx = [int]$jp.index
    $cnContent = $null
    $cnId = $null
    if ($idx -le $cnRows.Count) {
        $cnContent = [string]$cnRows[$idx - 1].content
        $cnId = [string]$cnRows[$idx - 1].id
    }
    $jpPairs.Add([ordered]@{
        jp_id = [string]$jp.id
        jp_index = $idx
        jp_content = [string]$jp.content
        cn_candidate_id = $cnId
        cn_candidate_content = $cnContent
    }) | Out-Null
}

$reviewMode = if ($job.PSObject.Properties.Name -contains 'review_mode') { [string]$job.review_mode } else { 'per_mapping' }
$handoffJpArray = @($handoffJp)
$handoffCnArray = @($handoffCn)
$nextJpArray = @($nextJp.ToArray())
$nextCnArray = @($nextCn.ToArray())
$pairsArray = @($jpPairs.ToArray())
$stateHash = Get-FileSha256 -Path $statePath
$jobHash = Get-FileSha256 -Path $jobPath
$workspace = [ordered]@{
    schema_version = 1
    workspace_type = 'alignment_window_workspace'
    run_id = [string]$state.run_id
    job_id = [string]$job.job_id
    job_number = $jobIndex
    review_mode = $reviewMode
    state_sha256 = $stateHash
    job_sha256 = $jobHash
    blocks_sha256 = [string]$state.blocks_sha256
    generated_at = (Get-Date).ToString('o')
    policy = [ordered]@{
        workspace_is_read_only = $true
        does_not_advance_cursors = $true
        does_not_create_formal_results = $true
        full_window_semantic_read_required = $true
        risk_index_prioritizes_attention_only = $true
    }
    window = [ordered]@{
        jp_count = $jpRows.Count
        cn_candidate_count = $cnRows.Count
        jp_start_index = $jpStartIndex
        jp_end_index = $jpEndIndex
        cn_start_index = $cnStartIndex
        cn_end_index = $cnEndIndex
    }
    handoff_context = [ordered]@{
        previous_jp = $handoffJpArray
        previous_cn = $handoffCnArray
        next_jp = $nextJpArray
        next_cn = $nextCnArray
    }
    risk_summary = $riskSummary
    risk_index = $riskIndex
    pairs = $pairsArray
}

Write-JsonAtomic -Path $workspacePath -Value $workspace
Write-Host ("Workspace path: {0}" -f $workspacePath)
Write-Host ("Window: JP {0}-{1} ({2} paragraphs); CN candidates {3} ({4})." -f $jpStartIndex, $jpEndIndex, $jpRows.Count, $cnStartIndex, $cnRows.Count)
Write-Host ("Handoff context: previous JP {0}, CN {1}; next JP {2}, CN {3}." -f $handoffJpArray.Count, $handoffCnArray.Count, $nextJpArray.Count, $nextCnArray.Count)
if ($null -ne $riskSummary) {
    Write-Host ("Risk index attached from candidate draft: {0} items." -f @($riskIndex).Count)
} else {
    Write-Host 'No matching candidate draft found; risk_index is null. Run new_alignment_candidate_draft.ps1 first for structural diagnostics.'
}
Write-Host 'This workspace is read-only and does not advance cursors or create formal mappings.'
