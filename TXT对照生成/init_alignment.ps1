param(
    [string]$BlocksPath = ".\working\blocks.tsv",
    [string]$AlignmentDir = ".\alignment",
    [string]$ConfigPath = ".\alignment_config.json",
    [int]$JpStartIndex = 1,
    [int]$CnStartIndex = 1,
    [int]$JpEndIndex = 0,
    [int]$CnEndIndex = 0
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir "alignment_common.ps1")

$resolvedBlocks = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $BlocksPath
$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$resolvedConfig = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $ConfigPath
$statePath = Join-Path $resolvedAlignment "state.json"

if (Test-Path -LiteralPath $statePath) {
    throw "Alignment state already exists: $statePath"
}

$blocks = Get-BlocksData -BlocksPath $resolvedBlocks
$config = Read-JsonFile -Path $resolvedConfig
$jpLimit = if ($JpEndIndex -gt 0) { $JpEndIndex } else { $blocks.JP.Count }
$cnLimit = if ($CnEndIndex -gt 0) { $CnEndIndex } else { $blocks.CN.Count }

if ($JpStartIndex -lt 1 -or $JpStartIndex -gt $jpLimit -or $jpLimit -gt $blocks.JP.Count) {
    throw "Invalid JP range: $JpStartIndex .. $jpLimit"
}
if ($CnStartIndex -lt 1 -or $CnStartIndex -gt $cnLimit -or $cnLimit -gt $blocks.CN.Count) {
    throw "Invalid CN range: $CnStartIndex .. $cnLimit"
}

foreach ($name in @('jobs', 'results', 'validated', 'batches', 'merged', 'output')) {
    New-Item -ItemType Directory -Force -Path (Join-Path $resolvedAlignment $name) | Out-Null
}

$state = [ordered]@{
    schema_version = 1
    run_id = ([guid]::NewGuid().ToString())
    blocks_path = $resolvedBlocks
    blocks_sha256 = Get-FileSha256 -Path $resolvedBlocks
    config_path = $resolvedConfig
    config_sha256 = Get-FileSha256 -Path $resolvedConfig
    toolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
    jp_source = $blocks.JP[0].Source
    cn_source = $blocks.CN[0].Source
    jp_start_index = $JpStartIndex
    cn_start_index = $CnStartIndex
    jp_end_index = $jpLimit
    cn_end_index = $cnLimit
    jp_next_index = $JpStartIndex
    cn_next_index = $CnStartIndex
    job_number = 1
    batch_number = 1
    batch_start_jp_index = $JpStartIndex
    batch_start_cn_index = $CnStartIndex
    batch_jobs = 0
    batch_jp_paragraphs = 0
    batch_input_characters = 0
    current_job_id = $null
    current_job_path = $null
    completed = $false
    created_at = (Get-Date).ToString('o')
    updated_at = (Get-Date).ToString('o')
}

Write-JsonAtomic -Path $statePath -Value $state
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'alignment_initialized' -Data ([ordered]@{
    run_id = $state.run_id
    blocks_sha256 = $state.blocks_sha256
    config_sha256 = $state.config_sha256
    jp_start_index = $JpStartIndex
    jp_end_index = $jpLimit
    cn_start_index = $CnStartIndex
    cn_end_index = $cnLimit
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'initialized' -Message 'Alignment state created; ready for the first job.'
Write-Host ("Initialized alignment state: {0}" -f $statePath)
Write-Host ("JP range: {0} .. {1}" -f $JpStartIndex, $jpLimit)
Write-Host ("CN range: {0} .. {1}" -f $CnStartIndex, $cnLimit)
