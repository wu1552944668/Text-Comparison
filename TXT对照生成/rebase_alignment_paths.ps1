[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$AlignmentDir,
    [string]$ProjectRoot = '',
    [switch]$AllowRecordedMismatches,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-BookPathMap {
    param(
        [Parameter(Mandatory = $true)][string]$BookRoot,
        [Parameter(Mandatory = $true)][string]$ProjectRoot,
        [Parameter(Mandatory = $true)][string]$AlignmentDir,
        [Parameter(Mandatory = $true)][string]$PipelineRoot
    )
    $bookId = Split-Path -Leaf $BookRoot
    $alignmentRelativePath = [IO.Path]::GetRelativePath($BookRoot, $AlignmentDir)
    $alignmentParts = @($alignmentRelativePath -split '[\\/]')
    if ($alignmentParts.Count -eq 2 -and $alignmentParts[1] -ceq 'alignment') {
        $layoutPrefix = $alignmentParts[0]
    } elseif ($alignmentParts.Count -eq 1 -and $alignmentParts[0] -ceq 'alignment') {
        $layoutPrefix = ''
    } else {
        throw "Unsupported alignment layout under book root '$BookRoot': $alignmentRelativePath"
    }
    $layoutRoot = if ([string]::IsNullOrWhiteSpace($layoutPrefix)) { $BookRoot } else { Join-Path $BookRoot $layoutPrefix }
    $outputRoot = Join-Path $ProjectRoot 'output'
    return [ordered]@{
        book_root = $BookRoot
        input_dir = Join-Path $layoutRoot 'input'
        working_dir = Join-Path $layoutRoot 'working'
        blocks_path = Join-Path (Join-Path $layoutRoot 'working') 'blocks.tsv'
        alignment_dir = $AlignmentDir
        final_output_dir = Join-Path $outputRoot $bookId
        config_path = Join-Path $PipelineRoot 'alignment_config.json'
        pipeline_root = $PipelineRoot
    }
}

function Get-PathValue {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Property
    )
    if ($Object.PSObject.Properties.Name -notcontains $Property) { return $null }
    return [string]$Object.PSObject.Properties[$Property].Value
}

function Set-PathValue {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Property,
        [AllowEmptyString()][string]$Value
    )
    if ($Object.PSObject.Properties.Name -contains $Property) {
        $Object.$Property = $Value
    } else {
        $Object | Add-Member -MemberType NoteProperty -Name $Property -Value $Value
    }
}

function Get-PathSnapshot {
    param([Parameter(Mandatory = $true)][string[]]$Paths)
    $snapshot = [ordered]@{}
    foreach ($path in @($Paths | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            $snapshot[[IO.Path]::GetFullPath($path)] = Get-FileSha256 -Path $path
        }
    }
    return $snapshot
}

function Assert-PathSnapshot {
    param([Parameter(Mandatory = $true)]$Snapshot)
    foreach ($path in $Snapshot.Keys) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileSha256 -Path $path) -ne [string]$Snapshot[$path]) {
            throw "A formal file changed during path-rebase preparation: $path"
        }
    }
}

function Assert-Hash {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Expected,
        [Parameter(Mandatory = $true)][string]$Label,
        [switch]$AllowMismatch
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        if ($AllowMismatch) {
            $script:pathWarnings.Add("$Label is missing at the current workspace path: $Path") | Out-Null
            return
        }
        throw "$Label is missing at the current workspace path: $Path"
    }
    $actual = Get-FileSha256 -Path $Path
    if ($actual -ne $Expected.ToLowerInvariant()) {
        if ($AllowMismatch) {
            $script:pathWarnings.Add("$Label hash differs at $Path (recorded $Expected, current $actual)") | Out-Null
            return
        }
        throw "$Label hash mismatch after path rebase: $Path"
    }
}

