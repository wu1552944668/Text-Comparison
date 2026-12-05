[CmdletBinding(DefaultParameterSetName = 'Files')]
param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[\p{L}\p{N}][\p{L}\p{N}._-]{0,79}$')][string]$BookId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Files')][string]$JpTxt,
    [Parameter(Mandatory = $true, ParameterSetName = 'Files')][string]$CnTxt,
    [Parameter(Mandatory = $true, ParameterSetName = 'Directory')][string]$TxtDir,
    [string]$OutputDir = "..\output",
    [string]$FinalOutputDir = '',
    [switch]$IncludeAfterword
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Resolve-InputTxt {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Label)
    $resolved = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $Path
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "$Label TXT does not exist: $resolved" }
    if ([System.IO.Path]::GetExtension($resolved) -ine '.txt') { throw "$Label input must be a TXT file: $resolved" }
    return $resolved
}

function Get-TxtLanguageEvidence {
    param([Parameter(Mandatory = $true)][string]$Path)
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $kana = ([regex]::Matches($text, '[\p{IsHiragana}\p{IsKatakana}]')).Count
    $han = ([regex]::Matches($text, '[\p{IsCJKUnifiedIdeographs}]')).Count
    $lang = if ($kana -gt 0 -and ($han -eq 0 -or ($kana / [Math]::Max(1, $han)) -ge 0.05)) {
        'JP'
    } elseif ($han -gt 0) { 'CN' } else { 'UNK' }
    return [pscustomobject]@{ Path = $Path; Lang = $lang; Kana = $kana; Han = $han }
}

if ($PSCmdlet.ParameterSetName -eq 'Directory') {
    $resolvedTxtDir = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $TxtDir
    if (-not (Test-Path -LiteralPath $resolvedTxtDir -PathType Container)) { throw "TXT directory does not exist: $resolvedTxtDir" }
    $txtFiles = @(Get-ChildItem -LiteralPath $resolvedTxtDir -File -Filter '*.txt' | Where-Object { $_.Name -ne '_all_merged.txt' })
    if ($txtFiles.Count -ne 2) { throw "TXT directory must contain exactly two TXT files (excluding _all_merged.txt); found $($txtFiles.Count): $resolvedTxtDir" }
    $evidence = @($txtFiles | ForEach-Object { Get-TxtLanguageEvidence -Path $_.FullName })
    $jpEvidence = @($evidence | Where-Object { $_.Lang -eq 'JP' })
    $cnEvidence = @($evidence | Where-Object { $_.Lang -eq 'CN' })
    if ($jpEvidence.Count -ne 1 -or $cnEvidence.Count -ne 1) {
        $summary = @($evidence | ForEach-Object { '{0}: {1} (kana={2}, han={3})' -f $_.Path, $_.Lang, $_.Kana, $_.Han }) -join '; '
        throw "Could not identify exactly one JP and one CN TXT. $summary"
    }
    $resolvedJp = [string]$jpEvidence[0].Path
    $resolvedCn = [string]$cnEvidence[0].Path
} else {
    $resolvedJp = Resolve-InputTxt -Path $JpTxt -Label 'JP'
    $resolvedCn = Resolve-InputTxt -Path $CnTxt -Label 'CN'
}
if ($resolvedJp -eq $resolvedCn) { throw 'JP and CN inputs must be different files.' }

$resolvedOutput = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $OutputDir
$bookRoot = Join-Path $resolvedOutput $BookId
if ((Test-Path -LiteralPath (Join-Path (Join-Path $bookRoot 'tmp') 'book.json')) -or
    (Test-Path -LiteralPath (Join-Path $bookRoot 'book.json')) -or
    (Test-Path -LiteralPath (Join-Path $bookRoot 'alignment\state.json')) -or
    (Test-Path -LiteralPath (Join-Path $bookRoot 'tmp\alignment\state.json'))) {
    throw "Book directory already exists; choose a new BookId or resume the existing run: $bookRoot"
}
$resolvedFinalOutput = if ([string]::IsNullOrWhiteSpace($FinalOutputDir)) {
    $bookRoot
} else {
    Resolve-AlignmentPath -ScriptDir $scriptDir -Path $FinalOutputDir
}
New-Item -ItemType Directory -Force -Path $resolvedFinalOutput | Out-Null

