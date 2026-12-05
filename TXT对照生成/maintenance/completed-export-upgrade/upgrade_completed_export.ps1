[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [string]$JoinText = ' ',
    [switch]$Apply
)
$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$projectRoot = Split-Path -Parent $scriptDir
. (Join-Path $scriptDir 'alignment_common.ps1')
$alignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $alignment 'state.json'
$bookPath = Join-Path (Split-Path -Parent $alignment) 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
if (-not [bool]$state.completed -or $state.current_job_id) { throw 'This entry requires a completed book without a current job.' }
if ($ApprovalReference.Trim().Length -eq 0 -or $Reason.Trim().Length -eq 0) { throw 'ApprovalReference and Reason must describe the user-approved export upgrade.' }
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $alignment -or
    [string]$book.run_id -ne [string]$state.run_id -or
    [string]$book.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'Book manifest does not match the completed alignment.' }
foreach ($side in @('jp_input', 'cn_input')) {
    if ((Get-FileSha256 -Path ([string]$book.$side.copied_path)) -ne [string]$book.$side.sha256) { throw "Frozen source changed: $side" }
}
# This checks historical merge hashes and active batches without trusting the new toolchain.
$ready = Assert-AlignmentMergeReady -AlignmentDir $alignment -State $state
$outputDir = [IO.Path]::GetFullPath([string]$book.final_output_dir)
$snapshot = [ordered]@{}
$batchSnapshot = [ordered]@{}
foreach ($file in @(Get-ChildItem -LiteralPath $alignment -File -Recurse | Where-Object {
    [IO.Path]::GetRelativePath($alignment, $_.FullName) -notmatch '^revisions[\\/]'
})) { $snapshot[$file.FullName] = Get-FileSha256 -Path $file.FullName }
$snapshot[$bookPath] = Get-FileSha256 -Path $bookPath
$snapshot[[string]$state.blocks_path] = Get-FileSha256 -Path $state.blocks_path
$snapshot[[string]$state.config_path] = Get-FileSha256 -Path $state.config_path
foreach ($side in @('jp_input','cn_input')) { $snapshot[[string]$book.$side.copied_path] = Get-FileSha256 -Path ([string]$book.$side.copied_path) }
foreach ($path in @(Get-AlignmentExportArtifactPaths -AlignmentDir $alignment)) {
    if (Test-Path -LiteralPath $path -PathType Leaf) { $snapshot[$path] = Get-FileSha256 -Path $path }
}
foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $alignment 'batches') -File)) { $batchSnapshot[$file.FullName] = Get-FileSha256 -Path $file.FullName }
$newToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
$preflightRoot = Join-Path (Join-Path $projectRoot '_tmp') ('completed-export-preflight-' + [guid]::NewGuid().ToString('N'))
$shadow = Join-Path $preflightRoot 'alignment'
try {
    New-Item -ItemType Directory -Force -Path $shadow | Out-Null
    foreach ($item in @(Get-ChildItem -LiteralPath $alignment -Force | Where-Object { $_.Name -ne 'revisions' -and $_.Name -ne 'output' })) {
        Copy-Item -LiteralPath $item.FullName -Destination (Join-Path $shadow $item.Name) -Recurse
    }
    $shadowState = $state | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $shadowState.toolchain = $newToolchain
    Write-JsonAtomic -Path (Join-Path $shadow 'state.json') -Value $shadowState
    $shadowBook = $book | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $shadowBook.alignment_dir = $shadow
    $shadowBook.final_output_dir = Join-Path $preflightRoot 'delivery'
    Write-JsonAtomic -Path (Join-Path $preflightRoot 'book.json') -Value $shadowBook
    & (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $shadow
    & (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $shadow -JoinText $JoinText
    $shadowReady = Assert-AlignmentMergeReady -AlignmentDir $shadow -State $shadowState
    if ($shadowReady.MergedHash -ne $ready.MergedHash) { throw 'Preflight changed the completed mapping; export upgrade is refused.' }
    foreach ($path in $snapshot.Keys) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-FileSha256 -Path $path) -ne $snapshot[$path]) { throw "Formal file changed during preflight: $path" }
    }
    foreach ($entry in $newToolchain) { if ((Get-FileSha256 -Path $entry.path) -ne [string]$entry.sha256) { throw 'Shared toolchain changed during completed export preflight.' } }
    Write-Host "Completed export upgrade preflight passed: $($book.book_id)"
    Write-Host "Delivery: $(Join-Path $outputDir ([string]$book.book_id + '_aligned.txt'))"
    Write-Host 'Completed state, paragraph counts, cursors, and all batch files will be preserved.'
    if (-not $Apply) { Write-Host 'No formal files changed. Use the same parameters with -Apply to publish.'; return }
    $revision = Join-Path (Join-Path $alignment 'revisions') ('completed-export-upgrade-' + (Get-Date).ToString('yyyyMMdd-HHmmss-fff'))
    New-Item -ItemType Directory -Force -Path $revision | Out-Null
    Copy-Item -LiteralPath $statePath -Destination (Join-Path $revision 'state.before.json')
    Copy-Item -LiteralPath $bookPath -Destination (Join-Path $revision 'book.before.json')
    Copy-Item -LiteralPath (Join-Path $alignment 'activity.jsonl') -Destination (Join-Path $revision 'activity.before.jsonl')
    foreach ($name in @('alignment.jsonl','merge-report.json')) {
        Copy-Item -LiteralPath (Join-Path $alignment ('merged\' + $name)) -Destination (Join-Path $revision ('merged-before-' + $name))
    }
    $manifest = [ordered]@{
        action='completed_export_upgrade'; phase='prepared'; book_id=$book.book_id; run_id=$state.run_id
        reason=$Reason.Trim(); approval_reference=$ApprovalReference.Trim(); join_text=$JoinText
        previous_toolchain=@($state.toolchain); current_toolchain=$newToolchain
        state_before_sha256=$snapshot[$statePath]; book_before_sha256=$snapshot[$bookPath]
        preserved_batch_files=$batchSnapshot; maintenance_script_sha256=Get-FileSha256 -Path $MyInvocation.MyCommand.Path
    }
    $manifestPath = Join-Path $revision 'completed-export-upgrade.json'
    Write-JsonAtomic -Path $manifestPath -Value $manifest
    try {
        $upgraded = $state | ConvertTo-Json -Depth 30 | ConvertFrom-Json
        $upgraded.toolchain = $newToolchain
        $upgraded.updated_at = (Get-Date).ToString('o')
        Write-JsonAtomic -Path $statePath -Value $upgraded
        & (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $alignment
        & (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $alignment -JoinText $JoinText
        $after = Read-JsonFile -Path $statePath
        foreach ($property in @('completed','current_job_id','jp_next_index','cn_next_index','jp_start_index','cn_start_index','jp_end_index','cn_end_index','batch_number','job_number')) {
            if ([string]$after.$property -cne [string]$state.$property) { throw "Completed export upgrade changed state field: $property" }
        }
        foreach ($path in $batchSnapshot.Keys) { if ((Get-FileSha256 -Path $path) -ne $batchSnapshot[$path]) { throw "Batch changed during export upgrade: $path" } }
        $manifest.phase = 'complete'
        $manifest['state_after_sha256'] = Get-FileSha256 -Path $statePath
        Write-JsonAtomic -Path $manifestPath -Value $manifest
        Write-ActivityEvent -AlignmentDir $alignment -Event 'completed_export_upgraded' -Data ([ordered]@{
            run_id=$state.run_id; revision_dir=$revision; approval_reference=$ApprovalReference.Trim(); manifest_sha256=Get-FileSha256 -Path $manifestPath
        })
        Write-ProgressSnapshot -AlignmentDir $alignment -Status 'export_complete' -Message 'Completed delivery upgraded; all batches and cursors preserved.'
    } catch {
        $failure = $_
        Copy-Item -LiteralPath (Join-Path $revision 'state.before.json') -Destination $statePath -Force
        foreach ($name in @('alignment.jsonl','merge-report.json')) {
            Copy-Item -LiteralPath (Join-Path $revision ('merged-before-' + $name)) -Destination (Join-Path $alignment ('merged\' + $name)) -Force
        }
        Write-ActivityEvent -AlignmentDir $alignment -Event 'merge_completed' -Data ([ordered]@{
            run_id=$state.run_id; merged_sha256=$ready.MergedHash; report_sha256=$ready.ReportHash
            reason='Completed export upgrade failed; restored the verified pre-upgrade merge.'
        })
        $manifest.phase = 'failed'
        $manifest['error'] = $failure.Exception.Message
        Write-JsonAtomic -Path $manifestPath -Value $manifest
        Write-ActivityEvent -AlignmentDir $alignment -Event 'completed_export_upgrade_failed' -Data ([ordered]@{ run_id=$state.run_id; revision_dir=$revision; error=$failure.Exception.Message })
        throw $failure
    }
    Write-Host "Completed export upgrade archive: $revision"
} finally {
    if (Test-Path -LiteralPath $preflightRoot -PathType Container) { Remove-Item -LiteralPath $preflightRoot -Recurse -Force }
}
