param(
    [string]$AlignmentDir = '.\alignment',
    [ValidateNotNullOrEmpty()][string]$JpStartId,
    [ValidateNotNullOrEmpty()][string]$JpEndId,
    [ValidateNotNullOrEmpty()][string]$CnStartId,
    [ValidateNotNullOrEmpty()][string]$CnEndId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments cannot receive a body-omission approval.' }
if ($state.current_job_id) { throw "Body omission approval requires current_job_id to be empty: $($state.current_job_id)" }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ([string]::IsNullOrWhiteSpace($ApprovalReference) -or $ApprovalReference -match '^(?i)(self|agent|ai)[ -]?approved') {
    throw 'ApprovalReference must identify the user approval; the AI cannot approve omission of body text.'
}

$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$hasJpRange = -not [string]::IsNullOrWhiteSpace($JpStartId) -or -not [string]::IsNullOrWhiteSpace($JpEndId)
$hasCnRange = -not [string]::IsNullOrWhiteSpace($CnStartId) -or -not [string]::IsNullOrWhiteSpace($CnEndId)
if ($hasJpRange -eq $hasCnRange) {
    throw 'Specify exactly one complete JP-only range (JpStartId/JpEndId) or CN-only range (CnStartId/CnEndId).'
}
if ($hasJpRange -and ([string]::IsNullOrWhiteSpace($JpStartId) -or [string]::IsNullOrWhiteSpace($JpEndId))) {
    throw 'JP-only omission requires both JpStartId and JpEndId.'
}
if ($hasCnRange -and ([string]::IsNullOrWhiteSpace($CnStartId) -or [string]::IsNullOrWhiteSpace($CnEndId))) {
    throw 'CN-only omission requires both CnStartId and CnEndId.'
}

$omissionSide = if ($hasJpRange) { 'JP' } else { 'CN' }
$jpRows = @()
$cnRows = @()
if ($omissionSide -eq 'JP') {
    $jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex `
        -StartId $JpStartId -EndId $JpEndId -ExpectedLang 'JP')
    if ($jpRows.Count -eq 0) { throw 'The approved JP omission range is empty.' }
    if ($jpRows.Count -gt 150) {
        throw "A JP body-omission approval must fit in one formal window and cannot exceed 150 paragraphs; requested: $($jpRows.Count)."
    }
    $startIndex = [int]$jpRows[0].Index
    $endIndex = [int]$jpRows[-1].Index
    if ($startIndex -lt [int]$state.jp_next_index) {
        throw "The omission range touches committed JP content; next uncommitted index is $($state.jp_next_index)."
    }
    if ($endIndex -gt [int]$state.jp_end_index) { throw 'The omission range exceeds the initialized JP range.' }
} else {
    $cnRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex `
        -StartId $CnStartId -EndId $CnEndId -ExpectedLang 'CN')
    if ($cnRows.Count -eq 0) { throw 'The approved CN omission range is empty.' }
    $startIndex = [int]$cnRows[0].Index
    $endIndex = [int]$cnRows[-1].Index
    if ($startIndex -lt [int]$state.cn_next_index) {
        throw "The omission range touches committed CN content; next uncommitted index is $($state.cn_next_index)."
    }
    if ($endIndex -gt [int]$state.cn_end_index) { throw 'The omission range exceeds the initialized CN range.' }
}

$approvalsDir = Join-Path $resolvedAlignment 'approvals'
$existing = @()
if (Test-Path -LiteralPath $approvalsDir -PathType Container) {
    foreach ($file in @(Get-ChildItem -LiteralPath $approvalsDir -File -Filter 'body-omission-*.json')) {
        $approval = Read-JsonFile -Path $file.FullName
        if (
            [string]$approval.run_id -ne [string]$state.run_id -or
            [string]$approval.blocks_sha256 -ne [string]$state.blocks_sha256
        ) { continue }
        $existingSide = if ($approval.PSObject.Properties.Name -contains 'omission_side') {
            ([string]$approval.omission_side).ToUpperInvariant()
        } else { 'JP' }
        if ($existingSide -ne $omissionSide) { continue }
        $existingStart = if ($omissionSide -eq 'JP') { [int]$approval.jp_start_index } else { [int]$approval.cn_start_index }
        $existingEnd = if ($omissionSide -eq 'JP') { [int]$approval.jp_end_index } else { [int]$approval.cn_end_index }
        if ($existingStart -le $endIndex -and $existingEnd -ge $startIndex) {
            $existing += $file.FullName
        }
    }
}
if ($existing.Count -gt 0) { throw "The requested range overlaps an existing body-omission approval: $($existing[0])" }

