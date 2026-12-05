$ErrorActionPreference = "Stop"
$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptDir = Split-Path -Parent $testDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Assert-True {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) {
        Write-Host ("FAILED: {0}" -f $Message)
        exit 1
    }
    Write-Host ("OK: {0}" -f $Message)
}

function Write-SuggestionBlocks {
    param([string]$Path)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("ID`tLang`tSource`tIndex`tKind`tContent") | Out-Null
    for ($i = 1; $i -le 10; $i++) {
        $lines.Add(("sug_jp-{0:0000}`tJP`tsug_jp`t{0}`tPARAGRAPH`tJP paragraph {0}。" -f $i)) | Out-Null
    }
    for ($i = 1; $i -le 12; $i++) {
        $lines.Add(("sug_cn-{0:0000}`tCN`tsug_cn`t{0}`tPARAGRAPH`tCN paragraph {0}。" -f $i)) | Out-Null
    }
    Write-Utf8NoBom -Path $Path -Text (($lines -join "`r`n") + "`r`n")
}

function Write-SuggestionConfig {
    param([string]$Path)
    $config = [ordered]@{
        schema_version = 1
        jp_core_paragraphs = 5
        jp_core_characters = 10000
        cn_candidate_paragraphs = 7
        cn_candidate_characters = 10000
        anchor_mappings = 2
        max_batch_jobs = 1
        max_batch_jp_paragraphs = 100
        max_batch_input_characters = 100000
        absolute_batch_input_characters = 120000
        minimum_keep_confidence = 0.9
    }
    Write-JsonAtomic -Path $Path -Value $config
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$tempRoot = Join-Path (Split-Path -Parent $scriptDir) '_tmp'
$root = Join-Path $tempRoot ("helper-selftest-$stamp")
$blocksPath = Join-Path $root 'blocks.tsv'
$configPath = Join-Path $root 'config.json'
$alignmentDir = Join-Path $root 'alignment'
New-Item -ItemType Directory -Force -Path $root | Out-Null
Write-SuggestionBlocks -Path $blocksPath
Write-SuggestionConfig -Path $configPath

& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath -AlignmentDir $alignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $alignmentDir

$statePath = Join-Path $alignmentDir 'state.json'
$jobPath = Join-Path $alignmentDir 'current_job.json'
$stateHashBefore = Get-FileSha256 -Path $statePath
$jobHashBefore = Get-FileSha256 -Path $jobPath

# Test 1: plan suggestion
& (Join-Path $scriptDir 'new_alignment_plan_suggestion.ps1') -AlignmentDir $alignmentDir
$suggestionPath = Join-Path $alignmentDir 'current_plan_suggestion.jsonl'
Assert-True -Condition (Test-Path -LiteralPath $suggestionPath -PathType Leaf) -Message 'Plan suggestion must create its JSONL file.'
$suggestionRecords = @(Get-JsonlRecords -Path $suggestionPath)
Assert-True -Condition ($suggestionRecords.Count -ge 2) -Message 'Plan suggestion must contain a meta line plus at least one suggestion record.'
Assert-True -Condition ([string]$suggestionRecords[0].kind -eq 'meta') -Message 'First plan suggestion record must be meta.'
Assert-True -Condition ([bool]$suggestionRecords[0].policy.suggestions_are_not_formal_results) -Message 'Plan suggestion meta must state it is not a formal result.'
Assert-True -Condition ((Get-FileSha256 -Path $statePath) -eq $stateHashBefore -and (Get-FileSha256 -Path $jobPath) -eq $jobHashBefore) `
    -Message 'Plan suggestion must not modify state or current job.'

# Test 2: workspace
& (Join-Path $scriptDir 'build_alignment_workspace.ps1') -AlignmentDir $alignmentDir
$workspacePath = Join-Path $alignmentDir 'current_alignment_workspace.json'
Assert-True -Condition (Test-Path -LiteralPath $workspacePath -PathType Leaf) -Message 'Workspace must create its JSON file.'
$workspace = Read-JsonFile -Path $workspacePath
Assert-True -Condition ([bool]$workspace.policy.workspace_is_read_only) -Message 'Workspace must declare itself read-only.'
Assert-True -Condition ([int]$workspace.window.jp_count -gt 0 -and [int]$workspace.window.cn_candidate_count -gt 0) `
    -Message 'Workspace must include JP and CN candidate counts.'
Assert-True -Condition (@($workspace.pairs).Count -eq [int]$workspace.window.jp_count) `
    -Message 'Workspace pairs must match the JP candidate count.'
Assert-True -Condition (@($workspace.handoff_context.previous_jp).Count -eq 0) -Message 'First job workspace must have no previous handoff context.'
Assert-True -Condition ((Get-FileSha256 -Path $statePath) -eq $stateHashBefore -and (Get-FileSha256 -Path $jobPath) -eq $jobHashBefore) `
    -Message 'Workspace must not modify state or current job.'

# Test 3: project status report
$statusBooksDir = Join-Path $root 'status-books'
$statusBookTmp = Join-Path $statusBooksDir 'helper-fixture\tmp'
New-Item -ItemType Directory -Force -Path $statusBookTmp | Out-Null
Copy-Item -LiteralPath $alignmentDir -Destination (Join-Path $statusBookTmp 'alignment') -Recurse
$reportJson = & (Join-Path $scriptDir 'show_project_alignment_status.ps1') -BooksDir $statusBooksDir -Json
$report = $reportJson | ConvertFrom-Json
Assert-True -Condition ([int]$report.summary.total_books -ge 1) -Message 'Project status report must include at least one book.'
$ourEntry = @($report.books | Where-Object { $_.book_id -eq 'helper-fixture' -and $_.state -eq 'job_in_progress' })
Assert-True -Condition ($ourEntry.Count -eq 1) -Message 'Project status must discover the isolated tmp alignment fixture.'
Assert-True -Condition ($report.summary.total_books -ge 1) -Message 'Project status report summary must be populated.'
Assert-True -Condition ([int]$report.summary.total_jp_paragraphs -gt 0) -Message 'Project status report must aggregate JP paragraph totals.'
$tableText = (& (Join-Path $scriptDir 'show_project_alignment_status.ps1') -BooksDir $statusBooksDir | Out-String)
Assert-True -Condition ($tableText -match 'helper-fixture' -and $tableText -match 'job_in_progress') -Message 'Project status table output must render book rows instead of blank lines.'

# Test 4: artifacts are cleaned on job replacement
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $alignmentDir -ReplaceCurrent
Assert-True -Condition (-not (Test-Path -LiteralPath $suggestionPath -PathType Leaf) -and -not (Test-Path -LiteralPath $workspacePath -PathType Leaf)) `
    -Message 'Job replacement must clean up plan suggestion and workspace artifacts.'

Write-Host ""
Write-Host "All helper tool self-tests passed."
Write-Host ("Self-test artifacts: {0}" -f $root)
