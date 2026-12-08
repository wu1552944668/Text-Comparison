$ErrorActionPreference = 'Stop'
$testsDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$scriptDir = Split-Path -Parent $testsDir
$projectRoot = Split-Path -Parent $scriptDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Assert-True {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) { throw "Assertion failed: $Message" }
    Write-Host ("OK: {0}" -f $Message)
}

function Assert-Throws {
    param([Parameter(Mandatory = $true)][scriptblock]$Action, [Parameter(Mandatory = $true)][string]$ExpectedPattern, [Parameter(Mandatory = $true)][string]$Message)
    $threw = $false
    $errMsg = ''
    try { & $Action } catch { $threw = $true; $errMsg = $_.Exception.Message }
    if (-not $threw) { throw "Expected failure but succeeded: $Message" }
    if ($errMsg -notmatch $ExpectedPattern) {
        throw "Unexpected error for '$Message': got '$errMsg', expected pattern '$ExpectedPattern'"
    }
    Write-Host ("OK: {0}" -f $Message)
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
$root = Join-Path $projectRoot ("_tmp\auto-small-gap-selftest-" + $stamp)
$srcDir = Join-Path $root 'src'
$outDir = Join-Path $root 'output'
New-Item -ItemType Directory -Force -Path $srcDir, $outDir | Out-Null

# Build a 20-paragraph JP source (with paragraph 19 over 300 chars) and a 5-paragraph CN source
$jpLines = New-Object System.Collections.Generic.List[string]
for ($i = 1; $i -le 18; $i++) {
    $jpLines.Add("これはテスト用の日本語段落${i}です。") | Out-Null
}
$jpLines.Add(("あ" * 310) + "。") | Out-Null
$jpLines.Add("最後の日本語段落です。") | Out-Null

$cnLines = @(
    '这是测试用的中文段落1。',
    '这是测试用的中文段落2。',
    '这是测试用的中文段落3。',
    '这是测试用的中文段落4。',
    '这是最后的中文段落。'
)

$jpTxt = Join-Path $srcDir 'smallgap_jp.txt'
$cnTxt = Join-Path $srcDir 'smallgap_cn.txt'
Write-Utf8NoBom -Path $jpTxt -Text (($jpLines -join "`r`n") + "`r`n")
Write-Utf8NoBom -Path $cnTxt -Text (($cnLines -join "`r`n") + "`r`n")

$bookId = 'smallgap-test'
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId $bookId -JpTxt $jpTxt -CnTxt $cnTxt -OutputDir $outDir | Out-Null
$alignmentDir = Join-Path $outDir "$bookId\tmp\alignment"
$patchScript = Join-Path $scriptDir 'apply_cn_source_patch.ps1'

# Test 1: Reject > 3 paragraphs
Assert-Throws -ExpectedPattern 'at most 3' -Message 'AutoSmallGap must reject 4 consecutive JP paragraphs.' -Action {
    & $patchScript -AlignmentDir $alignmentDir `
        -ForJpIds @("${bookId}_jp-0002", "${bookId}_jp-0003", "${bookId}_jp-0004", "${bookId}_jp-0005") `
        -BeforeCnId "${bookId}_cn-0002" `
        -Translations @('补译2', '补译3', '补译4', '补译5') `
        -ApprovalReference 'AI 3-candidate selection: 贴合上下文和人物语气且无歧义' `
        -Reason '测试超过3段限制' `
        -AutoSmallGap
}

# Test 2: Reject JP > 300 chars
Assert-Throws -ExpectedPattern '300-character JP limit' -Message 'AutoSmallGap must reject JP paragraphs exceeding 300 chars.' -Action {
    & $patchScript -AlignmentDir $alignmentDir `
        -ForJpId "${bookId}_jp-0019" `
        -BeforeCnId "${bookId}_cn-0005" `
        -Translation '长段落补译。' `
        -ApprovalReference 'AI 3-candidate selection: 贴合上下文和人物语气且无歧义' `
        -Reason '测试超过300字限制' `
        -AutoSmallGap
}

# Test 3: Reject short ApprovalReference
Assert-Throws -ExpectedPattern 'ApprovalReference \(>= 12 chars\)' -Message 'AutoSmallGap must reject trivial ApprovalReference.' -Action {
    & $patchScript -AlignmentDir $alignmentDir `
        -ForJpId "${bookId}_jp-0002" `
        -BeforeCnId "${bookId}_cn-0002" `
        -Translation '补译2。' `
        -ApprovalReference 'auto' `
        -Reason '测试择优说明过短' `
        -AutoSmallGap
}

# Test 4: Valid 3-paragraph dry-run + Apply records patch_origin = ai_auto_small_gap
$beforeState = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
& $patchScript -AlignmentDir $alignmentDir `
    -ForJpIds @("${bookId}_jp-0002", "${bookId}_jp-0003", "${bookId}_jp-0004") `
    -BeforeCnId "${bookId}_cn-0002" `
    -Translations @('自动补译2。', '自动补译3。', '自动补译4。') `
    -ApprovalReference 'AI 3-candidate selection: 选定版最贴合上下文、人物口吻且明快无歧义' `
    -Reason '冻结中文来源缺少3段正文' `
    -AutoSmallGap | Out-Null
$afterDryState = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
Assert-True -Condition ([int]$afterDryState.cn_end_index -eq [int]$beforeState.cn_end_index) `
    -Message 'AutoSmallGap dry-run must not modify state.json.'

& $patchScript -AlignmentDir $alignmentDir `
    -ForJpIds @("${bookId}_jp-0002", "${bookId}_jp-0003", "${bookId}_jp-0004") `
    -BeforeCnId "${bookId}_cn-0002" `
    -Translations @('自动补译2。', '自动补译3。', '自动补译4。') `
    -ApprovalReference 'AI 3-candidate selection: 选定版最贴合上下文、人物口吻且明快无歧义' `
    -Reason '冻结中文来源缺少3段正文' `
    -AutoSmallGap -Apply | Out-Null

$afterApplyState = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
Assert-True -Condition ([int]$afterApplyState.cn_end_index -eq ([int]$beforeState.cn_end_index + 3)) `
    -Message 'AutoSmallGap Apply must insert 3 CN paragraphs.'
$lastEvent = @(Get-JsonlRecords -Path (Join-Path $alignmentDir 'activity.jsonl') | Where-Object { $_.event -eq 'cn_source_patched' })[-1]
Assert-True -Condition ([string]$lastEvent.patch_origin -eq 'ai_auto_small_gap') `
    -Message 'Activity event must record patch_origin=ai_auto_small_gap.'

# Test 5: Scattered small gaps beyond 15 cumulative paragraphs must continue without a cumulative book cap
$nextCnId = "${bookId}_cn-0005"
for ($batch = 0; $batch -lt 4; $batch++) {
    $startJp = 5 + ($batch * 3)
    $ids = @(
        ("{0}_jp-{1:D4}" -f $bookId, $startJp),
        ("{0}_jp-{1:D4}" -f $bookId, ($startJp + 1)),
        ("{0}_jp-{1:D4}" -f $bookId, ($startJp + 2))
    )
    & $patchScript -AlignmentDir $alignmentDir `
        -ForJpIds $ids `
        -BeforeCnId $nextCnId `
        -Translations @("自动补译$startJp。", "自动补译$($startJp+1)。", "自动补译$($startJp+2)。") `
        -ApprovalReference 'AI 3-candidate selection: 选定版最贴合上下文、人物口吻且明快无歧义' `
        -Reason "累计测试批次$batch" `
        -AutoSmallGap -Apply | Out-Null
    $nextCnNum = 5 + (($batch + 1) * 3)
    $nextCnId = "{0}_cn-{1:D4}" -f $bookId, $nextCnNum
}

$before16State = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
& $patchScript -AlignmentDir $alignmentDir `
    -ForJpId "${bookId}_jp-0017" `
    -BeforeCnId $nextCnId `
    -Translation '第16段自动补译。' `
    -ApprovalReference 'AI 3-candidate selection: 选定版最贴合上下文、人物口吻且明快无歧义' `
    -Reason '测试超过15段仍允许零星小缺口自动补订' `
    -AutoSmallGap -Apply | Out-Null
$after16State = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
Assert-True -Condition ([int]$after16State.cn_end_index -eq ([int]$before16State.cn_end_index + 1)) `
    -Message 'AutoSmallGap must allow scattered 1-3 paragraph small gaps beyond 15 cumulative JP paragraphs.'

Write-Host ""
Write-Host "All AutoSmallGap self-tests passed."
Write-Host ("Self-test artifacts: {0}" -f $root)