$tmpDir = Join-Path $bookRoot 'tmp'
$inputDir = Join-Path $tmpDir 'input'
$workingDir = Join-Path $tmpDir 'working'
$alignmentDir = Join-Path $tmpDir 'alignment'
$memoryDir = Join-Path $tmpDir 'memory'
$scriptsDir = Join-Path $tmpDir 'scripts'
New-Item -ItemType Directory -Force -Path $tmpDir, $inputDir, $workingDir, $memoryDir, $scriptsDir | Out-Null

$jpCopy = Join-Path $inputDir ($BookId + '_jp.txt')
$cnCopy = Join-Path $inputDir ($BookId + '_cn.txt')
Copy-Item -LiteralPath $resolvedJp -Destination $jpCopy
Copy-Item -LiteralPath $resolvedCn -Destination $cnCopy

& (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $inputDir -WorkingDir $workingDir
$blocksPath = Join-Path $workingDir 'blocks.tsv'
$blocks = Get-BlocksData -BlocksPath $blocksPath
$rows = @($blocks.Rows)
$jpRows = @($rows | Where-Object { $_.Lang -eq 'JP' })
$cnRows = @($rows | Where-Object { $_.Lang -eq 'CN' })
$unknownRows = @($rows | Where-Object { $_.Lang -eq 'UNK' })
$jpCount = $jpRows.Count
$cnCount = $cnRows.Count
$unknownCount = $unknownRows.Count
if ($jpCount -eq 0 -or $cnCount -eq 0 -or $unknownCount -gt 0) {
    throw "Language detection failed. JP=$jpCount, CN=$cnCount, UNK=$unknownCount. Check the two input files."
}

$configPath = Join-Path $scriptDir 'alignment_config.json'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -AlignmentDir $alignmentDir -ConfigPath $configPath
$state = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')

$manifest = [ordered]@{
    schema_version = 1
    book_id = $BookId
    created_at = (Get-Date).ToString('o')
    project_dir = $scriptDir
    book_root = $bookRoot
    input_dir = $inputDir
    working_dir = $workingDir
    blocks_path = $blocksPath
    alignment_dir = $alignmentDir
    final_output_dir = $resolvedFinalOutput
    include_afterword = [bool]$IncludeAfterword
    content_scope = if ($IncludeAfterword) { 'novel_body_and_author_afterword' } else { 'novel_body_only' }
    jp_input = [ordered]@{
        source_path = $resolvedJp
        copied_path = $jpCopy
        sha256 = Get-FileSha256 -Path $jpCopy
        paragraphs = $jpCount
    }
    cn_input = [ordered]@{
        source_path = $resolvedCn
        copied_path = $cnCopy
        sha256 = Get-FileSha256 -Path $cnCopy
        paragraphs = $cnCount
    }
    blocks_sha256 = Get-FileSha256 -Path $blocksPath
    run_id = $state.run_id
}
$manifestPath = Join-Path $tmpDir 'book.json'
Write-JsonAtomic -Path $manifestPath -Value $manifest

$prompt = @"
开始处理书籍：$BookId
完整读取 AGENTS.md 和 TXT对照生成\RUNBOOK.md；执行时使用 TXT对照生成\QUICK_CHECKLIST.md。
严禁调用任何子代理或委派工具（invoke_subagent / define_subagent / run_workflow / swarm / research / self），全部步骤由当前主窗口直接同步顺序完成。
"@
$promptPath = Join-Path $tmpDir 'START_PROMPT.txt'
Write-Utf8NoBom -Path $promptPath -Text ($prompt.Trim() + "`r`n")

Write-Host ""
Write-Host ("Prepared book: {0}" -f $BookId)
Write-Host ("JP paragraphs: {0}; CN paragraphs: {1}" -f $jpCount, $cnCount)
Write-Host ("Manifest: {0}" -f $manifestPath)
Write-Host ("Start prompt: {0}" -f $promptPath)
