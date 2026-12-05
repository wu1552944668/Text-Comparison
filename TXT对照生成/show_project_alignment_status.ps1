param(
    [string]$BooksDir = '',
    [string]$OutputPath = '',
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$booksRoot = if ([string]::IsNullOrWhiteSpace($BooksDir)) {
    Join-Path (Split-Path -Parent $scriptDir) 'output'
} else {
    [System.IO.Path]::GetFullPath((Resolve-AlignmentPath -ScriptDir $scriptDir -Path $BooksDir))
}

function Get-ProjectProgressEntry {
    param([Parameter(Mandatory = $true)][string]$BookDir)

    $bookPath = if (Test-Path (Join-Path $BookDir 'tmp\book.json')) { Join-Path $BookDir 'tmp\book.json' } else { Join-Path $BookDir 'book.json' }
    $alignmentDir = if (Test-Path (Join-Path $BookDir 'tmp\alignment')) { Join-Path $BookDir 'tmp\alignment' } else { Join-Path $BookDir 'alignment' }
    $statePath = Join-Path $alignmentDir 'state.json'
    $progressPath = Join-Path $alignmentDir 'PROGRESS.md'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return $null }

    $state = Read-JsonFile -Path $statePath
    $book = if (Test-Path -LiteralPath $bookPath -PathType Leaf) { Read-JsonFile -Path $bookPath } else { $null }
    $progress = if (Test-Path -LiteralPath $progressPath -PathType Leaf) { Get-Content -LiteralPath $progressPath -Raw -Encoding UTF8 } else { '' }

    $jpTotal = [Math]::Max(0, [int]$state.jp_end_index - [int]$state.jp_start_index + 1)
    $cnTotal = [Math]::Max(0, [int]$state.cn_end_index - [int]$state.cn_start_index + 1)
    $jpDone = [Math]::Max(0, [Math]::Min($jpTotal, [int]$state.jp_next_index - [int]$state.jp_start_index))
    $cnDone = [Math]::Max(0, [Math]::Min($cnTotal, [int]$state.cn_next_index - [int]$state.cn_start_index))

    $status = if ($progress -match '- Status: `([^`]+)`') { $Matches[1] } else { '' }
    $currentJob = [string]$state.current_job_id
    if ([string]::IsNullOrEmpty($currentJob)) { $currentJob = 'none' }

    $lastEvent = ''
    $lastTimestamp = ''
    $activityPath = Join-Path $alignmentDir 'activity.jsonl'
    if (Test-Path -LiteralPath $activityPath -PathType Leaf) {
        $lastLine = Get-Content -LiteralPath $activityPath -Tail 1 -Encoding UTF8
        if (-not [string]::IsNullOrWhiteSpace([string]$lastLine)) {
            try {
                $last = $lastLine | ConvertFrom-Json
                $lastEvent = [string]$last.event
                $lastTimestamp = if ($last.timestamp -is [datetime]) { $last.timestamp.ToString('o') } else { [string]$last.timestamp }
            } catch { $lastEvent = 'unreadable_activity_entry' }
        }
    }

    $blocked = Test-Path -LiteralPath (Join-Path $alignmentDir 'BLOCKED.md') -PathType Leaf
    $hasCurrentJob = [bool]$state.current_job_id
    $summaryState = if ([bool]$state.completed) { 'completed' }
        elseif ($blocked) { 'blocked' }
        elseif ($hasCurrentJob) { 'job_in_progress' }
        else { 'ready_for_next_job' }

    return [pscustomobject][ordered]@{
        book_id = [System.IO.Path]::GetFileName($BookDir)
        state = $summaryState
        completed = [bool]$state.completed
        current_job_id = $currentJob
        status_label = $status
        last_event = $lastEvent
        last_event_at = $lastTimestamp
        jp_done = $jpDone
        jp_total = $jpTotal
        jp_percent = if ($jpTotal -gt 0) { [Math]::Round(100.0 * $jpDone / $jpTotal, 2) } else { 0.0 }
        cn_done = $cnDone
        cn_total = $cnTotal
        cn_percent = if ($cnTotal -gt 0) { [Math]::Round(100.0 * $cnDone / $cnTotal, 2) } else { 0.0 }
        blocks_sha256 = [string]$state.blocks_sha256
        alignment_dir = [System.IO.Path]::GetFullPath($alignmentDir)
        final_output_dir = if ($null -ne $book -and $book.PSObject.Properties.Name -contains 'final_output_dir') { [string]$book.final_output_dir } else { '' }
    }
}

