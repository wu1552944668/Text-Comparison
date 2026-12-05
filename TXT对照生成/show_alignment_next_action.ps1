param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
$jobPath = Join-Path $resolvedAlignment 'current_job.json'
$planPath = Join-Path $resolvedAlignment 'current_result_plan.jsonl'
$planManifestPath = Join-Path $resolvedAlignment 'current_result_plan.expansion.json'
$resultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$reviewPath = Join-Path $resolvedAlignment 'current_semantic_review.jsonl'
$boundaryPath = Join-Path $resolvedAlignment 'current_semantic_boundary.json'
$approvalPath = Join-Path $resolvedAlignment 'current_semantic_approval.json'
$blockedPath = Join-Path $resolvedAlignment 'BLOCKED.md'
$alignmentScript = Join-Path $scriptDir 'make_alignment_job.ps1'
$newPlanScript = Join-Path $scriptDir 'new_alignment_result_plan.ps1'
$expandPlanScript = Join-Path $scriptDir 'expand_alignment_result_plan.ps1'
$reviewScript = Join-Path $scriptDir 'review_alignment_job.ps1'
$commitScript = Join-Path $scriptDir 'commit_alignment_job.ps1'
$submitScript = Join-Path $scriptDir 'submit_alignment_job.ps1'
$mergeScript = Join-Path $scriptDir 'merge_alignment_batches.ps1'
$exportScript = Join-Path $scriptDir 'export_aligned_txt.ps1'
$mergedPath = Join-Path (Join-Path $resolvedAlignment 'merged') 'alignment.jsonl'
$bookPath = Join-Path (Split-Path -Parent $resolvedAlignment) 'book.json'
$book = if (Test-Path -LiteralPath $bookPath -PathType Leaf) { Read-JsonFile -Path $bookPath } else { $null }

function New-Action {
    param([string]$Code, [string]$Reason, [string]$Command)
    return [ordered]@{ code = $Code; reason = $Reason; command = $Command; alignment_dir = $resolvedAlignment }
}

