param(
    [string]$InputDir = ".\input",
    [string]$WorkingDir = ".\working"
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

function Resolve-PathFromScriptDir {
    param([string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
    return Join-Path $scriptDir $Path
}

function Normalize-Text {
    param([string]$Text)
    return ($Text -replace "\r\n", "`n" -replace "\r", "`n")
}

function Get-NaturalSortKey {
    param([string]$Text)
    $normalized = $Text.Normalize([System.Text.NormalizationForm]::FormKC)
    return ([regex]'\d+').Replace($normalized, { param($m) $m.Value.PadLeft(12, '0') })
}

function Detect-LangFromContent {
    param([string]$Text)
    $sample = Normalize-Text $Text
    $kana = ([regex]::Matches($sample, '[\p{IsHiragana}\p{IsKatakana}]')).Count
    $han = ([regex]::Matches($sample, '[\p{IsCJKUnifiedIdeographs}]')).Count
    if ($kana -gt 0 -and ($han -eq 0 -or ($kana / [Math]::Max(1, $han)) -ge 0.05)) { return 'JP' }
    if ($han -gt 0) { return 'CN' }
    return 'UNK'
}

function Get-DeclaredLangFromFileName {
    param([string]$Name)
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    if ($stem -match '(?i)(?:^|[_-])jp$') { return 'JP' }
    if ($stem -match '(?i)(?:^|[_-])cn$') { return 'CN' }
    return $null
}

function Get-ParagraphUnits {
    param([string]$Text)
    $units = New-Object System.Collections.Generic.List[string]
    $lines = (Normalize-Text $Text).Split("`n")
    foreach ($raw in $lines) {
        $line = ($raw.Trim() -replace "`t", " ")
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $units.Add($line) | Out-Null
    }
    return @($units)
}

$inputPath = Resolve-PathFromScriptDir $InputDir
$workingPath = Resolve-PathFromScriptDir $WorkingDir
New-Item -ItemType Directory -Force -Path $inputPath | Out-Null
New-Item -ItemType Directory -Force -Path $workingPath | Out-Null

$txtFiles = Get-ChildItem -LiteralPath $inputPath -File -Filter *.txt -ErrorAction SilentlyContinue |
    Sort-Object @{ Expression = { Get-NaturalSortKey $_.Name } }, Name

if (-not $txtFiles) { throw "No TXT files found in: $inputPath" }

$blocksPath = Join-Path $workingPath "blocks.tsv"
$writer = New-Object System.IO.StreamWriter($blocksPath, $false, (New-Object System.Text.UTF8Encoding($false)))
try {
    $writer.WriteLine("ID`tLang`tSource`tIndex`tKind`tContent")
    foreach ($file in $txtFiles) {
        $text = [System.IO.File]::ReadAllText($file.FullName, [System.Text.Encoding]::UTF8)
        $lang = Get-DeclaredLangFromFileName $file.Name
        if ([string]::IsNullOrWhiteSpace($lang)) {
            $lang = Detect-LangFromContent $text
        }
        $source = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
        $units = @(Get-ParagraphUnits $text)
        for ($i = 0; $i -lt $units.Count; $i++) {
            $id = "{0}-{1:0000}" -f $source, ($i + 1)
            $writer.WriteLine(("{0}`t{1}`t{2}`t{3}`t{4}`t{5}" -f $id, $lang, $source, ($i + 1), "PARAGRAPH", $units[$i]))
        }
    }
}
finally { $writer.Dispose() }

Write-Host ""
Write-Host ("Done. Blocks file: {0}" -f $blocksPath)