$approvalId = 'body-omission-{0}-{1:0000}-{2:0000}' -f `
    (Get-Date).ToString('yyyyMMdd-HHmmss-fff'), $startIndex, $endIndex
$approval = [ordered]@{
    schema_version = 1
    approval_id = $approvalId
    run_id = [string]$state.run_id
    created_at = (Get-Date).ToString('o')
    disposition = 'omit_user_approved'
    omission_side = $omissionSide
    blocks_sha256 = [string]$state.blocks_sha256
    jp_start_id = if ($jpRows.Count -gt 0) { [string]$jpRows[0].ID } else { $null }
    jp_end_id = if ($jpRows.Count -gt 0) { [string]$jpRows[-1].ID } else { $null }
    jp_start_index = if ($jpRows.Count -gt 0) { $startIndex } else { $null }
    jp_end_index = if ($jpRows.Count -gt 0) { $endIndex } else { $null }
    jp_paragraphs = $jpRows.Count
    cn_start_id = if ($cnRows.Count -gt 0) { [string]$cnRows[0].ID } else { $null }
    cn_end_id = if ($cnRows.Count -gt 0) { [string]$cnRows[-1].ID } else { $null }
    cn_start_index = if ($cnRows.Count -gt 0) { $startIndex } else { $null }
    cn_end_index = if ($cnRows.Count -gt 0) { $endIndex } else { $null }
    cn_paragraphs = $cnRows.Count
    approval_reference = $ApprovalReference
    reason = $Reason
}

Write-Host ("Validated user-approved body omission: {0} {1} .. {2} ({3} paragraph(s))." -f `
    $omissionSide, $(if ($omissionSide -eq 'JP') { $approval.jp_start_id } else { $approval.cn_start_id }),
    $(if ($omissionSide -eq 'JP') { $approval.jp_end_id } else { $approval.cn_end_id }),
    $(if ($omissionSide -eq 'JP') { $approval.jp_paragraphs } else { $approval.cn_paragraphs }))
if (-not $Apply) {
    Write-Host 'No files were changed. Re-run with -Apply after reviewing the exact range and user approval reference.'
    return
}

New-Item -ItemType Directory -Force -Path $approvalsDir | Out-Null
$approvalPath = Join-Path $approvalsDir ($approvalId + '.json')
Write-JsonAtomic -Path $approvalPath -Value $approval
$blockedPath = Join-Path $resolvedAlignment 'BLOCKED.md'
$archivedBlockedPath = $null
if (Test-Path -LiteralPath $blockedPath -PathType Leaf) {
    $revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') $approvalId
    New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
    $archivedBlockedPath = Join-Path $revisionDir 'BLOCKED.md'
    Move-Item -LiteralPath $blockedPath -Destination $archivedBlockedPath
}
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'body_omission_approved' -Data ([ordered]@{
    run_id = [string]$state.run_id
    approval_id = $approvalId
    approval_path = $approvalPath
    approval_sha256 = Get-FileSha256 -Path $approvalPath
    omission_side = $omissionSide
    jp_start_id = [string]$approval.jp_start_id
    jp_end_id = [string]$approval.jp_end_id
    jp_paragraphs = [int]$approval.jp_paragraphs
    cn_start_id = [string]$approval.cn_start_id
    cn_end_id = [string]$approval.cn_end_id
    cn_paragraphs = [int]$approval.cn_paragraphs
    approval_reference = $ApprovalReference
    reason = $Reason
    archived_blocked_path = $archivedBlockedPath
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'body_omission_approved' `
    -Message ("User approved omission of {0} {1}..{2}; create a job containing the full range." -f $omissionSide, $startIndex, $endIndex)
Write-Host ("Applied body-omission approval: {0}" -f $approvalPath)
Write-Host 'Create one job containing the complete approved range; do not split the omission across jobs.'
