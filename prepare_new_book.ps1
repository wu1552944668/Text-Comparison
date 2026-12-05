param(
    [Parameter(Mandatory = $true)][ValidatePattern('^[\p{L}\p{N}][\p{L}\p{N}._-]{0,79}$')][string]$BookId,
    [string]$InputDir = '.\input',
    [string]$JpEbook = '',
    [string]$CnEbook = '',
    [string]$TitleRecoveryMapPath = '',
    [switch]$IncludeAfterword,
    [switch]$ReuseConvertedTxt
)

$ErrorActionPreference = 'Stop'
$projectDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$inputDir = if ([IO.Path]::IsPathRooted($InputDir)) { $InputDir } else { Join-Path $projectDir $InputDir }
$outputDir = Join-Path $projectDir 'output'
$bookOutputDir = Join-Path $outputDir $BookId
$convertedDir = Join-Path (Join-Path $bookOutputDir 'tmp') 'source'
$bookWorkDir = $bookOutputDir
$converter = Join-Path $projectDir 'convert_ebook_to_txt.ps1'
$bookInitializer = Join-Path $projectDir 'TXT对照生成\new_alignment_book.ps1'

function Resolve-EbookPath {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Label)
    $resolved = if ([IO.Path]::IsPathRooted($Path)) { [IO.Path]::GetFullPath($Path) } else { [IO.Path]::GetFullPath((Join-Path $projectDir $Path)) }
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "$Label ebook does not exist: $resolved" }
    if ([IO.Path]::GetExtension($resolved).ToLowerInvariant() -notin @('.epub', '.azw3')) {
        throw "$Label ebook must be EPUB or AZW3: $resolved"
    }
    return $resolved
}

