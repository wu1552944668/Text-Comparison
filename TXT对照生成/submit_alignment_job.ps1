param(
    [Parameter(Mandatory = $true)][string]$AlignmentDir,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ReviewReference,
    [switch]$AllowReview
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$reviewScript = Join-Path $scriptDir 'review_alignment_job.ps1'
$commitScript = Join-Path $scriptDir 'commit_alignment_job.ps1'
$draftPath = Join-Path $resolvedAlignment 'current_semantic_review.jsonl'
$boundaryPath = Join-Path $resolvedAlignment 'current_semantic_boundary.json'
if (-not (Test-Path -LiteralPath $draftPath -PathType Leaf)) { throw "Missing semantic review draft: $draftPath" }
if (-not (Test-Path -LiteralPath $boundaryPath -PathType Leaf)) { throw "Missing boundary review draft: $boundaryPath" }

$draftHash = Get-FileSha256 -Path $draftPath
$boundaryHash = Get-FileSha256 -Path $boundaryPath
$reviewArgs = @{
    AlignmentDir = $resolvedAlignment
    Approve = $true
    ReviewedDraftSha256 = $draftHash
    ReviewedBoundarySha256 = $boundaryHash
    ReviewReference = $ReviewReference
}
if ($AllowReview) { $reviewArgs.AllowReview = $true }
& $reviewScript @reviewArgs

$commitArgs = @{ AlignmentDir = $resolvedAlignment }
if ($AllowReview) { $commitArgs.AllowReview = $true }
& $commitScript @commitArgs
