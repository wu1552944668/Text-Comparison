[CmdletBinding()]
param(
    [string]$BackupRoot = '',
    [string]$BookId = '',
    [switch]$Verify,
    [switch]$IncludeFiles,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$projectRoot = Split-Path -Parent $scriptDir
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $projectRoot 'backup\completed-books'
}
$resolvedBackupRoot = [IO.Path]::GetFullPath($BackupRoot)
$manifestPath = Join-Path $resolvedBackupRoot 'manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    throw "Completed-book backup manifest is missing: $manifestPath"
}

function Get-RelativePortablePath {
    param([string]$BasePath, [string]$Path)
    return ([IO.Path]::GetRelativePath($BasePath, $Path) -replace '\\', '/')
}

function Get-TreeSnapshot {
    param([Parameter(Mandatory = $true)][string]$Root)
    $resolved = [IO.Path]::GetFullPath($Root)
    if (-not (Test-Path -LiteralPath $resolved -PathType Container)) {
        throw "Tree root is missing: $resolved"
    }
    $files = @(Get-ChildItem -LiteralPath $resolved -File -Recurse -Force | Sort-Object FullName)
    $sha = [Security.Cryptography.IncrementalHash]::CreateHash([Security.Cryptography.HashAlgorithmName]::SHA256)
    $totalBytes = [int64]0
    try {
        foreach ($file in $files) {
            $relative = Get-RelativePortablePath -BasePath $resolved -Path $file.FullName
            $fileHash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
            $line = $relative + [string][char]0 + [string]$file.Length + [string][char]0 + $fileHash + [string][char]10
            $sha.AppendData([Text.Encoding]::UTF8.GetBytes($line))
            $totalBytes += [int64]$file.Length
        }
        $digest = [Convert]::ToHexString($sha.GetHashAndReset()).ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
    return [pscustomobject]@{
        file_count = [int]$files.Count
        total_bytes = $totalBytes
        tree_sha256 = $digest
    }
}

function Get-VerificationStatus {
    param($Entry)
    $bookTree = if ($Entry.PSObject.Properties.Name -contains 'book_tree') { $Entry.book_tree } else { $null }
    $outputTree = if ($Entry.PSObject.Properties.Name -contains 'output_tree') { $Entry.output_tree } else { $null }
    $layout = if ($Entry.PSObject.Properties.Name -contains 'layout') { [string]$Entry.layout } else { '' }
    $isUnifiedOutput = $layout -eq 'unified-output'
    $bookVerified = $false
    $outputVerified = $false
    if ($bookTree -and (Test-Path -LiteralPath ([string]$Entry.backup_book_root) -PathType Container)) {
        $actual = Get-TreeSnapshot -Root ([string]$Entry.backup_book_root)
        $bookVerified = ($actual.tree_sha256 -eq [string]$bookTree.tree_sha256 -and
            $actual.file_count -eq [int]$bookTree.file_count -and
            $actual.total_bytes -eq [int64]$bookTree.total_bytes)
    }
    if ($isUnifiedOutput) {
        if ([bool]$Entry.output_available -and $bookVerified -and
            (Test-Path -LiteralPath ([string]$Entry.backup_output_dir) -PathType Container)) {
            $sameTree = [IO.Path]::GetFullPath([string]$Entry.backup_output_dir).Equals(
                [IO.Path]::GetFullPath([string]$Entry.backup_book_root),
                [StringComparison]::OrdinalIgnoreCase)
            $outputVerified = $sameTree
        }
    } else {
        if ([bool]$Entry.output_available -and $outputTree -and
            (Test-Path -LiteralPath ([string]$Entry.backup_output_dir) -PathType Container)) {
            $actual = Get-TreeSnapshot -Root ([string]$Entry.backup_output_dir)
            $outputVerified = ($actual.tree_sha256 -eq [string]$outputTree.tree_sha256 -and
                $actual.file_count -eq [int]$outputTree.file_count -and
                $actual.total_bytes -eq [int64]$outputTree.total_bytes)
        } elseif (-not [bool]$Entry.output_available) {
            $outputVerified = $true
        }
    }
    return [pscustomobject]@{
        book_verified = $bookVerified
        output_verified = $outputVerified
        verified = ($bookVerified -and $outputVerified)
    }
}

$manifest = Get-Content -Raw -LiteralPath $manifestPath -Encoding UTF8 | ConvertFrom-Json
if ([int]$manifest.schema_version -ne 1) {
    throw "Unsupported completed-book backup schema: $($manifest.schema_version)"
}
$entries = @($manifest.entries)
if ([string]::IsNullOrWhiteSpace($BookId)) {
    $rows = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $entries) {
        $verification = if ($Verify) { Get-VerificationStatus -Entry $entry } else { $null }
        $totalBytes = [int64]0
        if ($entry.book_tree) { $totalBytes += [int64]$entry.book_tree.total_bytes }
        if ($entry.output_tree) { $totalBytes += [int64]$entry.output_tree.total_bytes }
        $rows.Add([pscustomobject]@{
            book_id = [string]$entry.book_id
            completed_at = [string]$entry.completed_at
            layout = if ($entry.PSObject.Properties.Name -contains 'layout') { [string]$entry.layout } else { 'legacy-split' }
            output_available = [bool]$entry.output_available
            book_file_count = if ($entry.book_tree) { [int]$entry.book_tree.file_count } else { $null }
            output_file_count = if ($entry.output_tree) { [int]$entry.output_tree.file_count } else { $null }
            total_bytes = $totalBytes
            backup_book_root = [string]$entry.backup_book_root
            backup_output_dir = [string]$entry.backup_output_dir
            verified = if ($Verify) { [bool]$verification.verified } else { $null }
        }) | Out-Null
    }
    $result = [ordered]@{
        schema_version = [int]$manifest.schema_version
        backup_root = $resolvedBackupRoot
        manifest_path = $manifestPath
        entry_count = $entries.Count
        verification_completed = [bool]$Verify
        verified_count = if ($Verify) { @($rows | Where-Object verified).Count } else { $null }
        entries = @($rows.ToArray())
    }
    if ($Json) {
        $result | ConvertTo-Json -Depth 20
        return
    }
    Write-Host ("Completed-book backups: {0}" -f $entries.Count)
    Write-Host ("Backup root: {0}" -f $resolvedBackupRoot)
    if ($Verify) { Write-Host ("Verified: {0}/{1}" -f $result.verified_count, $entries.Count) }
    $rows | Format-Table book_id, completed_at, layout, output_available, book_file_count, output_file_count, total_bytes, verified -AutoSize
    return
}

