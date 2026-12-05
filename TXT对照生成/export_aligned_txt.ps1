param([string]$AlignmentDir = '.\alignment', [string]$OutputDir = '', [switch]$AllowReview, [string]$JoinText = ' ')
$ErrorActionPreference = 'Stop'
$scriptDir = $PSScriptRoot
. (Join-Path $scriptDir 'alignment_common.ps1')
$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
$stateHash = Get-FileSha256 -Path $statePath
$ready = Assert-AlignmentMergeReady -AlignmentDir $resolvedAlignment -State $state -AllowReview:$AllowReview
$blocks = Get-BlocksData -BlocksPath $state.blocks_path
$requestedOutput = if ([string]::IsNullOrWhiteSpace($OutputDir)) { '' } else { Resolve-AlignmentPath -ScriptDir $scriptDir -Path $OutputDir }
$layout = Get-AlignmentExportLayout -AlignmentDir $resolvedAlignment -OutputDir $requestedOutput
New-Item -ItemType Directory -Force -Path $layout.ProcessDir | Out-Null
$lock = [IO.File]::Open((Join-Path $layout.ProcessDir '.export.lock'), [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
$stage = Join-Path $layout.ProcessDir ('staging-' + [guid]::NewGuid().ToString('N'))
$writers = New-Object System.Collections.Generic.List[object]
try {
    New-Item -ItemType Directory -Path $stage | Out-Null
    $encoding = [Text.UTF8Encoding]::new($false)
    $tsv = [IO.StreamWriter]::new((Join-Path $stage 'aligned.tsv'), $false, $encoding); $writers.Add($tsv)
    $pairs = [IO.StreamWriter]::new((Join-Path $stage 'pairs.txt'), $false, $encoding); $writers.Add($pairs)
    $cn = [IO.StreamWriter]::new((Join-Path $stage 'aligned_cn.txt'), $false, $encoding); $writers.Add($cn)
    $written = 0
    try {
        $tsv.WriteLine("JP`tCN")
        foreach ($record in $ready.Records) {
            if ($record.disposition -in @('drop_non_body', 'omit_user_approved')) { continue }
            $jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.jp_start -EndId $record.jp_end -ExpectedLang 'JP')
            $cnRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
            $jpText = (@($jpRows | ForEach-Object { ([string]$_.Content) -replace "`t", ' ' }) -join $JoinText)
            $cnText = (@($cnRows | ForEach-Object { ([string]$_.Content) -replace "`t", ' ' }) -join $JoinText)
            $tsv.WriteLine($jpText + "`t" + $cnText)
            $pairs.WriteLine($jpText); $pairs.WriteLine($cnText); $pairs.WriteLine()
            $cn.WriteLine($cnText)
            $written++
        }
    } finally { foreach ($writer in $writers) { $writer.Dispose() }; $writers.Clear() }
    if ($written -eq 0) { throw 'No exportable mappings remain; formal delivery was not changed.' }
    Copy-Item -LiteralPath $ready.ReportPath -Destination (Join-Path $stage 'merge-report.json')
    $rechecked = Assert-AlignmentMergeReady -AlignmentDir $resolvedAlignment -State (Read-JsonFile -Path $statePath) -AllowReview:$AllowReview
    Assert-AlignmentToolchainUnchanged -State (Read-JsonFile -Path $statePath)
    if ((Get-FileSha256 -Path $statePath) -ne $stateHash -or $rechecked.MergedHash -ne $ready.MergedHash -or $rechecked.ReportHash -ne $ready.ReportHash) { throw 'Alignment changed during export generation; delivery was not changed.' }
    if ($AllowReview) {
        $diagnostic = Join-Path $layout.ProcessDir ('diagnostic-' + [guid]::NewGuid().ToString('N'))
        Move-Item -LiteralPath $stage -Destination $diagnostic
        Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'diagnostic_export_completed' -Data ([ordered]@{ run_id=$state.run_id; diagnostic_dir=$diagnostic; mappings_exported=$written })
        Write-Host "Diagnostic export: $diagnostic"
        return
    }
    $files = @(
        [pscustomobject]@{ source=Join-Path $stage 'aligned.tsv'; target=$layout.TsvPath },
        [pscustomobject]@{ source=Join-Path $stage 'pairs.txt'; target=$layout.PairsPath },
        [pscustomobject]@{ source=Join-Path $stage 'aligned_cn.txt'; target=$layout.CnPath },
        [pscustomobject]@{ source=Join-Path $stage 'merge-report.json'; target=$layout.ReportPath }
    )
    foreach ($file in $files) { $file | Add-Member -NotePropertyName sha256 -NotePropertyValue (Get-FileSha256 -Path $file.source) }
    $legacy = @('aligned_pairs.txt', 'aligned.tsv', 'aligned_cn.txt', 'merge-report.json' | ForEach-Object { Join-Path $layout.OutputDir $_ })
    $publication = Publish-AlignmentExportFiles -OutputDir $layout.OutputDir -Files $files -RetirePaths $legacy
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'export_completed' -Data ([ordered]@{
        run_id=$state.run_id; mappings_exported=$written; allow_review=$false
        merged_sha256=$ready.MergedHash; source_merge_report_sha256=$ready.ReportHash
        aligned_tsv=$layout.TsvPath; aligned_tsv_sha256=Get-FileSha256 -Path $layout.TsvPath
        aligned_pairs_txt=$layout.PairsPath; aligned_pairs_sha256=Get-FileSha256 -Path $layout.PairsPath
        aligned_cn_txt=$layout.CnPath; aligned_cn_sha256=Get-FileSha256 -Path $layout.CnPath
        merge_report=$layout.ReportPath; merge_report_sha256=Get-FileSha256 -Path $layout.ReportPath
        publication_manifest=$publication; publication_sha256=Get-FileSha256 -Path $publication
    })
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'export_complete' -Message "Exported $written aligned mappings with verified publication."
    Write-Host "Exported $written aligned mapping(s)."
    Write-Host "Alternating TXT: $($layout.PairsPath)"
    Write-Host "Process exports: $($layout.ProcessDir)"
} finally {
    foreach ($writer in $writers) { $writer.Dispose() }
    if (Test-Path -LiteralPath $stage -PathType Container) { Remove-Item -LiteralPath $stage -Recurse -Force }
    $lock.Dispose()
}