function Copy-EbooksToBookOutput {
    param(
        [Parameter(Mandatory = $true)][string[]]$Paths,
        [Parameter(Mandatory = $true)][string]$DestinationDir
    )

    $fileNames = @($Paths | ForEach-Object { [IO.Path]::GetFileName($_) })
    if ($fileNames.Count -ne 2 -or [string]::Equals($fileNames[0], $fileNames[1], [StringComparison]::OrdinalIgnoreCase)) {
        throw 'JP and CN ebooks must have different file names before they can be copied into the same output directory.'
    }

    $copies = @()
    for ($i = 0; $i -lt $Paths.Count; $i++) {
        $source = [IO.Path]::GetFullPath([string]$Paths[$i])
        $destination = Join-Path $DestinationDir $fileNames[$i]
        $sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
        if (Test-Path -LiteralPath $destination) {
            if (-not (Test-Path -LiteralPath $destination -PathType Leaf)) {
                throw "Ebook copy destination is not a file: $destination"
            }
            $destinationHash = (Get-FileHash -LiteralPath $destination -Algorithm SHA256).Hash.ToLowerInvariant()
            if ($destinationHash -ne $sourceHash) {
                throw "Refusing to overwrite a different ebook with the same name: $destination"
            }
        }
        $copies += [pscustomobject]@{
            Source = $source
            Destination = $destination
            Sha256 = $sourceHash
        }
    }

    New-Item -ItemType Directory -Force -Path $DestinationDir | Out-Null
    foreach ($copy in $copies) {
        if (-not (Test-Path -LiteralPath $copy.Destination -PathType Leaf)) {
            Copy-Item -LiteralPath $copy.Source -Destination $copy.Destination
        }
        $copiedHash = (Get-FileHash -LiteralPath $copy.Destination -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($copiedHash -ne $copy.Sha256) {
            throw "Copied ebook failed SHA256 verification: $($copy.Destination)"
        }
    }
    return @($copies | ForEach-Object { $_.Destination })
}

New-Item -ItemType Directory -Force -Path $inputDir, $outputDir | Out-Null
if ((Test-Path -LiteralPath $bookWorkDir) -and -not $ReuseConvertedTxt) {
    throw "Book work directory already exists; resume it or choose a new BookId: $bookWorkDir"
}
$hasJpEbook = -not [string]::IsNullOrWhiteSpace($JpEbook)
$hasCnEbook = -not [string]::IsNullOrWhiteSpace($CnEbook)
if ($hasJpEbook -xor $hasCnEbook) {
    throw 'Specify both -JpEbook and -CnEbook, or specify neither for automatic two-file discovery.'
}

$ebooks = @()
if (-not $ReuseConvertedTxt -or $hasJpEbook) {
    $ebooks = if (-not [string]::IsNullOrWhiteSpace($JpEbook)) {
        @(
            Resolve-EbookPath -Path $JpEbook -Label 'JP'
            Resolve-EbookPath -Path $CnEbook -Label 'CN'
        )
    } else {
        $available = @(Get-ChildItem -LiteralPath $inputDir -File | Where-Object { $_.Extension.ToLowerInvariant() -in @('.epub', '.azw3') })
        if ($available.Count -eq 2) {
            @($available | ForEach-Object { $_.FullName })
        } else {
            $jpBaseNames = @($BookId + '_jp', $BookId + '_ja')
            $cnBaseNames = @($BookId + '_cn', $BookId + '_zh')
            $jpMatches = @($available | Where-Object { $_.BaseName -in $jpBaseNames })
            $cnMatches = @($available | Where-Object { $_.BaseName -in $cnBaseNames })
            if ($jpMatches.Count -eq 1 -and $cnMatches.Count -eq 1) {
                @($jpMatches[0].FullName, $cnMatches[0].FullName)
            } else {
                @()
            }
        }
    }
    if ($ebooks.Count -ne 2) {
        throw "Could not select one JP and one CN ebook from $inputDir. Keep exactly two EPUB/AZW3 files there, name them '${BookId}_jp/_cn' (or '_ja/_zh'), or pass -JpEbook and -CnEbook explicitly."
    }
    if ([IO.Path]::GetFullPath([string]$ebooks[0]) -eq [IO.Path]::GetFullPath([string]$ebooks[1])) { throw 'JP and CN ebooks must be different files.' }
}

if (-not $ReuseConvertedTxt) {
    if (Test-Path -LiteralPath $bookOutputDir) {
        throw "This book output directory already exists. Choose a new BookId, or use -ReuseConvertedTxt after verifying it: $bookOutputDir"
    }
    $ebookCopies = @(Copy-EbooksToBookOutput -Paths $ebooks -DestinationDir $bookOutputDir)
    New-Item -ItemType Directory -Force -Path $convertedDir | Out-Null
    $calibreConfigDir = Join-Path (Join-Path $bookOutputDir 'tmp') 'calibre-config'
    $converterParameters = @{
        InputPath = $ebooks
        OutputDir = $convertedDir
        CalibreConfigDir = $calibreConfigDir
        NoMerge = $true
    }
    if (-not [string]::IsNullOrWhiteSpace($TitleRecoveryMapPath)) {
        $converterParameters.TitleRecoveryMapPath = $TitleRecoveryMapPath
    }
    & $converter @converterParameters
} elseif ($ebooks.Count -eq 2) {
    $ebookCopies = @(Copy-EbooksToBookOutput -Paths $ebooks -DestinationDir $bookOutputDir)
}

$convertedTxt = @(Get-ChildItem -LiteralPath $convertedDir -File -Filter '*.txt' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne '_all_merged.txt' })
if ($convertedTxt.Count -ne 2) {
    throw "The book source directory must contain exactly two converted TXT files; found $($convertedTxt.Count): $convertedDir"
}

$parameters = @{
    BookId = $BookId
    TxtDir = $convertedDir
    OutputDir = $outputDir
    FinalOutputDir = $bookOutputDir
}
if ($IncludeAfterword) { $parameters.IncludeAfterword = $true }
& $bookInitializer @parameters

$bookRoot = $bookOutputDir
Write-Host ""
Write-Host ("Book preparation complete: {0}" -f $bookRoot)
Write-Host ("Start prompt: {0}" -f (Join-Path (Join-Path $bookRoot 'tmp') 'START_PROMPT.txt'))
Write-Host ("Final products will be written under: {0}" -f $bookOutputDir)
if ($ebookCopies.Count -eq 2) {
    Write-Host ("JP ebook copy: {0}" -f $ebookCopies[0])
    Write-Host ("CN ebook copy: {0}" -f $ebookCopies[1])
}
Write-Host ("Input staging directory: {0}" -f $inputDir)
Write-Host 'Source ebooks were read only; verified copies are stored with the final products.'
