[CmdletBinding()]
param(
    [switch]$SkipPipeline
)

$ErrorActionPreference = 'Stop'
$testsDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$alignmentRoot = Split-Path -Parent $testsDir
$projectRoot = Split-Path -Parent $alignmentRoot

$results = New-Object System.Collections.Generic.List[object]

# 1. Syntax check all PowerShell scripts in the repository
$syntaxSw = [System.Diagnostics.Stopwatch]::StartNew()
$scripts = @(Get-ChildItem -Path $projectRoot -Filter '*.ps1' -Recurse -File |
    Where-Object { $_.FullName -notmatch '\\(\.git|input|output|_tmp|backup|powershell-7\.4\.18-win-x64)\\' } |
    Sort-Object FullName -Unique)
$parseErrors = New-Object System.Collections.Generic.List[string]
foreach ($script in $scripts) {
    $tokens = $null
    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors)
    foreach ($err in @($errors)) {
        $parseErrors.Add(('{0}:{1}: {2}' -f $script.FullName, $err.Extent.StartLineNumber, $err.Message)) | Out-Null
    }
}
$syntaxSw.Stop()
if ($parseErrors.Count -gt 0) {
    $parseErrors | ForEach-Object { Write-Error $_ }
    throw "Syntax check failed with $($parseErrors.Count) parse error(s)."
}
$results.Add([pscustomobject]@{
    suite = 'syntax_check'
    status = 'PASS'
    seconds = [Math]::Round($syntaxSw.Elapsed.TotalSeconds, 2)
    detail = "$($scripts.Count) scripts parsed with 0 errors"
}) | Out-Null

# 2. Run test suites
$suites = @(
    @{ Name = 'helper_tests'; Path = (Join-Path $testsDir 'run_helper_tests.ps1') },
    @{ Name = 'cn_source_reorder_tests'; Path = (Join-Path $testsDir 'run_cn_source_reorder_tests.ps1') },
    @{ Name = 'auto_small_gap_tests'; Path = (Join-Path $testsDir 'run_auto_small_gap_tests.ps1') }
)
if (-not $SkipPipeline) {
    $suites += @{ Name = 'pipeline_tests'; Path = (Join-Path $testsDir 'run_pipeline_tests.ps1') }
}

foreach ($suite in $suites) {
    Write-Host ""
    Write-Host ("=== Running {0} ===" -f $suite.Name)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    & $suite.Path
    $exitCode = $LASTEXITCODE
    $sw.Stop()
    if ($exitCode -and $exitCode -ne 0) {
        throw "Test suite '$($suite.Name)' failed with exit code $exitCode."
    }
    $results.Add([pscustomobject]@{
        suite = $suite.Name
        status = 'PASS'
        seconds = [Math]::Round($sw.Elapsed.TotalSeconds, 2)
        detail = Split-Path -Leaf $suite.Path
    }) | Out-Null
}

Write-Host ""
Write-Host "=== Test Summary ==="
$results | Format-Table -AutoSize
Write-Host ("All {0} test suite(s) passed." -f $results.Count)