$action = $null
if ([bool]$state.completed) {
    $outputDir = if ($null -ne $book -and -not [string]::IsNullOrWhiteSpace([string]$book.final_output_dir)) {
        [System.IO.Path]::GetFullPath([string]$book.final_output_dir)
    } else { Join-Path $resolvedAlignment 'output' }
    $layout = Get-AlignmentExportLayout -AlignmentDir $resolvedAlignment -OutputDir $outputDir
    $requiredOutputs = @($layout.TsvPath, $layout.PairsPath, $layout.ReportPath, $layout.CnPath)
    $missing = @($requiredOutputs | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) -or (Get-Item -LiteralPath $_).Length -eq 0 })
    $mergeFailure = ''
    try { $ready = Assert-AlignmentMergeReady -AlignmentDir $resolvedAlignment -State $state } catch { $mergeFailure = $_.Exception.Message }
    $exportVerified = $false
    if (-not $mergeFailure -and $missing.Count -eq 0) {
        $exports = @(Get-JsonlRecords -Path (Join-Path $resolvedAlignment 'activity.jsonl') | Where-Object { $_.event -eq 'export_completed' -and [string]$_.run_id -eq [string]$state.run_id })
        if ($exports.Count) {
            $export = $exports[-1]
            $exportVerified = -not [bool]$export.allow_review -and
                ($export.PSObject.Properties.Name -contains 'merged_sha256') -and [string]$export.merged_sha256 -eq $ready.MergedHash -and
                [string]$export.aligned_pairs_txt -eq $layout.PairsPath -and [string]$export.aligned_tsv -eq $layout.TsvPath -and
                [string]$export.merge_report -eq $layout.ReportPath -and
                (Get-FileSha256 -Path $layout.PairsPath) -eq [string]$export.aligned_pairs_sha256 -and
                (Get-FileSha256 -Path $layout.TsvPath) -eq [string]$export.aligned_tsv_sha256 -and
                (Get-FileSha256 -Path $layout.ReportPath) -eq [string]$export.merge_report_sha256 -and
                ($export.PSObject.Properties.Name -contains 'aligned_cn_sha256') -and
                (Get-FileSha256 -Path $layout.CnPath) -eq [string]$export.aligned_cn_sha256
        }
    }
    if ($mergeFailure) {
        $action = New-Action -Code 'merge' -Reason ('合并校验需要重新执行: ' + $mergeFailure) -Command ('& ''{0}'' -AlignmentDir ''{1}''' -f $mergeScript, $resolvedAlignment)
    } elseif ($missing.Count -gt 0) {
        $action = New-Action -Code 'export' -Reason ('项目已完成，但成品缺少: ' + ($missing -join ', ')) -Command ('& ''{0}'' -AlignmentDir ''{1}'' -OutputDir ''{2}''' -f $exportScript, $resolvedAlignment, $outputDir)
    } elseif (-not $exportVerified) {
        $action = New-Action -Code 'export' -Reason '成品存在，但缺少有效导出记录或哈希已变化，需重新导出。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -OutputDir ''{2}''' -f $exportScript, $resolvedAlignment, $outputDir)
    } else {
        $action = New-Action -Code 'done' -Reason '完成状态、合并校验和导出文件哈希均已确认。' -Command ''
    }
} elseif (-not $state.current_job_id) {
    $action = New-Action -Code 'make_job' -Reason '没有未提交作业，生成最多 150 段的整体复核窗口。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -MaxJpParagraphs 150 -ReviewMode holistic' -f $alignmentScript, $resolvedAlignment)
} elseif (Test-Path -LiteralPath $blockedPath -PathType Leaf) {
    $action = New-Action -Code 'replace_blocked_job' -Reason '当前作业已被相同失败自动阻断，修正结果或范围后生成替代作业。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -ReplaceCurrent' -f $alignmentScript, $resolvedAlignment)
} elseif (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
    if (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) {
        $action = New-Action -Code 'create_result_plan' -Reason '当前作业尚无结果；先创建紧凑映射计划，减少连续 1:1 的机械 ID 录入。也可直接写 current_result.jsonl 保持兼容。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -Apply' -f $newPlanScript, $resolvedAlignment)
    } else {
        $action = New-Action -Code 'expand_result_plan' -Reason '紧凑映射计划存在但尚未生成正式结果；填写完整计划后确定性展开并生成整窗复核稿。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -Apply' -f $expandPlanScript, $resolvedAlignment)
    }
} elseif (Test-Path -LiteralPath $planPath -PathType Leaf) {
    $needsExpansion = -not (Test-Path -LiteralPath $planManifestPath -PathType Leaf)
    if (-not $needsExpansion) {
        try {
            $planManifest = Read-JsonFile -Path $planManifestPath
            $needsExpansion = [string]$planManifest.plan_sha256 -ne (Get-FileSha256 -Path $planPath) -or
                [string]$planManifest.expanded_result_sha256 -ne (Get-FileSha256 -Path $resultPath)
        } catch { $needsExpansion = $true }
    }
    if ($needsExpansion) {
        $action = New-Action -Code 'reexpand_result_plan' -Reason '计划或正式结果已改变，必须重新展开以恢复计划/结果哈希绑定，并重新进行完整窗口复核。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -Apply' -f $expandPlanScript, $resolvedAlignment)
    } elseif (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf) -or -not (Test-Path -LiteralPath $boundaryPath -PathType Leaf)) {
        $action = New-Action -Code 'create_review' -Reason '映射结果存在，尚未生成结构和语义复核稿。' -Command ('& ''{0}'' -AlignmentDir ''{1}''' -f $reviewScript, $resolvedAlignment)
    } elseif (-not (Test-Path -LiteralPath $approvalPath -PathType Leaf)) {
        $submitCommand = '& ''' + $submitScript + ''' -AlignmentDir ''' + $resolvedAlignment + ''' -ReviewReference ''填写完整窗口和边界核对说明'''
        $action = New-Action -Code 'submit' -Reason '复核稿已生成，完成完整窗口和边界核对后一次性批准并提交。' -Command $submitCommand
    } else {
        $action = New-Action -Code 'commit' -Reason '语义复核已批准，提交当前作业。' -Command ('& ''{0}'' -AlignmentDir ''{1}''' -f $commitScript, $resolvedAlignment)
    }
} elseif (Test-Path -LiteralPath $planManifestPath -PathType Leaf) {
    $action = New-Action -Code 'replace_inconsistent_job' -Reason '存在展开清单但紧凑计划缺失，活动文件不一致；受控替换当前作业。' -Command ('& ''{0}'' -AlignmentDir ''{1}'' -ReplaceCurrent' -f $alignmentScript, $resolvedAlignment)
} elseif (-not (Test-Path -LiteralPath $reviewPath -PathType Leaf) -or -not (Test-Path -LiteralPath $boundaryPath -PathType Leaf)) {
    $action = New-Action -Code 'create_review' -Reason '映射结果存在，尚未生成结构和语义复核稿。' -Command ('& ''{0}'' -AlignmentDir ''{1}''' -f $reviewScript, $resolvedAlignment)
} elseif (-not (Test-Path -LiteralPath $approvalPath -PathType Leaf)) {
    $submitCommand = '& ''' + $submitScript + ''' -AlignmentDir ''' + $resolvedAlignment + ''' -ReviewReference ''填写完整窗口和边界核对说明'''
    $action = New-Action -Code 'submit' -Reason '复核稿已生成，完成完整窗口和边界核对后一次性批准并提交。' -Command $submitCommand
} else {
    $action = New-Action -Code 'commit' -Reason '语义复核已批准，提交当前作业。' -Command ('& ''{0}'' -AlignmentDir ''{1}''' -f $commitScript, $resolvedAlignment)
}

if ($Json) {
    $action | ConvertTo-Json -Depth 5
} else {
    Write-Host ('Action: {0}' -f $action.code)
    Write-Host ('Reason: {0}' -f $action.reason)
    if (-not [string]::IsNullOrWhiteSpace([string]$action.command)) { Write-Host ('Next: {0}' -f $action.command) }
}
