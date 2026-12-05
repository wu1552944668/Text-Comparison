param(
    [string]$AlignmentDir = ".\alignment"
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir "alignment_common.ps1")

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$state = Read-JsonFile -Path (Join-Path $resolvedAlignment 'state.json')
Assert-AlignmentToolchainUnchanged -State $state
$runId = Get-StateRunId -State $state
if (-not [bool]$state.completed) { throw "Alignment is not complete. Continue from state.json before merging." }
if ((Get-FileSha256 -Path $state.blocks_path) -ne $state.blocks_sha256) { throw "blocks.tsv changed after initialization." }
if ((Get-FileSha256 -Path $state.config_path) -ne $state.config_sha256) { throw "alignment_config.json changed after initialization." }

$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$batchDir = Join-Path $resolvedAlignment 'batches'
$mappingFiles = @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' | Sort-Object Name)
$reportFiles = @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.report.json' | Sort-Object Name)
if ($mappingFiles.Count -eq 0) { throw "No batch mapping files found." }

$errors = New-Object System.Collections.Generic.List[string]
if ($mappingFiles.Count -ne $reportFiles.Count) {
    $errors.Add("Every batch mapping file must have a closed batch report.") | Out-Null
}

$allRecords = New-Object System.Collections.Generic.List[object]
$expectedBatch = 1
$expectedJpStart = [int]$state.jp_start_index
$expectedCnStart = [int]$state.cn_start_index
foreach ($mappingFile in $mappingFiles) {
    $expectedName = 'batch-{0:0000}' -f $expectedBatch
    if ($mappingFile.BaseName -ne ($expectedName + '.mapping')) {
        $errors.Add("Expected $expectedName mapping, found $($mappingFile.Name).") | Out-Null
    }
    $reportPath = Join-Path $batchDir ($expectedName + '.report.json')
    if (-not (Test-Path -LiteralPath $reportPath)) {
        $errors.Add("Missing report for $expectedName.") | Out-Null
    } else {
        $report = Read-JsonFile -Path $reportPath
        if ([int]$report.batch_number -ne $expectedBatch) { $errors.Add("Wrong batch number in $reportPath.") | Out-Null }
        if ([string]$report.mapping_sha256 -ne (Get-FileSha256 -Path $mappingFile.FullName)) {
            $errors.Add("Mapping hash mismatch for $($mappingFile.Name).") | Out-Null
        }
        if ([int]$report.start_jp_index -ne $expectedJpStart) {
            $errors.Add("JP batch boundary mismatch before $expectedName.") | Out-Null
        }
        if ([int]$report.start_cn_index -ne $expectedCnStart) {
            $errors.Add("CN batch boundary mismatch before $expectedName.") | Out-Null
        }
        $expectedJpStart = [int]$report.end_jp_index + 1
        $expectedCnStart = [int]$report.end_cn_index + 1
    }
    foreach ($record in (Get-JsonlRecords -Path $mappingFile.FullName)) { $allRecords.Add($record) | Out-Null }
    $expectedBatch++
}

$jpSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$cnSeen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
$previousJp = [int]$state.jp_start_index - 1
$previousCn = [int]$state.cn_start_index - 1
$reviewCount = 0
$dropCount = 0
$omissionCount = 0
$omittedJpParagraphs = 0
$omittedCnParagraphs = 0
foreach ($record in $allRecords) {
    try { $jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP') }
    catch { $errors.Add($_.Exception.Message) | Out-Null; $jpRows = @() }
    try { $cnRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN') }
    catch { $errors.Add($_.Exception.Message) | Out-Null; $cnRows = @() }

    if ($jpRows.Count -gt 0) {
        if ([int]$jpRows[0].Index -le $previousJp) { $errors.Add("Global JP order is not increasing at $($record.job_id)/$($record.seq).") | Out-Null }
        $previousJp = [int]$jpRows[-1].Index
        foreach ($row in $jpRows) {
            if (-not $jpSeen.Add([string]$row.ID)) { $errors.Add("Duplicate JP ID during merge: $($row.ID)") | Out-Null }
        }
    }
    if ($cnRows.Count -gt 0) {
        if ([int]$cnRows[0].Index -le $previousCn) { $errors.Add("Global CN order is not increasing at $($record.job_id)/$($record.seq).") | Out-Null }
        $previousCn = [int]$cnRows[-1].Index
        foreach ($row in $cnRows) {
            if (-not $cnSeen.Add([string]$row.ID)) { $errors.Add("Duplicate CN ID during merge: $($row.ID)") | Out-Null }
        }
    }
    if ([string]$record.disposition -eq 'review') { $reviewCount++ }
    if ([string]$record.disposition -eq 'drop_non_body') { $dropCount++ }
    if ([string]$record.disposition -eq 'omit_user_approved') {
        $omissionCount++
        $omittedJpParagraphs += $jpRows.Count
        $omittedCnParagraphs += $cnRows.Count
    }
}

for ($index = [int]$state.jp_start_index; $index -le [int]$state.jp_end_index; $index++) {
    $id = [string]$blocks.JP[$index - 1].ID
    if (-not $jpSeen.Contains($id)) { $errors.Add("Missing JP ID after merge: $id") | Out-Null }
}
for ($index = [int]$state.cn_start_index; $index -le [int]$state.cn_end_index; $index++) {
    $id = [string]$blocks.CN[$index - 1].ID
    if (-not $cnSeen.Contains($id)) { $errors.Add("Missing CN ID after merge: $id") | Out-Null }
}

$mergedDir = Join-Path $resolvedAlignment 'merged'
$mergedPath = Join-Path $mergedDir 'alignment.jsonl'
$reportPath = Join-Path $mergedDir 'merge-report.json'
$mergeReport = [ordered]@{
    schema_version = 1
    valid = ($errors.Count -eq 0)
    errors = @($errors)
    batches = $mappingFiles.Count
    mappings = $allRecords.Count
    jp_ids = $jpSeen.Count
    cn_ids = $cnSeen.Count
    review_mappings = $reviewCount
    dropped_non_body_mappings = $dropCount
    user_approved_omission_mappings = $omissionCount
    user_approved_omitted_jp_paragraphs = $omittedJpParagraphs
    user_approved_omitted_cn_paragraphs = $omittedCnParagraphs
    blocks_sha256 = $state.blocks_sha256
    merged_at = (Get-Date).ToString('o')
}
Write-JsonAtomic -Path $reportPath -Value $mergeReport
if ($errors.Count -gt 0) {
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'merge_failed' -Data ([ordered]@{
        run_id = $runId
        errors = @($errors)
        batches = $mappingFiles.Count
        mappings = $allRecords.Count
    })
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'merge_failed' -Message $errors[0]
    foreach ($message in $errors) { Write-Host ("- {0}" -f $message) }
    throw "Batch merge validation failed."
}

$mergedText = (@($allRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n"
Write-Utf8NoBom -Path $mergedPath -Text $mergedText
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'merge_completed' -Data ([ordered]@{
    run_id = $runId
    batches = $mappingFiles.Count
    mappings = $allRecords.Count
    jp_ids = $jpSeen.Count
    cn_ids = $cnSeen.Count
    review_mappings = $reviewCount
    dropped_non_body_mappings = $dropCount
    user_approved_omission_mappings = $omissionCount
    user_approved_omitted_jp_paragraphs = $omittedJpParagraphs
    user_approved_omitted_cn_paragraphs = $omittedCnParagraphs
    merged_sha256 = Get-FileSha256 -Path $mergedPath
    report_sha256 = Get-FileSha256 -Path $reportPath
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'merge_complete' -Message 'All logical batches passed global structural validation.'
Write-Host ("Merged {0} batch(es), {1} mapping(s)." -f $mappingFiles.Count, $allRecords.Count)
Write-Host ("Merged mapping: {0}" -f $mergedPath)
if ($reviewCount -gt 0) { Write-Host ("Review mappings remaining: {0}" -f $reviewCount) }