function Copy-ArchiveFile {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Destination,
        [Parameter(Mandatory = $true)]$Manifest
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $parent = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    Copy-Item -LiteralPath $Path -Destination $Destination
    $Manifest.Add([ordered]@{
        path = [IO.Path]::GetFullPath($Path)
        archived_path = [IO.Path]::GetFullPath($Destination)
        sha256 = Get-FileSha256 -Path $Path
    }) | Out-Null
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$alignmentName = Split-Path -Leaf $resolvedAlignment
if ($alignmentName -cne 'alignment') { throw "AlignmentDir must point to a book's alignment directory: $resolvedAlignment" }
$alignmentParent = Split-Path -Parent $resolvedAlignment
$bookRoot = if ((Split-Path -Leaf $alignmentParent) -ceq 'tmp') {
    Split-Path -Parent $alignmentParent
} else {
    $alignmentParent
}
$layoutRoot = if ((Split-Path -Leaf $alignmentParent) -ceq 'tmp') { $alignmentParent } else { $bookRoot }
$bookPath = Join-Path $layoutRoot 'book.json'
$statePath = Join-Path $resolvedAlignment 'state.json'
if (-not (Test-Path -LiteralPath $bookPath -PathType Leaf)) { throw "Missing book manifest: $bookPath" }
if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { throw "Missing alignment state: $statePath" }

$actualProjectRoot = if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
    Split-Path -Parent $scriptDir
} else {
    Resolve-AlignmentPath -ScriptDir $scriptDir -Path $ProjectRoot
}
$actualPipelineRoot = $scriptDir
$bookMap = Get-BookPathMap -BookRoot $bookRoot -ProjectRoot $actualProjectRoot `
    -AlignmentDir $resolvedAlignment -PipelineRoot $actualPipelineRoot
$book = Read-JsonFile -Path $bookPath
$state = Read-JsonFile -Path $statePath

if ([string]$book.book_id -ne (Split-Path -Leaf $bookRoot)) { throw 'book.json book_id does not match the alignment directory.' }
if ([string]$state.run_id -ne [string]$book.run_id) { throw 'book.json and state.json run_id values do not match.' }

$newBook = $book | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$newState = $state | ConvertTo-Json -Depth 30 | ConvertFrom-Json
$pathWarnings = New-Object System.Collections.Generic.List[string]
$pathChanges = New-Object System.Collections.Generic.List[object]

function Register-PathChange {
    param(
        [Parameter(Mandatory = $true)][string]$Scope,
        [Parameter(Mandatory = $true)][string]$Property,
        [AllowEmptyString()][string]$OldPath,
        [AllowEmptyString()][string]$NewPath
    )
    if ([string]$OldPath -ne [string]$NewPath) {
        $pathChanges.Add([ordered]@{ scope = $Scope; property = $Property; old_path = $OldPath; new_path = $NewPath }) | Out-Null
    }
}

foreach ($property in @('book_root', 'input_dir', 'working_dir', 'blocks_path', 'alignment_dir', 'final_output_dir')) {
    $old = Get-PathValue -Object $book -Property $property
    $new = [string]$bookMap[$property]
    Set-PathValue -Object $newBook -Property $property -Value $new
    Register-PathChange -Scope 'book' -Property $property -OldPath $old -NewPath $new
}

foreach ($side in @('jp_input', 'cn_input')) {
    $oldInput = $book.$side
    $newInput = $newBook.$side
    $recordedBookRoot = [IO.Path]::GetFullPath([string]$book.book_root).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $recordedBookRootPrefix = $recordedBookRoot + [IO.Path]::DirectorySeparatorChar
    foreach ($property in @('copied_path', 'source_path')) {
        $old = [string]$oldInput.$property
        $fullOld = [IO.Path]::GetFullPath($old)
        if ($fullOld.StartsWith($recordedBookRootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
            $relative = [IO.Path]::GetRelativePath($recordedBookRoot, $fullOld)
            $new = Join-Path ([string]$bookMap.book_root) $relative
        } else {
            $targetParent = if ($property -eq 'copied_path') { [string]$bookMap.input_dir } else { Join-Path ([string]$bookMap.final_output_dir) 'tmp\source' }
            $new = Join-Path $targetParent ([IO.Path]::GetFileName($old))
        }
        if ($property -eq 'source_path') {
            $expectedSourceHash = [string]$oldInput.sha256
            $sourceAvailable = Test-Path -LiteralPath $new -PathType Leaf
            if ($sourceAvailable) {
                $sourceAvailable = (Get-FileSha256 -Path $new) -eq $expectedSourceHash.ToLowerInvariant()
            }
            if (-not $sourceAvailable) {
                $copiedFallback = [string]$newInput.copied_path
                if ((Test-Path -LiteralPath $copiedFallback -PathType Leaf) -and
                    (Get-FileSha256 -Path $copiedFallback) -eq $expectedSourceHash.ToLowerInvariant()) {
                    $new = $copiedFallback
                }
            }
        }
        Set-PathValue -Object $newInput -Property $property -Value ([IO.Path]::GetFullPath($new))
        Register-PathChange -Scope $side -Property $property -OldPath $old -NewPath ([IO.Path]::GetFullPath($new))
    }
}

$newState.blocks_path = [string]$bookMap.blocks_path
$newState.config_path = [string]$bookMap.config_path
$newState.current_job_path = if ($state.current_job_id) { Join-Path $resolvedAlignment 'current_job.json' } else { $null }
Register-PathChange -Scope 'state' -Property 'blocks_path' -OldPath ([string]$state.blocks_path) -NewPath ([string]$newState.blocks_path)
Register-PathChange -Scope 'state' -Property 'config_path' -OldPath ([string]$state.config_path) -NewPath ([string]$newState.config_path)
Register-PathChange -Scope 'state' -Property 'current_job_path' -OldPath ([string]$state.current_job_path) -NewPath ([string]$newState.current_job_path)

$newToolchain = @($newState.toolchain | ForEach-Object {
    $entry = $_
    $old = [string]$entry.path
    $new = Join-Path ([string]$bookMap.pipeline_root) ([IO.Path]::GetFileName($old))
    $entry.path = [IO.Path]::GetFullPath($new)
    Register-PathChange -Scope 'state.toolchain' -Property ([string]$entry.name) -OldPath $old -NewPath ([string]$entry.path)
    $entry
})
$newState.toolchain = $newToolchain

Assert-Hash -Path ([string]$newState.blocks_path) -Expected ([string]$state.blocks_sha256) -Label 'blocks.tsv'
Assert-Hash -Path ([string]$newState.config_path) -Expected ([string]$state.config_sha256) -Label 'alignment_config.json'
Assert-Hash -Path ([string]$newState.blocks_path) -Expected ([string]$book.blocks_sha256) -Label 'book.json blocks.tsv'
foreach ($entry in @($newState.toolchain)) {
    Assert-Hash -Path ([string]$entry.path) -Expected ([string]$entry.sha256) `
        -Label ("Toolchain file {0}" -f $entry.name) -AllowMismatch
}
foreach ($side in @('jp_input', 'cn_input')) {
    Assert-Hash -Path ([string]$newBook.$side.copied_path) -Expected ([string]$book.$side.sha256) -Label ("$side copied input")
    Assert-Hash -Path ([string]$newBook.$side.source_path) -Expected ([string]$book.$side.sha256) `
        -Label ("$side converted source") -AllowMismatch
}

$snapshotPaths = @(
    $bookPath, $statePath,
    (Join-Path $resolvedAlignment 'current_job.json'),
    (Join-Path $resolvedAlignment 'current_result_plan.jsonl'),
    (Join-Path $resolvedAlignment 'current_result_plan.expansion.json'),
    (Join-Path $resolvedAlignment 'current_result.jsonl'),
    (Join-Path $resolvedAlignment 'current_candidate_draft.json'),
    (Join-Path $resolvedAlignment 'current_candidate_result.jsonl'),
    (Join-Path $resolvedAlignment 'current_semantic_review.jsonl'),
    (Join-Path $resolvedAlignment 'current_semantic_boundary.json'),
    (Join-Path $resolvedAlignment 'current_semantic_approval.json')
)
$snapshot = Get-PathSnapshot -Paths $snapshotPaths
$plan = [ordered]@{
    schema_version = 1
    action = 'alignment_path_rebase'
    created_at = (Get-Date).ToString('o')
    book_id = [string]$book.book_id
    alignment_dir = $resolvedAlignment
    old_project_dir = [string]$book.project_dir
    new_project_dir = $actualProjectRoot
    current_job_id = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
    path_changes = @($pathChanges.ToArray())
    warnings = @($pathWarnings.ToArray())
    formal_files_unchanged = $true
}

if (-not $Apply) {
    Write-Host ("Path rebase dry-run passed for: {0}" -f $book.book_id)
    Write-Host ("Current project root: {0}" -f $actualProjectRoot)
    Write-Host ("Path changes: {0}" -f $pathChanges.Count)
    if ($state.current_job_id) { Write-Host ("Current job preserved: {0}" -f $state.current_job_id) }
    if ($pathWarnings.Count -gt 0) {
        Write-Host 'Recorded mismatches requiring explicit approval:'
        foreach ($warning in $pathWarnings) { Write-Host ("- {0}" -f $warning) }
    }
    foreach ($change in $pathChanges) {
        Write-Host ("- {0}.{1}: {2} -> {3}" -f $change.scope, $change.property, $change.old_path, $change.new_path)
    }
    return
}

if ($pathWarnings.Count -gt 0 -and -not $AllowRecordedMismatches) {
    throw 'Path rebase found recorded source/toolchain mismatches. Re-run with -AllowRecordedMismatches only after reviewing the warnings.'
}

Assert-PathSnapshot -Snapshot $snapshot
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("path-rebase-$stamp")
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$archived = New-Object System.Collections.Generic.List[object]
Copy-ArchiveFile -Path $bookPath -Destination (Join-Path $revisionDir 'book.before.json') -Manifest $archived
Copy-ArchiveFile -Path $statePath -Destination (Join-Path $revisionDir 'state.before.json') -Manifest $archived
foreach ($path in @($snapshot.Keys | Where-Object { $_ -notin @($bookPath, $statePath) })) {
    $relative = [IO.Path]::GetRelativePath($resolvedAlignment, $path)
    Copy-ArchiveFile -Path $path -Destination (Join-Path $revisionDir ('active-before\' + $relative)) -Manifest $archived
}

Assert-PathSnapshot -Snapshot $snapshot
Write-JsonAtomic -Path $bookPath -Value $newBook
Write-JsonAtomic -Path $statePath -Value $newState
$plan.revision_dir = $revisionDir
$plan.archived_files = @($archived.ToArray())
$plan.book_after_sha256 = Get-FileSha256 -Path $bookPath
$plan.state_after_sha256 = Get-FileSha256 -Path $statePath
$plan.formal_files_unchanged = $true
$planPath = Join-Path $revisionDir 'path-rebase.json'
Write-JsonAtomic -Path $planPath -Value $plan
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'alignment_paths_rebased' -Data ([ordered]@{
    run_id = [string]$state.run_id
    book_id = [string]$book.book_id
    revision_dir = $revisionDir
    old_project_dir = [string]$book.project_dir
    new_project_dir = $actualProjectRoot
    current_job_id = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
    path_change_count = $pathChanges.Count
    manifest_sha256 = Get-FileSha256 -Path $planPath
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'alignment_paths_rebased' -Message ("Rebased frozen paths to {0}." -f $actualProjectRoot)

$bookAfter = Read-JsonFile -Path $bookPath
$stateAfter = Read-JsonFile -Path $statePath
if ([string]$stateAfter.blocks_path -ne [string]$newState.blocks_path -or
    [string]$stateAfter.config_path -ne [string]$newState.config_path -or
    [string]$bookAfter.alignment_dir -ne [string]$newBook.alignment_dir) {
    throw 'Path rebase verification failed: updated path metadata does not match the prepared plan.'
}
Write-Host ("Path rebase applied for: {0}" -f $book.book_id)
Write-Host ("Revision archive: {0}" -f $revisionDir)