$entries = New-Object System.Collections.Generic.List[object]
if (-not (Test-Path -LiteralPath $booksRoot -PathType Container)) { throw "Books directory not found: $booksRoot" }
foreach ($bookDir in @(Get-ChildItem -LiteralPath $booksRoot -Directory | Sort-Object Name)) {
    $entry = Get-ProjectProgressEntry -BookDir $bookDir.FullName
    if ($null -ne $entry) { $entries.Add($entry) | Out-Null }
}

$summary = [ordered]@{
    total_books = $entries.Count
    completed = @($entries | Where-Object { [bool]$_.completed }).Count
    job_in_progress = @($entries | Where-Object { -not [bool]$_.completed -and [string]$_.current_job_id -ne 'none' -and $_.state -ne 'blocked' }).Count
    ready_for_next_job = @($entries | Where-Object { -not [bool]$_.completed -and [string]$_.current_job_id -eq 'none' -and $_.state -ne 'blocked' }).Count
    blocked = @($entries | Where-Object { $_.state -eq 'blocked' }).Count
    total_jp_paragraphs = @($entries | ForEach-Object { [int]$_.jp_total } | Measure-Object -Sum).Sum
    processed_jp_paragraphs = @($entries | ForEach-Object { [int]$_.jp_done } | Measure-Object -Sum).Sum
    total_cn_paragraphs = @($entries | ForEach-Object { [int]$_.cn_total } | Measure-Object -Sum).Sum
    processed_cn_paragraphs = @($entries | ForEach-Object { [int]$_.cn_done } | Measure-Object -Sum).Sum
}

$report = [ordered]@{
    schema_version = 1
    report_type = 'alignment_project_status'
    books_dir = [System.IO.Path]::GetFullPath($booksRoot)
    generated_at = (Get-Date).ToString('o')
    policy = [ordered]@{
        report_is_read_only = $true
        does_not_modify_alignment_state = $true
        progress_source_is_state_json = $true
    }
    summary = $summary
    books = @($entries.ToArray())
}

if ($Json) {
    $report | ConvertTo-Json -Depth 8
} else {
    Write-Host ("Books: {0}; completed: {1}; in progress: {2}; ready: {3}; blocked: {4}" -f
        $summary.total_books, $summary.completed, $summary.job_in_progress, $summary.ready_for_next_job, $summary.blocked)
    Write-Host ("JP: {0}/{1} paragraphs; CN: {2}/{3} paragraphs." -f
        $summary.processed_jp_paragraphs, $summary.total_jp_paragraphs,
        $summary.processed_cn_paragraphs, $summary.total_cn_paragraphs)
    if ($entries.Count -gt 0) {
        $entries | Select-Object book_id,state,current_job_id,jp_done,jp_total,jp_percent,last_event |
            Format-Table -AutoSize
    }
    if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
        Write-Host ("JSON output path: {0}" -f [System.IO.Path]::GetFullPath($OutputPath))
    }
}

if (-not [string]::IsNullOrWhiteSpace($OutputPath)) {
    $json = $report | ConvertTo-Json -Depth 8
    Write-Utf8NoBom -Path ([System.IO.Path]::GetFullPath($OutputPath)) -Text ($json + "`r`n")
}
