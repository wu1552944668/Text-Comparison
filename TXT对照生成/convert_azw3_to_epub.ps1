[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Azw3Path,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$OutputEpubPath,
    [string]$CalibreConfigDir
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Resolve-ExistingFile {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Label)
    $resolved = [IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "$Label does not exist: $resolved" }
    return $resolved
}

$sourcePath = Resolve-ExistingFile -Path $Azw3Path -Label 'AZW3 source'
if ([IO.Path]::GetExtension($sourcePath) -ine '.azw3') { throw "AZW3 source must have .azw3 extension: $sourcePath" }
$targetPath = [IO.Path]::GetFullPath($OutputEpubPath)
if ([IO.Path]::GetExtension($targetPath) -ine '.epub') { throw "Output must have .epub extension: $targetPath" }
$targetDir = Split-Path -Parent $targetPath
$bookOutputRoot = Split-Path -Parent $sourcePath
if ($targetDir -ne (Join-Path $bookOutputRoot 'tmp\source')) {
    throw 'Converted EPUB and its registration must be stored under the original book output root\tmp\source.'
}
New-Item -ItemType Directory -Force -Path $targetDir | Out-Null
$metadataPath = $targetPath + '.azw3-conversion.json'
$sourceHash = Get-FileSha256 -Path $sourcePath
$converter = Get-Command ebook-convert -ErrorAction SilentlyContinue
if ($null -eq $converter) { throw 'Calibre ebook-convert.exe is required but was not found on PATH.' }
$converterPath = [IO.Path]::GetFullPath([string]$converter.Source)
$converterVersion = [string]$converter.Version
$scriptHash = Get-FileSha256 -Path (Join-Path $scriptDir 'convert_azw3_to_epub.ps1')

if (Test-Path -LiteralPath $targetPath -PathType Leaf) {
    if (-not (Test-Path -LiteralPath $metadataPath -PathType Leaf)) {
        throw "Refusing to reuse an unregistered EPUB: $targetPath"
    }
    $existingMetadata = Read-JsonFile -Path $metadataPath
    $existingHash = Get-FileSha256 -Path $targetPath
    if ([string]$existingMetadata.source_sha256 -cne $sourceHash -or
        [string]$existingMetadata.output_sha256 -cne $existingHash) {
        throw "Existing EPUB registration does not match the requested AZW3 source: $targetPath"
    }
    Write-Host "Reusing registered AZW3 conversion: $targetPath"
    Write-Host "Source SHA256: $sourceHash"
    Write-Host "Output SHA256: $existingHash"
    return
}

if ([string]::IsNullOrWhiteSpace($CalibreConfigDir)) {
    $CalibreConfigDir = Join-Path (Join-Path $bookOutputRoot 'tmp') 'calibre-config-azw3-to-epub'
}
$configPath = [IO.Path]::GetFullPath($CalibreConfigDir)
New-Item -ItemType Directory -Force -Path $configPath | Out-Null
$tempPath = Join-Path $configPath ('converted-{0}.epub' -f ([guid]::NewGuid().ToString('N')))
$previousConfig = $env:CALIBRE_CONFIG_DIRECTORY
$env:CALIBRE_CONFIG_DIRECTORY = $configPath
try {
    & $converterPath $sourcePath $tempPath
    if ($LASTEXITCODE -ne 0) { throw "Calibre AZW3 to EPUB conversion failed with exit code $LASTEXITCODE." }
    if (-not (Test-Path -LiteralPath $tempPath -PathType Leaf)) { throw 'Calibre reported success but did not create an EPUB.' }
    Move-Item -LiteralPath $tempPath -Destination $targetPath
} finally {
    if ($null -eq $previousConfig) { Remove-Item Env:CALIBRE_CONFIG_DIRECTORY -ErrorAction SilentlyContinue }
    else { $env:CALIBRE_CONFIG_DIRECTORY = $previousConfig }
    if (Test-Path -LiteralPath $tempPath -PathType Leaf) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
}

$sourceHashAfter = Get-FileSha256 -Path $sourcePath
if ($sourceHashAfter -ne $sourceHash) {
    Remove-Item -LiteralPath $targetPath -Force -ErrorAction SilentlyContinue
    throw 'The AZW3 source changed during conversion.'
}
$outputHash = Get-FileSha256 -Path $targetPath
$metadata = [ordered]@{
    schema_version = 1
    conversion = 'azw3_to_epub'
    source_path = $sourcePath
    source_sha256 = $sourceHash
    output_path = $targetPath
    output_sha256 = $outputHash
    calibre_executable = $converterPath
    calibre_version = $converterVersion
    converter_script = [IO.Path]::GetFullPath((Join-Path $scriptDir 'convert_azw3_to_epub.ps1'))
    converter_script_sha256 = $scriptHash
    converted_at = (Get-Date).ToString('o')
}
Write-JsonAtomic -Path $metadataPath -Value $metadata
Write-Host "Converted AZW3 to EPUB: $targetPath"
Write-Host "Source SHA256: $sourceHash"
Write-Host "Output SHA256: $outputHash"
Write-Host "Registration: $metadataPath"
