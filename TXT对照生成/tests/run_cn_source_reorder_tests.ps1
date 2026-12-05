$ErrorActionPreference = 'Stop'
$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptDir = Split-Path -Parent $testDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Assert-True {
    param([Parameter(Mandatory = $true)][bool]$Condition, [Parameter(Mandatory = $true)][string]$Message)
    if (-not $Condition) { throw "CN reorder self-test failed: $Message" }
}

function New-SourceEpubFixture {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string[]]$Paragraphs)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        $entry = $zip.CreateEntry('OEBPS/Text/Section.xhtml')
        $stream = $entry.Open()
        try {
            $writer = [IO.StreamWriter]::new($stream, [Text.UTF8Encoding]::new($false))
            try {
                $html = '<html xmlns="http://www.w3.org/1999/xhtml"><body>' + (($Paragraphs | ForEach-Object { '<p>' + [System.Security.SecurityElement]::Escape($_) + '</p>' }) -join '') + '</body></html>'
                $writer.Write($html)
            } finally { $writer.Dispose() }
        } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
}

$projectRoot = Split-Path -Parent $scriptDir
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$testRoot = Join-Path (Join-Path $projectRoot '_tmp') ("cn-source-reorder-selftest-$stamp")
$inputRoot = Join-Path $testRoot 'input'
$outputRoot = Join-Path $testRoot 'output'
New-Item -ItemType Directory -Force -Path $inputRoot | Out-Null
$jpPath = Join-Path $inputRoot 'fixture_jp.txt'
$cnPath = Join-Path $inputRoot 'fixture_cn.txt'
$cnParas = @('第一段甲。', '第二段乙。', '第三段丙。', '第四段丁。', '第五段戊。')
[IO.File]::WriteAllText($jpPath, "統一暦一九二八年。`r`nレルゲン大佐。`r`n", [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText($cnPath, (($cnParas -join "`r`n`r`n") + "`r`n"), [Text.UTF8Encoding]::new($false))

& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'source-reorder-test' -JpTxt $jpPath -CnTxt $cnPath -OutputDir $outputRoot
$bookRoot = Join-Path $outputRoot 'source-reorder-test'
$bookPath = Join-Path $bookRoot 'tmp\book.json'
$book = Read-JsonFile -Path $bookPath
$alignmentDir = [string]$book.alignment_dir
$blocksPath = [string]$book.blocks_path
$statePath = Join-Path $alignmentDir 'state.json'
$originalRows = @(Get-BlocksData -BlocksPath $blocksPath).CN
Assert-True ($originalRows.Count -eq $cnParas.Count) 'Fixture book should have five CN paragraphs.'
$ids = @($originalRows | ForEach-Object { [string]$_.ID })
$entryPath = 'OEBPS/Text/Section.xhtml'
$epubPath = Join-Path $bookRoot 'source-evidence.epub'
New-SourceEpubFixture -Path $epubPath -Paragraphs $cnParas
$epubHash = Get-FileSha256 -Path $epubPath
$copiedPath = [string]$book.cn_input.copied_path
$sourcePath = [string]$book.cn_input.source_path
$initialHashes = @{
    copied = Get-FileSha256 -Path $copiedPath
    source = Get-FileSha256 -Path $sourcePath
    blocks = Get-FileSha256 -Path $blocksPath
    state = Get-FileSha256 -Path $statePath
    book = Get-FileSha256 -Path $bookPath
}
$toolParams = @{
    AlignmentDir = $alignmentDir
    CnStartId = $ids[1]
    CnEndId = $ids[3]
    NewOrderIds = [string[]]@($ids[2], $ids[3], $ids[1])
    SourceEpubPath = $epubPath
    SourceEpubEntryPath = $entryPath
    SourceEpubSha256 = $epubHash
    ApprovalReference = 'Synthetic user approval for the self-test fixture.'
    EvidenceReference = "Synthetic EPUB paragraph order verified; SHA256 $epubHash."
    Reason = 'Self-test only: reorder a verified contiguous uncommitted source range.'
}
& (Join-Path $scriptDir 'reorder_cn_source_revision.ps1') @toolParams
foreach ($key in @('copied', 'source', 'blocks', 'state', 'book')) {
    $path = switch ($key) {
        'copied' { $copiedPath }
        'source' { $sourcePath }
        'blocks' { $blocksPath }
        'state' { $statePath }
        'book' { $bookPath }
    }
    Assert-True ((Get-FileSha256 -Path $path) -eq $initialHashes[$key]) "Dry-run must leave $key unchanged."
}

& (Join-Path $scriptDir 'reorder_cn_source_revision.ps1') @toolParams -Apply
$reordered = @(Get-BlocksData -BlocksPath $blocksPath).CN
$expected = @($cnParas[0], $cnParas[2], $cnParas[3], $cnParas[1], $cnParas[4])
Assert-True ($reordered.Count -eq $cnParas.Count) 'Applied reorder must preserve the CN paragraph count.'
for ($i = 0; $i -lt $expected.Count; $i++) {
    Assert-True ([string]$reordered[$i].Content -ceq $expected[$i]) "Paragraph $($i + 1) should match the approved permutation."
}
Assert-True ((Get-FileHash -Algorithm SHA256 -LiteralPath $sourcePath).Hash.ToLowerInvariant() -eq $initialHashes.source) 'Converted source baseline must remain unchanged while frozen input is reordered.'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
Assert-True ([int]$state.jp_next_index -eq 1 -and [int]$state.cn_next_index -eq 1 -and [int]$state.job_number -eq 1) 'Reorder must preserve cursors and job number.'
Assert-True ([int]$book.cn_input.paragraphs -eq $cnParas.Count -and [int]$state.cn_end_index -eq $cnParas.Count) 'Reorder must preserve CN total paragraphs.'
Assert-True ([string]$state.source_revisions[-1].action -eq 'cn_source_reordered') 'State should record the source reorder revision.'
Assert-True ([string]$book.source_revisions[-1].source_epub_sha256 -eq $epubHash) 'Book audit should bind the original EPUB evidence hash.'
$events = @(Get-Content -LiteralPath (Join-Path $alignmentDir 'activity.jsonl') -Encoding utf8 | ForEach-Object { $_ | ConvertFrom-Json })
Assert-True (@($events | Where-Object event -eq 'cn_source_reordered').Count -eq 1) 'Activity log should contain exactly one source reorder event.'
$revisionDir = [string]$state.source_revisions[-1].revision_dir
Assert-True (Test-Path -LiteralPath (Join-Path $revisionDir 'cn-source-reorder.json') -PathType Leaf) 'Revision archive should contain its manifest.'
Assert-True ((Get-FileSha256 -Path (Join-Path $revisionDir 'cn_input.before.txt')) -eq $initialHashes.copied) 'Revision archive should preserve the old frozen input hash.'

$beforeReject = Get-FileSha256 -Path $blocksPath
$state.cn_next_index = 3
Write-JsonAtomic -Path $statePath -Value $state
$rejected = $false
try { & (Join-Path $scriptDir 'reorder_cn_source_revision.ps1') @toolParams -Apply } catch { $rejected = $true }
Assert-True $rejected 'A reorder that reaches behind the CN cursor must be rejected.'
Assert-True ((Get-FileSha256 -Path $blocksPath) -eq $beforeReject) 'Rejected committed-prefix reorder must leave blocks unchanged.'

Write-Host "CN source reorder self-tests passed. Artifacts: $testRoot"