$matches = @($entries | Where-Object { [string]$_.book_id -ceq $BookId })
if ($matches.Count -ne 1) {
    $candidates = @($entries | Where-Object { [string]$_.book_id -like ('*' + $BookId + '*') } | Select-Object -ExpandProperty book_id)
    $suffix = if ($candidates.Count) { ' Candidates: ' + ($candidates -join ', ') } else { '' }
    throw "Backup book not found or not unique: $BookId.$suffix"
}
$entry = $matches[0]
$verification = if ($Verify) { Get-VerificationStatus -Entry $entry } else { $null }
$bookFiles = @()
$outputFiles = @()
if ($IncludeFiles) {
    if (Test-Path -LiteralPath ([string]$entry.backup_book_root) -PathType Container) {
        $bookFiles = @(Get-ChildItem -LiteralPath ([string]$entry.backup_book_root) -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
            [pscustomobject]@{ relative_path = (Get-RelativePortablePath -BasePath ([string]$entry.backup_book_root) -Path $_.FullName); length = [int64]$_.Length }
        })
    }
    if ([bool]$entry.output_available -and (Test-Path -LiteralPath ([string]$entry.backup_output_dir) -PathType Container)) {
        $outputFiles = @(Get-ChildItem -LiteralPath ([string]$entry.backup_output_dir) -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
            [pscustomobject]@{ relative_path = (Get-RelativePortablePath -BasePath ([string]$entry.backup_output_dir) -Path $_.FullName); length = [int64]$_.Length }
        })
    }
}
$layout = if ($entry.PSObject.Properties.Name -contains 'layout') { [string]$entry.layout } else { 'legacy-split' }
$bookManifest = if ($layout -eq 'unified-output') {
    Join-Path ([string]$entry.backup_book_root) 'tmp\book.json'
} else {
    Join-Path ([string]$entry.backup_book_root) 'book.json'
}
$statePath = if ($layout -eq 'unified-output') {
    Join-Path ([string]$entry.backup_book_root) 'tmp\alignment\state.json'
} else {
    Join-Path ([string]$entry.backup_book_root) 'alignment\state.json'
}
$result = [ordered]@{
    book_id = [string]$entry.book_id
    completed_at = [string]$entry.completed_at
    layout = $layout
    original_project_dir = [string]$entry.original_project_dir
    original_book_root = [string]$entry.original_book_root
    original_output_dir = [string]$entry.original_output_dir
    backup_book_root = [string]$entry.backup_book_root
    backup_output_dir = [string]$entry.backup_output_dir
    output_available = [bool]$entry.output_available
    final_output_files_present = @($entry.final_output_files_present)
    book_tree = $entry.book_tree
    output_tree = $entry.output_tree
    book_manifest_path = $bookManifest
    state_path = $statePath
    verification = $verification
    book_files = if ($IncludeFiles) { @($bookFiles) } else { $null }
    output_files = if ($IncludeFiles) { @($outputFiles) } else { $null }
}
if ($Json) {
    $result | ConvertTo-Json -Depth 20
    return
}
Write-Host ("Book: {0}" -f $result.book_id)
Write-Host ("Completed: {0}" -f $result.completed_at)
Write-Host ("Book backup: {0}" -f $result.backup_book_root)
Write-Host ("State: {0}" -f $result.state_path)
Write-Host ("Output backup: {0}" -f $(if ($result.output_available) { $result.backup_output_dir } else { '<not present>' }))
if ($Verify) { Write-Host ("Verified: {0}" -f $result.verification.verified) }
if ($IncludeFiles) {
    Write-Host ''
    Write-Host 'Book files:'
    $bookFiles | Format-Table -AutoSize
    if ($outputFiles.Count) {
        Write-Host ''
        Write-Host 'Output files:'
        $outputFiles | Format-Table -AutoSize
    }
}
