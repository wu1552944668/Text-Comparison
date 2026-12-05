$ErrorActionPreference = "Stop"
$testDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$scriptDir = Split-Path -Parent $testDir
. (Join-Path $scriptDir 'alignment_common.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "Self-test assertion failed: $Message" }
}

function Get-TestStringSha256 {
    param([string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
}

function Approve-SyntheticSemanticReview {
    param([Parameter(Mandatory = $true)][string]$AlignmentDir)

    & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $AlignmentDir
    $job = Read-JsonFile -Path (Join-Path $AlignmentDir 'current_job.json')
    $reviewMode = if ($job.PSObject.Properties.Name -contains 'review_mode') { [string]$job.review_mode } else { 'per_mapping' }
    $draftPath = Join-Path $AlignmentDir 'current_semantic_review.jsonl'
    $boundaryPath = Join-Path $AlignmentDir 'current_semantic_boundary.json'
    $reviewRows = @(Get-JsonlRecords -Path $draftPath)
    foreach ($row in $reviewRows) {
        if ($reviewMode -eq 'per_mapping') {
            $row.semantic_verdict = switch ([string]$row.result_record.disposition) {
                'keep' { 'aligned' }
                'drop_non_body' { 'non_body' }
                'omit_user_approved' { 'approved_omission' }
                default { throw "Synthetic review cannot approve disposition: $($row.result_record.disposition)" }
            }
        }
        if ([string]$row.result_record.type -ne '1:1' -or [string]$row.result_record.disposition -ne 'keep') {
            $row.review_note = 'synthetic exception mapping review'
        }
    }
    Write-Utf8NoBom -Path $draftPath -Text (((@($reviewRows | ForEach-Object { Convert-RecordToJsonLine -Record $_ })) -join "`r`n") + "`r`n")
    $boundary = Read-JsonFile -Path $boundaryPath
    $boundary.head_checked = $true
    $boundary.tail_checked = $true
    $boundary.handoff_checked = $true
    if ($reviewMode -eq 'holistic') {
        $boundary.window_checked = $true
        $boundary.issues = @()
        if ([int]$boundary.review_iteration -gt 0) { $boundary.recheck_completed = $true }
    }
    $boundary.review_note = 'synthetic complete-window, head, tail, and handoff review'
    Write-JsonAtomic -Path $boundaryPath -Value $boundary
    & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $AlignmentDir -Approve `
        -ReviewedDraftSha256 (Get-FileSha256 -Path $draftPath) `
        -ReviewedBoundarySha256 (Get-FileSha256 -Path $boundaryPath) `
        -ReviewReference 'Synthetic test completed the full window plus head, tail, and handoff review.'
}

function Write-SyntheticBlocks {
    param([string]$Path)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("ID`tLang`tSource`tIndex`tKind`tContent") | Out-Null
    for ($i = 1; $i -le 8; $i++) {
        $lines.Add(("self_jp-{0:0000}`tJP`tself_jp`t{0}`tPARAGRAPH`tJP paragraph {0}" -f $i)) | Out-Null
    }
    for ($i = 1; $i -le 9; $i++) {
        $lines.Add(("self_cn-{0:0000}`tCN`tself_cn`t{0}`tPARAGRAPH`tCN paragraph {0}" -f $i)) | Out-Null
    }
    Write-Utf8NoBom -Path $Path -Text ((@($lines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
}

function Write-TestConfig {
    param([string]$Path)
    $config = [ordered]@{
        schema_version = 1
        jp_core_paragraphs = 3
        jp_core_characters = 10000
        cn_candidate_paragraphs = 5
        cn_candidate_characters = 10000
        anchor_mappings = 2
        max_batch_jobs = 1
        max_batch_jp_paragraphs = 100
        max_batch_input_characters = 100000
        absolute_batch_input_characters = 120000
        minimum_keep_confidence = 0.9
    }
    Write-JsonAtomic -Path $Path -Value $config
}

function Write-CandidateBlocks {
    param([string]$Path)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("ID`tLang`tSource`tIndex`tKind`tContent") | Out-Null
    for ($i = 1; $i -le 8; $i++) {
        $lines.Add(("candidate_jp-{0:0000}`tJP`tcandidate_jp`t{0}`tPARAGRAPH`tJP candidate {0}。" -f $i)) | Out-Null
    }
    for ($i = 1; $i -le 9; $i++) {
        $content = switch ($i) {
            4 { 'CN candidate 5' }
            5 { 'CN candidate 4' }
            8 { (('异常中文内容' * 20) -join '') }
            default { "CN candidate $i。" }
        }
        $lines.Add(("candidate_cn-{0:0000}`tCN`tcandidate_cn`t{0}`tPARAGRAPH`t{1}" -f $i, $content)) | Out-Null
    }
    Write-Utf8NoBom -Path $Path -Text ((@($lines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
}

function Write-LongCandidateBlocks {
    param(
        [string]$Path,
        [int]$JpCount = 26,
        [int]$CnCount = 27
    )
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add("ID`tLang`tSource`tIndex`tKind`tContent") | Out-Null
    for ($i = 1; $i -le $JpCount; $i++) {
        $lines.Add(("long_jp-{0:0000}`tJP`tlong_jp`t{0}`tPARAGRAPH`tJP long candidate {0}。" -f $i)) | Out-Null
    }
    for ($i = 1; $i -le $CnCount; $i++) {
        $lines.Add(("long_cn-{0:0000}`tCN`tlong_cn`t{0}`tPARAGRAPH`tCN long candidate {0}。" -f $i)) | Out-Null
    }
    Write-Utf8NoBom -Path $Path -Text ((@($lines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
}

function Write-CandidateTestConfig {
    param([string]$Path)
    $config = [ordered]@{
        schema_version = 1
        jp_core_paragraphs = 8
        jp_core_characters = 10000
        cn_candidate_paragraphs = 9
        cn_candidate_characters = 10000
        anchor_mappings = 2
        max_batch_jobs = 1
        max_batch_jp_paragraphs = 100
        max_batch_input_characters = 100000
        absolute_batch_input_characters = 120000
        minimum_keep_confidence = 0.9
    }
    Write-JsonAtomic -Path $Path -Value $config
}

function Add-EpubFixtureEntry {
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Text,
        [System.IO.Compression.CompressionLevel]$Compression = [System.IO.Compression.CompressionLevel]::Optimal
    )
    $entry = $Archive.CreateEntry($Name, $Compression)
    $stream = $entry.Open()
    try {
        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes($Text)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Add-EpubFixtureBinaryEntry {
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][byte[]]$Bytes
    )
    $entry = $Archive.CreateEntry($Name, [System.IO.Compression.CompressionLevel]::Optimal)
    $stream = $entry.Open()
    try { $stream.Write($Bytes, 0, $Bytes.Length) }
    finally { $stream.Dispose() }
}

function Write-Epub3TitleFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">epub3-title-test</dc:identifier><dc:title>EPUB3 Title Test</dc:title><dc:language>ja</dc:language></metadata>
  <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine><itemref idref="nav" linear="no"/><itemref idref="chapter"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/nav.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目次</title></head><body><nav epub:type="toc"><ol><li><a href="Text/chapter.xhtml">第一章</a></li></ol></nav></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/chapter.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title></head><body><p><ruby>妖精<rp>（</rp><rt>ようせい</rt><rp>）</rp></ruby>本文です。</p></body></html>
'@
    } finally {
        $archive.Dispose()
    }
}

function Write-Epub3ImageHeadingFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">epub3-image-heading-test</dc:identifier><dc:title>Image Heading Test</dc:title><dc:language>ja</dc:language></metadata>
  <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml"/><item id="whole" href="Text/whole.xhtml" media-type="application/xhtml+xml"/><item id="heading" href="Images/heading.png" media-type="image/png"/></manifest>
  <spine><itemref idref="nav" linear="no"/><itemref idref="chapter"/><itemref idref="whole"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/nav.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目次</title></head><body><nav epub:type="toc"><ol><li><a href="Text/chapter.xhtml#chapter-2">二章　画像だけの章題ですか？</a></li><li><a href="Text/whole.xhtml">序章　整页图片标题</a></li></ol></nav></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/chapter.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Image Heading Test</title></head><body><p>章題前の本文です。</p><p id="chapter-2"><img src="../Images/heading.png" alt="二章　画像だけの章題ですか？"/></p><p><ruby>妖精<rp>（</rp><rt>ようせい</rt><rp>）</rp></ruby>章題後の本文です。</p></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/whole.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Image Heading Test</title></head><body><p><img src="../Images/heading.png" alt="序章　整页图片标题"/></p></body></html>
'@
        $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
        Add-EpubFixtureBinaryEntry -Archive $archive -Name 'OEBPS/Images/heading.png' -Bytes $pngBytes
    } finally {
        $archive.Dispose()
    }
}

function Write-Epub3ExplicitImageHeadingFixture {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$MapPath
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    $mapParent = Split-Path -Parent $MapPath
    New-Item -ItemType Directory -Force -Path $parent, $mapParent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">epub3-explicit-image-heading-test</dc:identifier><dc:title>Explicit Image Heading Test</dc:title><dc:language>zh</dc:language></metadata>
  <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/><item id="chapter" href="Text/chapter.xhtml" media-type="application/xhtml+xml"/><item id="heading" href="Images/heading.png" media-type="image/png"/></manifest>
  <spine><itemref idref="nav" linear="no"/><itemref idref="chapter"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/nav.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目次</title></head><body><nav epub:type="toc"><ol><li><a href="Text/chapter.xhtml">第一章</a></li></ol></nav></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/chapter.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Explicit Image Heading Test</title></head><body><p>章題前の本文です。</p><figure class="illust"><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="100%" height="100%"><image width="448" height="1200" xlink:href="../Images/heading.png"/></svg></figure><p>章題後の本文です。</p></body></html>
'@
        $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
        Add-EpubFixtureBinaryEntry -Archive $archive -Name 'OEBPS/Images/heading.png' -Bytes $pngBytes
    } finally {
        $archive.Dispose()
    }

    $sourceHash = Get-FileSha256 -Path $Path
    Write-JsonAtomic -Path $MapPath -Value ([ordered]@{
        schema_version = 1
        epub_sha256 = $sourceHash
        titles = @(
            [ordered]@{
                entry_path = 'OEBPS/Text/chapter.xhtml'
                image_entry_path = 'OEBPS/Images/heading.png'
                title = '二章　画像だけの章題ですか？'
            }
        )
    })
}

function Write-JpImageRecoveryFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
        Add-EpubFixtureBinaryEntry -Archive $archive -Name 'item/image/page-01.png' -Bytes $pngBytes
        Add-EpubFixtureBinaryEntry -Archive $archive -Name 'item/image/page-02.png' -Bytes $pngBytes
    } finally {
        $archive.Dispose()
    }
}

function Write-BilingualImageRecoveryFixture {
    param(
        [Parameter(Mandatory = $true)][string]$JpPath,
        [Parameter(Mandatory = $true)][string]$CnPath
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $pngBytes = [Convert]::FromBase64String('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=')
    foreach ($spec in @(
        [ordered]@{ path = $JpPath; entry = 'OEBPS/images/00007.jpeg' },
        [ordered]@{ path = $CnPath; entry = 'OEBPS/Images/add1.png' }
    )) {
        $parent = Split-Path -Parent $spec.path
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
        $archive = [System.IO.Compression.ZipFile]::Open($spec.path, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
                -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
            Add-EpubFixtureBinaryEntry -Archive $archive -Name $spec.entry -Bytes $pngBytes
        } finally { $archive.Dispose() }
    }
}

function Write-NcxBookStructureFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">ncx-book-title-test</dc:identifier><dc:title>NCX Book Title Test</dc:title><dc:language>zh</dc:language></metadata>
  <manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="s9" href="Text/Section009.xhtml" media-type="application/xhtml+xml"/><item id="s10" href="Text/Section010.xhtml" media-type="application/xhtml+xml"/><item id="s11" href="Text/Section011.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine toc="ncx"><itemref idref="s9"/><itemref idref="s10"/><itemref idref="s11"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/toc.ncx' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>NCX Book Title Test</text></docTitle><navMap>
  <navPoint id="n9" playOrder="1"><navLabel><text>妖精笔记</text></navLabel><content src="Text/Section009.xhtml"/></navPoint>
  <navPoint id="n10" playOrder="2"><navLabel><text>妖精的漂流生活</text></navLabel><content src="Text/Section010.xhtml"/></navPoint>
  <navPoint id="n11" playOrder="3"><navLabel><text>下一节</text></navLabel><content src="Text/Section011.xhtml"/></navPoint>
</navMap></ncx>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Section009.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>妖精笔记</title></head><body><h1>妖精笔记</h1><p>标题已经存在于正文。</p></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Section010.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>妖精的漂流生活</title></head><body><p>从岛屿开始。</p><p><ruby>妖精<rp>（</rp><rt>ようせい</rt><rp>）</rp></ruby>虽然湿透却不怕冷。</p></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Section011.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>章节二part2</title></head><body><p>结束了数日旅程。</p></body></html>
'@
    } finally {
        $archive.Dispose()
    }
}

function Write-NcxTocLinkExpansionFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">ncx-toc-link-test</dc:identifier><dc:title>NCX TOC Link Test</dc:title><dc:language>ja</dc:language></metadata>
  <manifest><item id="toc" href="Text/Contents.xhtml" media-type="application/xhtml+xml"/><item id="chapter" href="Text/Chapter.xhtml" media-type="application/xhtml+xml"/><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
  <spine toc="ncx"><itemref idref="toc"/><itemref idref="chapter"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/toc.ncx' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>NCX TOC Link Test</text></docTitle><navMap>
  <navPoint id="toc" playOrder="1"><navLabel><text>目次</text></navLabel><content src="Text/Contents.xhtml"/></navPoint>
  <navPoint id="chapter" playOrder="2"><navLabel><text>目标章节</text></navLabel><content src="Text/Chapter.xhtml"/></navPoint>
</navMap></ncx>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Contents.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>NCX TOC Link Test</title></head><body><p>目次</p><p><a id="toc-link" href="Chapter.xhtml#chapter-body">目标章节</a></p></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Chapter.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>NCX TOC Link Test</title></head><body><h1 id="chapter-title"><a id="chapter-link" href="Contents.xhtml#toc-link">目标章节</a></h1><p id="chapter-body">唯一正文展开标记。</p></body></html>
'@
    } finally {
        $archive.Dispose()
    }
}

function Write-NcxEmptyLabelFixture {
    param([Parameter(Mandatory = $true)][string]$Path)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $parent = Split-Path -Parent $Path
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
    $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        Add-EpubFixtureEntry -Archive $archive -Name 'mimetype' -Text 'application/epub+zip' `
            -Compression ([System.IO.Compression.CompressionLevel]::NoCompression)
        Add-EpubFixtureEntry -Archive $archive -Name 'META-INF/container.xml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/content.opf' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="id">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">ncx-empty-label-test</dc:identifier><dc:title>NCX Empty Label Test</dc:title><dc:language>zh</dc:language></metadata>
  <manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/><item id="s1" href="Text/Section001.xhtml" media-type="application/xhtml+xml"/><item id="s2" href="Text/Section002.xhtml" media-type="application/xhtml+xml"/></manifest>
  <spine toc="ncx"><itemref idref="s1"/><itemref idref="s2"/></spine>
</package>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/toc.ncx' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head/><docTitle><text>NCX Empty Label Test</text></docTitle><navMap>
  <navPoint id="navPoint-1" playOrder="1"><navLabel><text>第一章</text></navLabel><content src="Text/Section001.xhtml"/></navPoint>
  <navPoint id="navPoint-2" playOrder="2"><navLabel><text></text></navLabel><content src="Text/Section002.xhtml#sigil_toc_id_1"/></navPoint>
</navMap></ncx>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Section001.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title></head><body><h1>第一章</h1><p>带标题章节正文段落。</p></body></html>
'@
        Add-EpubFixtureEntry -Archive $archive -Name 'OEBPS/Text/Section002.xhtml' -Text @'
<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>Empty Label Test</title></head><body><p id="sigil_toc_id_1">空标签章节正文段落。</p></body></html>
'@
    } finally {
        $archive.Dispose()
    }
}

function Get-CnRangeForJpIndex {
    param([int]$Index)
    if ($Index -le 3) { return @($Index, $Index) }
    if ($Index -eq 4) { return @(4, 5) }
    $cnIndex = $Index + 1
    return @($cnIndex, $cnIndex)
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$projectRoot = Split-Path -Parent $scriptDir
$tempRoot = Join-Path $projectRoot '_tmp'
$root = Join-Path $tempRoot ("pipeline-selftest-$stamp")
$blocksPath = Join-Path $root 'blocks.tsv'
$configPath = Join-Path $root 'config.json'
$alignmentDir = Join-Path $root 'alignment'
New-Item -ItemType Directory -Force -Path $root | Out-Null
Write-SyntheticBlocks -Path $blocksPath
Write-TestConfig -Path $configPath

& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath -AlignmentDir $alignmentDir

$candidateRoot = Join-Path $root 'candidate-draft'
$candidateBlocksPath = Join-Path $candidateRoot 'blocks.tsv'
$candidateConfigPath = Join-Path $candidateRoot 'config.json'
$candidateAlignmentDir = Join-Path $candidateRoot 'alignment'
New-Item -ItemType Directory -Force -Path $candidateRoot | Out-Null
Write-CandidateBlocks -Path $candidateBlocksPath
Write-CandidateTestConfig -Path $candidateConfigPath
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $candidateBlocksPath -ConfigPath $candidateConfigPath -AlignmentDir $candidateAlignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $candidateAlignmentDir
$candidateStatePath = Join-Path $candidateAlignmentDir 'state.json'
$candidateJobPath = Join-Path $candidateAlignmentDir 'current_job.json'
$candidateStateHashBefore = Get-FileSha256 -Path $candidateStatePath
$candidateJobHashBefore = Get-FileSha256 -Path $candidateJobPath
$candidateResultPath = Join-Path $candidateAlignmentDir 'current_result.jsonl'
Assert-True -Condition (-not (Test-Path -LiteralPath $candidateResultPath)) -Message 'Candidate draft fixture must begin without a formal result.'
& (Join-Path $scriptDir 'new_alignment_candidate_draft.ps1') -AlignmentDir $candidateAlignmentDir
$candidateDraft = Read-JsonFile -Path (Join-Path $candidateAlignmentDir 'current_candidate_draft.json')
Assert-True -Condition ([bool]$candidateDraft.policy.automatic_candidates_are_not_formal_results -and [bool]$candidateDraft.policy.one_to_one_requires_start_middle_end_confirmation) `
    -Message 'Candidate draft must state that automatic output is not a formal mapping and needs three-point confirmation.'
Assert-True -Condition ([bool]$candidateDraft.policy.full_window_semantic_read_required -and [bool]$candidateDraft.policy.risk_index_does_not_authorize_skipping -and
    [bool]$candidateDraft.policy.positional_pairing_is_not_semantic_evidence -and [bool]$candidateDraft.policy.route_labels_are_internal_structure_groups) `
    -Message 'Candidate draft must define routes as internal grouping and require full-window semantic reading regardless of risk.'
Assert-True -Condition (@($candidateDraft.windows | Where-Object { $_.route -eq 'one_to_one_fast' }).Count -ge 1) `
    -Message 'A stable interior run must be offered as a one-to-one fast candidate.'
Assert-True -Condition (@($candidateDraft.windows | Where-Object { $_.route -eq 'mixed_review' }).Count -eq 1) `
    -Message 'A short anomaly bounded by stable runs must be routed to mixed review.'
Assert-True -Condition (@($candidateDraft.windows | Where-Object { [bool]$_.local_offset_risk }).Count -ge 1) `
    -Message 'A locally better +/-1 alignment must be surfaced as an offset risk.'
$fastCandidate = @($candidateDraft.windows | Where-Object { $_.route -eq 'one_to_one_fast' })[0]
Assert-True -Condition ((@($fastCandidate.checkpoints).name -join ',') -eq 'start,middle,end') `
    -Message 'Every fast candidate must include start, middle, and end checkpoints.'
Assert-True -Condition (@($candidateDraft.unpaired_cn_candidate_ids).Count -eq 1) `
    -Message 'Extra CN candidates must remain explicitly unpaired rather than being consumed automatically.'
Assert-True -Condition (@($candidateDraft.risk_index).Count -gt 0 -and @($candidateDraft.risk_index | Where-Object { $_.code -eq 'local_offset_risk' }).Count -ge 1 -and
    @($candidateDraft.risk_index | Where-Object { $_.code -eq 'unpaired_cn_candidate' }).Count -eq 1) `
    -Message 'Candidate diagnostics must expose offset and unpaired-CN findings through the risk index.'
Assert-True -Condition ((Get-FileSha256 -Path $candidateStatePath) -eq $candidateStateHashBefore -and (Get-FileSha256 -Path $candidateJobPath) -eq $candidateJobHashBefore) `
    -Message 'Candidate draft generation must not modify state or the current job.'
Assert-True -Condition (-not (Test-Path -LiteralPath $candidateResultPath)) -Message 'Candidate draft generation must not create a formal result file.'
$fastWindowId = [string]$fastCandidate.window_id
& (Join-Path $scriptDir 'materialize_alignment_candidate.ps1') -AlignmentDir $candidateAlignmentDir -WindowId $fastWindowId
$candidateMaterializedPath = Join-Path $candidateAlignmentDir 'current_candidate_result.jsonl'
Assert-True -Condition (-not (Test-Path -LiteralPath $candidateMaterializedPath)) -Message 'Candidate materialization dry-run must not write a file.'
& (Join-Path $scriptDir 'materialize_alignment_candidate.ps1') -AlignmentDir $candidateAlignmentDir -WindowId $fastWindowId -Apply
$candidateMaterializedRows = @(Get-JsonlRecords -Path $candidateMaterializedPath)
Assert-True -Condition ($candidateMaterializedRows.Count -eq [int]$fastCandidate.mapping_count -and @($candidateMaterializedRows | Where-Object { $_.disposition -ne 'review' -or $_.confidence -ne 0 }).Count -eq 0) `
    -Message 'Materialized candidate mappings must remain non-submittable review records with zero confidence.'
Assert-True -Condition (-not (Test-Path -LiteralPath $candidateResultPath)) -Message 'Materialization must not create current_result.jsonl.'
$manualRejected = $false
try {
    $manualWindowId = [string]@($candidateDraft.windows | Where-Object { $_.route -ne 'one_to_one_fast' })[0].window_id
    & (Join-Path $scriptDir 'materialize_alignment_candidate.ps1') -AlignmentDir $candidateAlignmentDir -WindowId $manualWindowId
} catch { $manualRejected = ($_.Exception.Message -match 'Only one_to_one_fast') }
Assert-True -Condition $manualRejected -Message 'Mixed/manual windows must not be materialized as automatic one-to-one candidates.'

$planRoot = Join-Path $root 'compact-result-plan'
$planAlignmentDir = Join-Path $planRoot 'alignment'
New-Item -ItemType Directory -Force -Path $planRoot | Out-Null
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath -AlignmentDir $planAlignmentDir -JpEndIndex 3 -CnEndIndex 3
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $planAlignmentDir -MaxJpParagraphs 3 -ExtraCnCandidates 0
$planInitialAction = (& (Join-Path $scriptDir 'show_alignment_next_action.ps1') -AlignmentDir $planAlignmentDir -Json) | ConvertFrom-Json
Assert-True -Condition ([string]$planInitialAction.code -eq 'create_result_plan') -Message 'The next-action helper should prefer compact plan creation when a job has no result.'
$planPath = Join-Path $planAlignmentDir 'current_result_plan.jsonl'
$planManifestPath = Join-Path $planAlignmentDir 'current_result_plan.expansion.json'
$planResultPath = Join-Path $planAlignmentDir 'current_result.jsonl'
$planReviewPath = Join-Path $planAlignmentDir 'current_semantic_review.jsonl'
$planBoundaryPath = Join-Path $planAlignmentDir 'current_semantic_boundary.json'
& (Join-Path $scriptDir 'new_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir
Assert-True -Condition (-not (Test-Path -LiteralPath $planPath -PathType Leaf)) -Message 'Result-plan creation dry-run must not write a plan.'
& (Join-Path $scriptDir 'new_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir -Apply
$planEditAction = (& (Join-Path $scriptDir 'show_alignment_next_action.ps1') -AlignmentDir $planAlignmentDir -Json) | ConvertFrom-Json
Assert-True -Condition ([string]$planEditAction.code -eq 'expand_result_plan') -Message 'The next-action helper should request expansion after compact plan creation.'
$planMeta = @(Get-JsonlRecords -Path $planPath)[0]
Assert-True -Condition ([string]$planMeta.kind -eq 'meta' -and [bool]$planMeta.policy.zip_1to1_requires_full_window_semantic_read) `
    -Message 'A new compact result plan must contain only bound metadata and preserve the full-window semantic requirement.'
$invalidZip = [ordered]@{
    kind = 'zip_1to1'; seq = 1
    jp_start = 'self_jp-0001'; jp_end = 'self_jp-0003'
    cn_start = 'self_cn-0001'; cn_end = 'self_cn-0002'
    disposition = 'keep'; confidence = 0.95; note = 'synthetic unequal zip'
}
Write-Utf8NoBom -Path $planPath -Text ((Convert-RecordToJsonLine -Record $planMeta) + "`r`n" + (Convert-RecordToJsonLine -Record $invalidZip) + "`r`n")
$unequalZipRejected = $false
try { & (Join-Path $scriptDir 'expand_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir }
catch { $unequalZipRejected = ($_.Exception.Message -match 'equal paragraph counts') }
Assert-True -Condition $unequalZipRejected -Message 'zip_1to1 expansion must reject unequal JP/CN ranges.'
Assert-True -Condition (-not (Test-Path -LiteralPath $planResultPath -PathType Leaf) -and -not (Test-Path -LiteralPath $planManifestPath -PathType Leaf) -and
    -not (Test-Path -LiteralPath $planReviewPath -PathType Leaf)) -Message 'Rejected plan expansion must not create formal or review artifacts.'
$validZip = [ordered]@{
    kind = 'zip_1to1'; seq = 1
    jp_start = 'self_jp-0001'; jp_end = 'self_jp-0003'
    cn_start = 'self_cn-0001'; cn_end = 'self_cn-0003'
    disposition = 'keep'; confidence = 0.95; note = 'synthetic complete-window one-to-one range'
}
Write-Utf8NoBom -Path $planPath -Text ((Convert-RecordToJsonLine -Record $planMeta) + "`r`n" + (Convert-RecordToJsonLine -Record $validZip) + "`r`n")
& (Join-Path $scriptDir 'expand_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir
Assert-True -Condition (-not (Test-Path -LiteralPath $planResultPath -PathType Leaf)) -Message 'Result-plan expansion dry-run must not write a formal result.'
& (Join-Path $scriptDir 'expand_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir -Apply
$expandedPlanRows = @(Get-JsonlRecords -Path $planResultPath)
$expandedPlanManifest = Read-JsonFile -Path $planManifestPath
Assert-True -Condition ($expandedPlanRows.Count -eq 3 -and @($expandedPlanRows | Where-Object { $_.type -ne '1:1' -or $_.jp_start -ne $_.jp_end -or $_.cn_start -ne $_.cn_end }).Count -eq 0) `
    -Message 'A legal 3:3 zip must expand deterministically into three standard 1:1 mappings.'
Assert-True -Condition ([string]$expandedPlanManifest.plan_sha256 -eq (Get-FileSha256 -Path $planPath) -and
    [string]$expandedPlanManifest.expanded_result_sha256 -eq (Get-FileSha256 -Path $planResultPath) -and
    (Test-Path -LiteralPath $planReviewPath -PathType Leaf) -and (Test-Path -LiteralPath $planBoundaryPath -PathType Leaf)) `
    -Message 'Applied plan expansion must bind plan/result hashes and generate the normal semantic review artifacts.'
$tamperedPlanRows = @(Get-JsonlRecords -Path $planResultPath)
$tamperedPlanRows[0].note = 'synthetic direct edit that must invalidate the plan binding'
Write-Utf8NoBom -Path $planResultPath -Text ((@($tamperedPlanRows | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$tamperedPlanCommitRejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $planAlignmentDir } catch { $tamperedPlanCommitRejected = $true }
$tamperedPlanValidation = Read-JsonFile -Path (Join-Path $planAlignmentDir 'results' ([string]$planMeta.job_id + '.validation.json'))
Assert-True -Condition ($tamperedPlanCommitRejected -and @($tamperedPlanValidation.errors | Where-Object { [string]$_ -match 'expanded_result_sha256' }).Count -eq 1) `
    -Message 'Commit must reject a formal result changed outside its compact-plan expansion binding.'
$validZip.note = 'synthetic corrected complete-window one-to-one range'
Write-Utf8NoBom -Path $planPath -Text ((Convert-RecordToJsonLine -Record $planMeta) + "`r`n" + (Convert-RecordToJsonLine -Record $validZip) + "`r`n")
$planDriftAction = (& (Join-Path $scriptDir 'show_alignment_next_action.ps1') -AlignmentDir $planAlignmentDir -Json) | ConvertFrom-Json
Assert-True -Condition ([string]$planDriftAction.code -eq 'reexpand_result_plan') -Message 'The next-action helper must surface plan/result hash drift before review or submission.'
& (Join-Path $scriptDir 'expand_alignment_result_plan.ps1') -AlignmentDir $planAlignmentDir -Apply
$reexpandedBoundary = Read-JsonFile -Path $planBoundaryPath
Assert-True -Condition ([int]$reexpandedBoundary.review_iteration -eq 1 -and [int](Read-JsonFile -Path $planManifestPath).expansion_iteration -eq 2) `
    -Message 'Editing and re-expanding a compact plan must trigger a corrected whole-window review iteration.'
Approve-SyntheticSemanticReview -AlignmentDir $planAlignmentDir
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $planAlignmentDir
$planJobId = [string]$planMeta.job_id
Assert-True -Condition ((Test-Path -LiteralPath (Join-Path $planAlignmentDir 'results' ($planJobId + '.result-plan.jsonl')) -PathType Leaf) -and
    (Test-Path -LiteralPath (Join-Path $planAlignmentDir 'results' ($planJobId + '.result-plan-expansion.json')) -PathType Leaf) -and
    -not (Test-Path -LiteralPath $planPath -PathType Leaf) -and -not (Test-Path -LiteralPath $planManifestPath -PathType Leaf)) `
    -Message 'Committed plan-derived results must archive the plan binding and remove its active files.'

$longCandidateRoot = Join-Path $root 'long-candidate-draft'
$longCandidateBlocksPath = Join-Path $longCandidateRoot 'blocks.tsv'
$longCandidateConfigPath = Join-Path $longCandidateRoot 'config.json'
$longCandidateAlignmentDir = Join-Path $longCandidateRoot 'alignment'
New-Item -ItemType Directory -Force -Path $longCandidateRoot | Out-Null
Write-LongCandidateBlocks -Path $longCandidateBlocksPath
Write-CandidateTestConfig -Path $longCandidateConfigPath
$longCandidateConfig = Read-JsonFile -Path $longCandidateConfigPath
$longCandidateConfig.jp_core_paragraphs = 26
$longCandidateConfig.cn_candidate_paragraphs = 27
Write-JsonAtomic -Path $longCandidateConfigPath -Value $longCandidateConfig
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $longCandidateBlocksPath -ConfigPath $longCandidateConfigPath -AlignmentDir $longCandidateAlignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $longCandidateAlignmentDir
& (Join-Path $scriptDir 'new_alignment_candidate_draft.ps1') -AlignmentDir $longCandidateAlignmentDir -MaxOneToOneMappings 25
$longCandidateDraft = Read-JsonFile -Path (Join-Path $longCandidateAlignmentDir 'current_candidate_draft.json')
$longFastWindow = @($longCandidateDraft.windows | Where-Object { $_.route -eq 'one_to_one_fast' })[0]
Assert-True -Condition ((@($longFastWindow.checkpoints).name) -contains 'guard-08' -and ((@($longFastWindow.checkpoints).name) -contains 'guard-16')) `
    -Message 'Long fast windows must add periodic guard checkpoints in addition to start/middle/end.'

$holisticRoot = Join-Path $root 'holistic-window'
$holisticBlocksPath = Join-Path $holisticRoot 'blocks.tsv'
$holisticConfigPath = Join-Path $holisticRoot 'config.json'
$holisticAlignmentDir = Join-Path $holisticRoot 'alignment'
New-Item -ItemType Directory -Force -Path $holisticRoot | Out-Null
Write-LongCandidateBlocks -Path $holisticBlocksPath -JpCount 160 -CnCount 180
Write-TestConfig -Path $holisticConfigPath
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $holisticBlocksPath -ConfigPath $holisticConfigPath -AlignmentDir $holisticAlignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir
$holisticJob = Read-JsonFile -Path (Join-Path $holisticAlignmentDir 'current_job.json')
Assert-True -Condition (@($holisticJob.jp_required).Count -eq 150 -and [string]$holisticJob.review_mode -eq 'holistic') `
    -Message 'New jobs must default to a 150-JP holistic window.'
Assert-True -Condition (@($holisticJob.cn_candidates).Count -ge 150) `
    -Message 'A 150-JP holistic job must expand the CN candidate window enough to review the same span.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir -ReplaceCurrent
$holisticJob = Read-JsonFile -Path (Join-Path $holisticAlignmentDir 'current_job.json')
Assert-True -Condition ([int]$holisticJob.max_jp_paragraphs -eq 150 -and [string]$holisticJob.review_mode -eq 'holistic' -and
    @($holisticJob.jp_required).Count -eq 150) `
    -Message 'A bare replacement must preserve the active 150-JP holistic generation settings.'

$explicitZeroCnAlignmentDir = Join-Path $holisticRoot 'explicit-zero-cn-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $holisticBlocksPath -ConfigPath $holisticConfigPath -AlignmentDir $explicitZeroCnAlignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $explicitZeroCnAlignmentDir -ExtraCnCandidates 0
$explicitZeroCnJob = Read-JsonFile -Path (Join-Path $explicitZeroCnAlignmentDir 'current_job.json')
Assert-True -Condition ([bool]$explicitZeroCnJob.extra_cn_candidates_explicit -and
    -not [bool]$explicitZeroCnJob.history_based_cn_window -and [int]$explicitZeroCnJob.extra_cn_candidates -eq 0) `
    -Message 'An explicit zero CN extension must suppress history-based expansion.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $explicitZeroCnAlignmentDir -ReplaceCurrent
$explicitZeroCnReplacement = Read-JsonFile -Path (Join-Path $explicitZeroCnAlignmentDir 'current_job.json')
Assert-True -Condition ([bool]$explicitZeroCnReplacement.extra_cn_candidates_explicit -and
    -not [bool]$explicitZeroCnReplacement.history_based_cn_window -and [int]$explicitZeroCnReplacement.extra_cn_candidates -eq 0) `
    -Message 'A bare replacement must preserve an explicitly selected zero CN extension.'
$holisticResultLines = New-Object System.Collections.Generic.List[string]
for ($i = 1; $i -le 150; $i++) {
    $holisticResultLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $holisticJob.job_id; seq = $i
        jp_start = ('long_jp-{0:0000}' -f $i); jp_end = ('long_jp-{0:0000}' -f $i)
        cn_start = ('long_cn-{0:0000}' -f $i); cn_end = ('long_cn-{0:0000}' -f $i)
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'synthetic holistic mapping'
    }))) | Out-Null
}
$holisticResultPath = Join-Path $holisticAlignmentDir 'current_result.jsonl'
Write-Utf8NoBom -Path $holisticResultPath -Text ((@($holisticResultLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir
$holisticBoundaryPath = Join-Path $holisticAlignmentDir 'current_semantic_boundary.json'
$holisticBoundary = Read-JsonFile -Path $holisticBoundaryPath
$holisticBoundary.head_checked = $true
$holisticBoundary.tail_checked = $true
$holisticBoundary.handoff_checked = $true
$holisticBoundary.window_checked = $true
$holisticBoundary.review_note = 'Synthetic complete-window inspection including head, tail, and handoff.'
$holisticBoundary.issues = @('Synthetic issue collected before the correction pass.')
Write-JsonAtomic -Path $holisticBoundaryPath -Value $holisticBoundary
$holisticIssueRejected = $false
try {
    & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir -Approve `
        -ReviewedDraftSha256 (Get-FileSha256 -Path (Join-Path $holisticAlignmentDir 'current_semantic_review.jsonl')) `
        -ReviewedBoundarySha256 (Get-FileSha256 -Path $holisticBoundaryPath) `
        -ReviewReference 'Synthetic first whole-window inspection.'
} catch { $holisticIssueRejected = ($_.Exception.Message -match 'unresolved issues') }
Assert-True -Condition $holisticIssueRejected -Message 'Holistic approval must reject a window while collected issues remain.'
$holisticRecords = @(Get-JsonlRecords -Path $holisticResultPath)
$holisticRecords[0].note = 'synthetic corrected mapping'
Write-Utf8NoBom -Path $holisticResultPath -Text ((@($holisticRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir
$holisticBoundary = Read-JsonFile -Path $holisticBoundaryPath
Assert-True -Condition ([int]$holisticBoundary.review_iteration -eq 1) `
    -Message 'A corrected holistic result must start a new whole-window review iteration.'
$holisticBoundary.head_checked = $true
$holisticBoundary.tail_checked = $true
$holisticBoundary.handoff_checked = $true
$holisticBoundary.window_checked = $true
$holisticBoundary.review_note = 'Synthetic corrected complete-window inspection including head, tail, and handoff.'
$holisticBoundary.issues = @()
Write-JsonAtomic -Path $holisticBoundaryPath -Value $holisticBoundary
$holisticRecheckRejected = $false
try {
    & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir -Approve `
        -ReviewedDraftSha256 (Get-FileSha256 -Path (Join-Path $holisticAlignmentDir 'current_semantic_review.jsonl')) `
        -ReviewedBoundarySha256 (Get-FileSha256 -Path $holisticBoundaryPath) `
        -ReviewReference 'Synthetic corrected whole-window inspection without recheck confirmation.'
} catch { $holisticRecheckRejected = ($_.Exception.Message -match 'second whole-window recheck') }
Assert-True -Condition $holisticRecheckRejected -Message 'A corrected holistic result must require a second whole-window recheck.'
$holisticBoundary.recheck_completed = $true
Write-JsonAtomic -Path $holisticBoundaryPath -Value $holisticBoundary
& (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir -Approve `
    -ReviewedDraftSha256 (Get-FileSha256 -Path (Join-Path $holisticAlignmentDir 'current_semantic_review.jsonl')) `
    -ReviewedBoundarySha256 (Get-FileSha256 -Path $holisticBoundaryPath) `
    -ReviewReference 'Synthetic corrected whole-window recheck completed.'
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $holisticAlignmentDir
$holisticState = Read-JsonFile -Path (Join-Path $holisticAlignmentDir 'state.json')
Assert-True -Condition ([int]$holisticState.jp_next_index -eq 151 -and [int]$holisticState.cn_next_index -eq 151) `
    -Message 'Committed 150-JP holistic window must advance both cursors through the checked window.'

$legacySettingsAlignmentDir = Join-Path $holisticRoot 'legacy-settings-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $holisticBlocksPath -ConfigPath $holisticConfigPath -AlignmentDir $legacySettingsAlignmentDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $legacySettingsAlignmentDir `
    -MaxJpParagraphs 0 -ReviewMode per_mapping -ExtraJpParagraphs 1
$legacySettingsJob = Read-JsonFile -Path (Join-Path $legacySettingsAlignmentDir 'current_job.json')
Assert-True -Condition ([int]$legacySettingsJob.max_jp_paragraphs -eq 0 -and
    [string]$legacySettingsJob.review_mode -eq 'per_mapping' -and
    [int]$legacySettingsJob.extra_jp_paragraphs -eq 1 -and
    @($legacySettingsJob.jp_required).Count -eq 4) `
    -Message 'Explicit legacy generation settings must remain available for old-run compatibility.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $legacySettingsAlignmentDir -ReplaceCurrent
$legacyReplacementJob = Read-JsonFile -Path (Join-Path $legacySettingsAlignmentDir 'current_job.json')
Assert-True -Condition ([int]$legacyReplacementJob.max_jp_paragraphs -eq 0 -and
    [string]$legacyReplacementJob.review_mode -eq 'per_mapping' -and
    [int]$legacyReplacementJob.extra_jp_paragraphs -eq 1 -and
    @($legacyReplacementJob.jp_required).Count -eq 4) `
    -Message 'A bare replacement of a legacy job must preserve its compatibility settings.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $legacySettingsAlignmentDir -ReplaceCurrent -MaxJpParagraphs 2
$legacyShortenedJob = Read-JsonFile -Path (Join-Path $legacySettingsAlignmentDir 'current_job.json')
Assert-True -Condition ([int]$legacyShortenedJob.max_jp_paragraphs -eq 2 -and
    [int]$legacyShortenedJob.extra_jp_paragraphs -eq 0 -and @($legacyShortenedJob.jp_required).Count -eq 2) `
    -Message 'An explicit formal JP limit must clear an omitted legacy ExtraJpParagraphs value.'
$legacyJobHashBeforeLimitFailure = Get-FileSha256 -Path (Join-Path $legacySettingsAlignmentDir 'current_job.json')
$legacyStateBeforeLimitFailure = Read-JsonFile -Path (Join-Path $legacySettingsAlignmentDir 'state.json')
$jpLimitRejected = $false
try {
    & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $legacySettingsAlignmentDir -ReplaceCurrent `
        -MaxJpParagraphs 0 -ExtraJpParagraphs 148
} catch { $jpLimitRejected = ($_.Exception.Message -match 'above the formal limit of 150') }
Assert-True -Condition $jpLimitRejected -Message 'ExtraJpParagraphs must not create a JP window above 150 paragraphs.'
$legacyStateAfterLimitFailure = Read-JsonFile -Path (Join-Path $legacySettingsAlignmentDir 'state.json')
Assert-True -Condition ((Get-FileSha256 -Path (Join-Path $legacySettingsAlignmentDir 'current_job.json')) -eq $legacyJobHashBeforeLimitFailure -and
    [string]$legacyStateAfterLimitFailure.current_job_id -eq [string]$legacyStateBeforeLimitFailure.current_job_id) `
    -Message 'A rejected over-limit replacement must leave the active job and state unchanged.'

$omissionLimitAlignmentDir = Join-Path $holisticRoot 'omission-limit-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $holisticBlocksPath -ConfigPath $holisticConfigPath -AlignmentDir $omissionLimitAlignmentDir
$omissionLimitRejected = $false
try {
    & (Join-Path $scriptDir 'approve_body_omission.ps1') -AlignmentDir $omissionLimitAlignmentDir `
        -JpStartId 'long_jp-0001' -JpEndId 'long_jp-0151' `
        -ApprovalReference 'Synthetic user approval for the requested range.' -Reason 'Synthetic source omission.'
} catch { $omissionLimitRejected = ($_.Exception.Message -match 'cannot exceed 150 paragraphs') }
Assert-True -Condition $omissionLimitRejected `
    -Message 'A JP body-omission approval must fit inside one 150-paragraph formal window.'

$sawAnchors = $false
$semanticGateTested = $false
while ($true) {
    $state = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
    if ([bool]$state.completed) { break }
    & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $alignmentDir -MaxJpParagraphs 0
    $job = Read-JsonFile -Path (Join-Path $alignmentDir 'current_job.json')
    if (@($job.anchors_read_only).Count -gt 0) { $sawAnchors = $true }
    $resultLines = New-Object System.Collections.Generic.List[string]
    $seq = 1
    foreach ($jp in @($job.jp_required)) {
        $cnRange = Get-CnRangeForJpIndex -Index ([int]$jp.index)
        $type = if ($cnRange[0] -ne $cnRange[1]) { '1:N' } else { '1:1' }
        $record = [ordered]@{
            job_id = $job.job_id
            seq = $seq
            jp_start = [string]$jp.id
            jp_end = [string]$jp.id
            cn_start = 'self_cn-{0:0000}' -f $cnRange[0]
            cn_end = 'self_cn-{0:0000}' -f $cnRange[1]
            type = $type
            disposition = 'keep'
            confidence = 0.99
            note = 'synthetic mapping'
        }
        $resultLines.Add((Convert-RecordToJsonLine -Record $record)) | Out-Null
        $seq++
    }
    Write-Utf8NoBom -Path (Join-Path $alignmentDir 'current_result.jsonl') -Text ((@($resultLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
    if (-not $semanticGateTested) {
        $missingReviewRejected = $false
        try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $alignmentDir }
        catch { $missingReviewRejected = ($_.Exception.Message -match 'did not pass validation') }
        Assert-True -Condition $missingReviewRejected -Message 'Commit must reject a structurally valid result without semantic approval.'
    }
    Approve-SyntheticSemanticReview -AlignmentDir $alignmentDir
    if (-not $semanticGateTested) {
        $resultPathForMutation = Join-Path $alignmentDir 'current_result.jsonl'
        $resultTextBeforeMutation = [IO.File]::ReadAllText($resultPathForMutation, [Text.Encoding]::UTF8)
        Write-Utf8NoBom -Path $resultPathForMutation -Text ($resultTextBeforeMutation + "`r`n")
        $staleApprovalRejected = $false
        try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $alignmentDir }
        catch { $staleApprovalRejected = ($_.Exception.Message -match 'did not pass validation') }
        Assert-True -Condition $staleApprovalRejected -Message 'Commit must reject semantic approval after current_result.jsonl changes.'
        Write-Utf8NoBom -Path $resultPathForMutation -Text $resultTextBeforeMutation
        $semanticGateTested = $true
    }
    & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $alignmentDir
}

& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $alignmentDir
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $alignmentDir -OutputDir (Join-Path $alignmentDir 'output')
$mergeReport = Read-JsonFile -Path (Join-Path $alignmentDir 'merged\merge-report.json')
$mergedRecords = Get-JsonlRecords -Path (Join-Path $alignmentDir 'merged\alignment.jsonl')
$activityRecords = Get-JsonlRecords -Path (Join-Path $alignmentDir 'activity.jsonl')
$progressText = Get-Content -Raw -LiteralPath (Join-Path $alignmentDir 'PROGRESS.md') -Encoding UTF8
$progressIndex = Read-JsonFile -Path (Join-Path $alignmentDir 'PROGRESS_INDEX.json')
$tsvLines = [System.IO.File]::ReadAllLines((Join-Path $alignmentDir 'output\tmp\export\aligned.tsv'), [System.Text.Encoding]::UTF8)
Assert-True -Condition $sawAnchors -Message 'Later jobs should contain read-only anchors.'
Assert-True -Condition ([bool]$mergeReport.valid) -Message 'Merged report should be valid.'
Assert-True -Condition ([int]$mergeReport.batches -eq 3) -Message 'One-job batch cap should create three logical batches.'
Assert-True -Condition ([int]$mergeReport.jp_ids -eq 8) -Message 'All JP IDs should be covered.'
Assert-True -Condition ([int]$mergeReport.cn_ids -eq 9) -Message 'All CN IDs should be covered.'
Assert-True -Condition (@($mergedRecords | Where-Object { $_.type -eq '1:N' }).Count -eq 1) -Message 'Exactly one 1:N mapping is expected.'
Assert-True -Condition ($tsvLines.Count -eq 9) -Message 'TSV should contain a header and eight mappings.'
Assert-True -Condition (@($activityRecords | Where-Object { $_.event -eq 'batch_closed' }).Count -eq 3) -Message 'Every logical batch closure should be logged.'
Assert-True -Condition (@($activityRecords | Where-Object { $_.event -eq 'merge_completed' }).Count -eq 1) -Message 'Merge completion should be logged.'
Assert-True -Condition (@($activityRecords | Where-Object { $_.event -eq 'export_completed' }).Count -eq 1) -Message 'Export completion should be logged.'
Assert-True -Condition ($progressText -match 'Status: `export_complete`') -Message 'Progress snapshot should show export completion.'
Assert-True -Condition ([int]$progressIndex.total_mappings -eq 8) -Message 'Progress index should aggregate every committed mapping.'
Assert-True -Condition ([int]$progressIndex.reused_files -eq 3 -and [int]$progressIndex.rescanned_files -eq 0) `
    -Message 'Unchanged batch mappings should be reused by the incremental progress scan.'
foreach ($commitEvent in @($activityRecords | Where-Object { $_.event -eq 'job_committed' })) {
    $validationPath = Join-Path $alignmentDir ("results\{0}.validation.json" -f $commitEvent.job_id)
    $validatedPath = Join-Path $alignmentDir ("validated\{0}.jsonl" -f $commitEvent.job_id)
    $rawPath = Join-Path $alignmentDir ("results\{0}.raw.jsonl" -f $commitEvent.job_id)
    $validation = Read-JsonFile -Path $validationPath
    Assert-True -Condition ([string]$validation.validated_result_sha256 -eq (Get-FileSha256 -Path $validatedPath)) `
        -Message "Validation report must hash its normalized result for $($commitEvent.job_id)."
    Assert-True -Condition ([string]$validation.raw_result_sha256 -eq (Get-FileSha256 -Path $rawPath)) `
        -Message "Validation report must hash its raw result for $($commitEvent.job_id)."
}

$mergedHashBeforeRewind = Get-FileSha256 -Path (Join-Path $alignmentDir 'merged\alignment.jsonl')
& (Join-Path $scriptDir 'reopen_alignment_from_job.ps1') -AlignmentDir $alignmentDir `
    -JobId 'batch-0002-job-000002' -Reason 'Synthetic test: reopen from the earliest affected committed job.' -Apply
$rewoundState = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
Assert-True -Condition ([int]$rewoundState.jp_next_index -eq 4) -Message 'Rewind should restore the JP cursor before job 2.'
Assert-True -Condition ([int]$rewoundState.cn_next_index -eq 4) -Message 'Rewind should restore the CN cursor before job 2.'
Assert-True -Condition ([int]$rewoundState.job_number -eq 2) -Message 'Rewind should reuse the invalidated job number.'
Assert-True -Condition (-not [bool]$rewoundState.current_job_id) -Message 'Rewind should leave state ready to create a replacement job.'
$revisionDirs = @(Get-ChildItem -LiteralPath (Join-Path $alignmentDir 'revisions') -Directory)
Assert-True -Condition ($revisionDirs.Count -eq 1) -Message 'Rewind should create one revision archive.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $revisionDirs[0].FullName 'revision.json') -PathType Leaf) `
    -Message 'Revision archive should contain a manifest.'

while ($true) {
    $replacementState = Read-JsonFile -Path (Join-Path $alignmentDir 'state.json')
    if ([bool]$replacementState.completed) { break }
    & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $alignmentDir -MaxJpParagraphs 0
    $replacementJob = Read-JsonFile -Path (Join-Path $alignmentDir 'current_job.json')
    $replacementLines = New-Object System.Collections.Generic.List[string]
    $replacementSeq = 1
    foreach ($jp in @($replacementJob.jp_required)) {
        $cnRange = Get-CnRangeForJpIndex -Index ([int]$jp.index)
        $replacementLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
            job_id = $replacementJob.job_id
            seq = $replacementSeq
            jp_start = [string]$jp.id
            jp_end = [string]$jp.id
            cn_start = 'self_cn-{0:0000}' -f $cnRange[0]
            cn_end = 'self_cn-{0:0000}' -f $cnRange[1]
            type = if ($cnRange[0] -ne $cnRange[1]) { '1:N' } else { '1:1' }
            disposition = 'keep'
            confidence = 0.99
            note = 'synthetic mapping'
        }))) | Out-Null
        $replacementSeq++
    }
    Write-Utf8NoBom -Path (Join-Path $alignmentDir 'current_result.jsonl') `
        -Text ((@($replacementLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
    Approve-SyntheticSemanticReview -AlignmentDir $alignmentDir
    & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $alignmentDir
}
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $alignmentDir
$externalFinalOutput = Join-Path $root 'external-final-output'
New-Item -ItemType Directory -Force -Path (Join-Path $externalFinalOutput 'tmp') | Out-Null
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $alignmentDir -OutputDir $externalFinalOutput
$mergedHashAfterRewind = Get-FileSha256 -Path (Join-Path $alignmentDir 'merged\alignment.jsonl')
$postRewindActivity = Get-JsonlRecords -Path (Join-Path $alignmentDir 'activity.jsonl')
Assert-True -Condition ($mergedHashBeforeRewind -eq $mergedHashAfterRewind) `
    -Message 'Rewinding and recreating jobs should reproduce the same merged mapping.'
Assert-True -Condition (@($postRewindActivity | Where-Object { $_.event -eq 'alignment_rewound' }).Count -eq 1) `
    -Message 'Rewind should append an alignment_rewound event.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $externalFinalOutput 'tmp\export\aligned.tsv') -PathType Leaf) `
    -Message 'Export should write aligned.tsv to the configured final output directory.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $externalFinalOutput ((Split-Path -Leaf $root) + '_aligned.txt')) -PathType Leaf) `
    -Message 'Export should write aligned_pairs.txt to the configured final output directory.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $externalFinalOutput 'tmp\export\merge-report.json') -PathType Leaf) `
    -Message 'Export should copy merge-report.json to the configured final output directory.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $externalFinalOutput -File).Count -eq 1 -and
    @(Get-ChildItem -LiteralPath $externalFinalOutput -Directory).Count -eq 1 -and
    (Test-Path -LiteralPath (Join-Path $externalFinalOutput 'tmp\export\aligned_cn.txt') -PathType Leaf)) `
    -Message 'The delivery root must contain only the bilingual TXT and the tmp directory.'

$negativeDir = Join-Path $root 'negative-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath -AlignmentDir $negativeDir -JpEndIndex 1 -CnEndIndex 1
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $negativeDir
$negativeJob = Read-JsonFile -Path (Join-Path $negativeDir 'current_job.json')
$badRecord = [ordered]@{
    job_id = $negativeJob.job_id
    seq = 1
    jp_start = 'self_jp-0001'
    jp_end = 'self_jp-0001'
    cn_start = 'self_cn-0001'
    cn_end = 'self_cn-0001'
    type = '1:N'
    disposition = 'keep'
    confidence = 0.99
    note = 'intentionally invalid type'
}
Write-Utf8NoBom -Path (Join-Path $negativeDir 'current_result.jsonl') -Text ((Convert-RecordToJsonLine -Record $badRecord) + "`r`n")
$negativePreflightRejected = $false
try { & (Join-Path $scriptDir 'review_alignment_job.ps1') -AlignmentDir $negativeDir }
catch { $negativePreflightRejected = ($_.Exception.Message -match 'Structural preflight failed') }
Assert-True -Condition $negativePreflightRejected -Message 'Review generation must reject structurally invalid mappings before semantic review.'
$rejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $negativeDir }
catch { $rejected = $true }
$negativeState = Read-JsonFile -Path (Join-Path $negativeDir 'state.json')
Assert-True -Condition $rejected -Message 'Invalid mapping type must be rejected.'
Assert-True -Condition ([int]$negativeState.jp_next_index -eq 1) -Message 'Rejected result must not move the JP cursor.'
Assert-True -Condition ([int]$negativeState.cn_next_index -eq 1) -Message 'Rejected result must not move the CN cursor.'
Assert-True -Condition ([bool]$negativeState.current_job_id) -Message 'Rejected job must remain current for correction.'
foreach ($attempt in 2..3) {
    $repeatedRejected = $false
    try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $negativeDir }
    catch { $repeatedRejected = $true }
    Assert-True -Condition $repeatedRejected -Message ("Repeated invalid result attempt {0} must be rejected." -f $attempt)
}
$negativeActivity = Get-JsonlRecords -Path (Join-Path $negativeDir 'activity.jsonl')
Assert-True -Condition (@($negativeActivity | Where-Object { $_.event -eq 'job_validation_failed' }).Count -eq 3) `
    -Message 'Three identical validation failures should be recorded before blocking.'
Assert-True -Condition (@($negativeActivity | Where-Object { $_.event -eq 'alignment_auto_blocked' }).Count -eq 1) `
    -Message 'The third identical validation failure should create one automatic block.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $negativeDir 'BLOCKED.md') -PathType Leaf) `
    -Message 'Automatic blocking should write BLOCKED.md.'
$negativeValidation = Read-JsonFile -Path (Join-Path $negativeDir ("results\{0}.validation.json" -f $negativeJob.job_id))
Assert-True -Condition ([int]$negativeValidation.failure_count -eq 3 -and [bool]$negativeValidation.auto_blocked) `
    -Message 'Validation report should record the blocking failure count and flag.'
$blockedRetryRejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $negativeDir }
catch { $blockedRetryRejected = ($_.Exception.Message -match 'blocked') }
Assert-True -Condition $blockedRetryRejected -Message 'A blocked job must reject another direct retry.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $negativeDir -ReplaceCurrent -ExtraCnCandidates 25
$negativeActivity = Get-JsonlRecords -Path (Join-Path $negativeDir 'activity.jsonl')
Assert-True -Condition (@(Get-ChildItem -LiteralPath (Join-Path $negativeDir 'results') -Filter '*.rejected-*.jsonl').Count -eq 1) -Message 'Replacing a failed job should archive its rejected result.'
Assert-True -Condition (@($negativeActivity | Where-Object { $_.event -eq 'job_validation_failed' }).Count -eq 3) -Message 'All repeated validation failures should be logged.'
Assert-True -Condition (@($negativeActivity | Where-Object { $_.event -eq 'job_replaced' }).Count -eq 1) -Message 'Failed job replacement should be logged.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $negativeDir 'BLOCKED.md') -PathType Leaf)) -Message 'Replacing a blocked job should clear the active BLOCKED.md.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath (Join-Path $negativeDir 'results') -Filter '*.blocked-*.md').Count -eq 1) -Message 'Replacing a blocked job should archive BLOCKED.md.'
$replacementEvent = @($negativeActivity | Where-Object { $_.event -eq 'job_replaced' })[0]
Assert-True -Condition ([bool]$replacementEvent.blocked_archived) -Message 'Job replacement should record the blocked archive.'

$adaptiveDir = Join-Path $root 'adaptive-cn-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath -AlignmentDir $adaptiveDir -JpEndIndex 1 -CnEndIndex 9
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $adaptiveDir -MaxJpParagraphs 0
$adaptiveJob = Read-JsonFile -Path (Join-Path $adaptiveDir 'current_job.json')
$adaptiveRecord = [ordered]@{
    job_id = $adaptiveJob.job_id
    seq = 1
    jp_start = 'self_jp-0001'
    jp_end = 'self_jp-0001'
    cn_start = 'self_cn-0001'
    cn_end = 'self_cn-0005'
    type = '1:N'
    disposition = 'keep'
    confidence = 0.99
    note = 'synthetic exhausted candidate buffer'
}
Write-Utf8NoBom -Path (Join-Path $adaptiveDir 'current_result.jsonl') -Text ((Convert-RecordToJsonLine -Record $adaptiveRecord) + "`r`n")
$adaptiveRejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $adaptiveDir }
catch { $adaptiveRejected = ($_.Exception.Message -match 'did not pass validation') }
Assert-True -Condition $adaptiveRejected -Message 'Exhausted CN candidate buffer should be rejected before automatic expansion.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $adaptiveDir -ReplaceCurrent
$adaptiveReplacement = Read-JsonFile -Path (Join-Path $adaptiveDir 'current_job.json')
$adaptiveEvents = Get-JsonlRecords -Path (Join-Path $adaptiveDir 'activity.jsonl')
Assert-True -Condition ([int]$adaptiveReplacement.extra_cn_candidates -eq 25) `
    -Message 'Automatic CN expansion should add 25 candidates after buffer exhaustion.'
Assert-True -Condition ([bool]$adaptiveReplacement.auto_cn_expansion) `
    -Message 'Replacement job should record automatic CN expansion.'
Assert-True -Condition (@($adaptiveReplacement.cn_candidates).Count -eq 9 -and [bool]$adaptiveReplacement.cn_candidates_reach_end) `
    -Message 'Automatic CN expansion should expose the remaining candidate range.'
Assert-True -Condition (@($adaptiveEvents | Where-Object { $_.event -eq 'job_replaced' -and [bool]$_.auto_cn_expansion }).Count -eq 1) `
    -Message 'Automatic CN expansion should be recorded in job_replaced.'

function Complete-OneSidedTailScenario {
    param(
        [string]$AlignmentDir,
        [int]$JpEndIndex,
        [int]$CnEndIndex,
        [string]$ExpectedTailMode
    )
    & (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
        -AlignmentDir $AlignmentDir -JpEndIndex $JpEndIndex -CnEndIndex $CnEndIndex
    $sawExpectedTail = $false
    while ($true) {
        $tailState = Read-JsonFile -Path (Join-Path $AlignmentDir 'state.json')
        if ([bool]$tailState.completed) { break }
        & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $AlignmentDir -MaxJpParagraphs 0
        $tailJob = Read-JsonFile -Path (Join-Path $AlignmentDir 'current_job.json')
        if ([string]$tailJob.mode -eq $ExpectedTailMode) { $sawExpectedTail = $true }
        Assert-True -Condition ($null -ne $tailJob.jp_required) -Message 'jp_required must serialize as an array, including in cn_tail mode.'
        Assert-True -Condition ($null -ne $tailJob.cn_candidates) -Message 'cn_candidates must serialize as an array, including in jp_tail mode.'

        $tailLines = New-Object System.Collections.Generic.List[string]
        $tailSeq = 1
        $jpRows = @($tailJob.jp_required)
        $cnRows = @($tailJob.cn_candidates)
        if ([string]$tailJob.mode -eq 'normal') {
            $tailLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
                job_id = $tailJob.job_id; seq = $tailSeq
                jp_start = [string]$jpRows[0].id; jp_end = [string]$jpRows[0].id
                cn_start = [string]$cnRows[0].id; cn_end = [string]$cnRows[0].id
                type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'tail setup mapping'
            }))) | Out-Null
            $tailSeq++
            foreach ($jp in @($jpRows | Select-Object -Skip 1)) {
                $tailLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
                    job_id = $tailJob.job_id; seq = $tailSeq
                    jp_start = [string]$jp.id; jp_end = [string]$jp.id
                    cn_start = $null; cn_end = $null
                    type = 'jp_only'; disposition = 'drop_non_body'; confidence = 0.99; note = 'synthetic one-sided row'
                }))) | Out-Null
                $tailSeq++
            }
        } elseif ([string]$tailJob.mode -eq 'jp_tail') {
            foreach ($jp in $jpRows) {
                $tailLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
                    job_id = $tailJob.job_id; seq = $tailSeq
                    jp_start = [string]$jp.id; jp_end = [string]$jp.id
                    cn_start = $null; cn_end = $null
                    type = 'jp_only'; disposition = 'drop_non_body'; confidence = 0.99; note = 'synthetic JP tail'
                }))) | Out-Null
                $tailSeq++
            }
        } else {
            foreach ($cn in $cnRows) {
                $tailLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
                    job_id = $tailJob.job_id; seq = $tailSeq
                    jp_start = $null; jp_end = $null
                    cn_start = [string]$cn.id; cn_end = [string]$cn.id
                    type = 'cn_only'; disposition = 'drop_non_body'; confidence = 0.99; note = 'synthetic CN tail'
                }))) | Out-Null
                $tailSeq++
            }
        }
        Write-Utf8NoBom -Path (Join-Path $AlignmentDir 'current_result.jsonl') `
            -Text ((@($tailLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
        Approve-SyntheticSemanticReview -AlignmentDir $AlignmentDir
        & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $AlignmentDir
    }
    Assert-True -Condition $sawExpectedTail -Message "Expected to exercise $ExpectedTailMode mode."
}

Complete-OneSidedTailScenario -AlignmentDir (Join-Path $root 'jp-tail-alignment') `
    -JpEndIndex 8 -CnEndIndex 1 -ExpectedTailMode 'jp_tail'
Complete-OneSidedTailScenario -AlignmentDir (Join-Path $root 'cn-tail-alignment') `
    -JpEndIndex 1 -CnEndIndex 9 -ExpectedTailMode 'cn_tail'

$limitedCnTailDir = Join-Path $root 'limited-cn-tail-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
    -AlignmentDir $limitedCnTailDir -JpEndIndex 1 -CnEndIndex 9
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $limitedCnTailDir -MaxJpParagraphs 0
$limitedCnNormalJob = Read-JsonFile -Path (Join-Path $limitedCnTailDir 'current_job.json')
$limitedCnNormalRecord = [ordered]@{
    job_id = $limitedCnNormalJob.job_id
    seq = 1
    jp_start = 'self_jp-0001'
    jp_end = 'self_jp-0001'
    cn_start = 'self_cn-0001'
    cn_end = 'self_cn-0001'
    type = '1:1'
    disposition = 'keep'
    confidence = 0.99
    note = 'synthetic prefix before limited CN tail'
}
Write-Utf8NoBom -Path (Join-Path $limitedCnTailDir 'current_result.jsonl') `
    -Text ((Convert-RecordToJsonLine -Record $limitedCnNormalRecord) + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $limitedCnTailDir
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $limitedCnTailDir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $limitedCnTailDir `
    -MaxJpParagraphs 0 -MaxCnTailParagraphs 3
$limitedCnTailJob = Read-JsonFile -Path (Join-Path $limitedCnTailDir 'current_job.json')
Assert-True -Condition ([string]$limitedCnTailJob.mode -eq 'cn_tail') `
    -Message 'A bounded CN tail request must still create cn_tail mode.'
Assert-True -Condition (@($limitedCnTailJob.cn_candidates).Count -eq 3 -and
    [string]$limitedCnTailJob.cn_candidates[0].id -eq 'self_cn-0002' -and
    [string]$limitedCnTailJob.cn_candidates[-1].id -eq 'self_cn-0004') `
    -Message 'CN tail paragraph limit must expose exactly the contiguous requested prefix.'
Assert-True -Condition ([int]$limitedCnTailJob.max_cn_tail_paragraphs -eq 3 -and
    [int]$limitedCnTailJob.cn_candidate_paragraph_limit -eq 3 -and
    -not [bool]$limitedCnTailJob.cn_candidates_reach_end) `
    -Message 'CN tail job must record its bound and leave later candidates for the next job.'

$newBookSourceDir = Join-Path $root 'new-book-source'
$newBookJp = Join-Path $newBookSourceDir 'new-book-jp.txt'
$newBookCn = Join-Path $newBookSourceDir 'new-book-cn.txt'
$testBooksDir = Join-Path $root 'books'
New-Item -ItemType Directory -Force -Path $newBookSourceDir | Out-Null
Write-Utf8NoBom -Path $newBookJp -Text "これはテストです。`r`n次の段落です。`r`n"
Write-Utf8NoBom -Path $newBookCn -Text "这是测试。`r`n这是下一段。`r`n"
$testFinalOutput = Join-Path $root 'final-output\selftest-book'
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'selftest-book' -TxtDir $newBookSourceDir `
    -OutputDir $testBooksDir -FinalOutputDir $testFinalOutput
$testBookRoot = Join-Path $testBooksDir 'selftest-book\tmp'
$testBookManifest = Read-JsonFile -Path (Join-Path $testBookRoot 'book.json')
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $testBookRoot 'START_PROMPT.txt') -PathType Leaf) `
    -Message 'New-book setup should generate a start prompt.'
Assert-True -Condition ([string]$testBookManifest.content_scope -eq 'novel_body_only') `
    -Message 'New-book setup should record the default body-only scope.'
Assert-True -Condition (@($testBookManifest.PSObject.Properties.Name) -contains 'run_id') `
    -Message 'New-book manifest should record the initialized run ID.'
Assert-True -Condition ([string]$testBookManifest.final_output_dir -eq [IO.Path]::GetFullPath($testFinalOutput)) `
    -Message 'New-book manifest should record the isolated final output directory.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath (Split-Path -Parent $testBookRoot) -File).Count -eq 0) `
    -Message 'Initialization must keep converted and frozen TXT files inside tmp.'
$defaultLayout = Get-AlignmentExportLayout -AlignmentDir ([string]$testBookManifest.alignment_dir)
Assert-True -Condition ($defaultLayout.OutputDir -eq $testFinalOutput -and
    (Split-Path -Leaf $defaultLayout.PairsPath) -eq 'selftest-book_aligned.txt') `
    -Message 'Default export must use the manifest output directory and project name.'
$renamedDestination = Get-AlignmentExportLayout -AlignmentDir ([string]$testBookManifest.alignment_dir) `
    -OutputDir (Join-Path $root 'unrelated-destination-name')
Assert-True -Condition ((Split-Path -Leaf $renamedDestination.PairsPath) -eq 'selftest-book_aligned.txt') `
    -Message 'The delivery name must come from book_id even when the output folder has another name.'

$pathRebaseFixture = Join-Path $root 'path-rebase-fixture'
$pathRebaseOldProject = Join-Path $pathRebaseFixture 'legacy-project'
$pathRebaseOldBookRoot = Join-Path $pathRebaseOldProject 'output\selftest-book'
$pathRebaseNewProject = Join-Path $pathRebaseFixture 'canonical-project'
$pathRebaseNewBookRoot = Join-Path $pathRebaseNewProject 'output\selftest-book'
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $pathRebaseOldBookRoot) | Out-Null
Copy-Item -LiteralPath (Join-Path $testBooksDir 'selftest-book') -Destination $pathRebaseOldBookRoot -Recurse
$pathRebaseJpSource = Join-Path $pathRebaseFixture 'missing-converted-source\new-book-jp.txt'
$pathRebaseCnSource = Join-Path $pathRebaseFixture 'missing-converted-source\new-book-cn.txt'
$pathRebaseManifestPath = Join-Path $pathRebaseOldBookRoot 'tmp\book.json'
$pathRebaseManifest = Read-JsonFile -Path $pathRebaseManifestPath
$pathRebaseManifest.book_root = $pathRebaseOldBookRoot
$pathRebaseManifest.input_dir = Join-Path $pathRebaseOldBookRoot 'tmp\input'
$pathRebaseManifest.working_dir = Join-Path $pathRebaseOldBookRoot 'tmp\working'
$pathRebaseManifest.blocks_path = Join-Path $pathRebaseOldBookRoot 'tmp\working\blocks.tsv'
$pathRebaseManifest.alignment_dir = Join-Path $pathRebaseOldBookRoot 'tmp\alignment'
$pathRebaseManifest.final_output_dir = $pathRebaseOldBookRoot
$pathRebaseManifest.jp_input.source_path = $pathRebaseJpSource
$pathRebaseManifest.cn_input.source_path = $pathRebaseCnSource
$pathRebaseManifest.jp_input.copied_path = Join-Path $pathRebaseOldBookRoot 'tmp\input\selftest-book_jp.txt'
$pathRebaseManifest.cn_input.copied_path = Join-Path $pathRebaseOldBookRoot 'tmp\input\selftest-book_cn.txt'
Write-JsonAtomic -Path $pathRebaseManifestPath -Value $pathRebaseManifest
$pathRebaseStatePath = Join-Path $pathRebaseOldBookRoot 'tmp\alignment\state.json'
$pathRebaseState = Read-JsonFile -Path $pathRebaseStatePath
$pathRebaseState.blocks_path = $pathRebaseManifest.blocks_path
$pathRebaseState.config_path = Join-Path $scriptDir 'alignment_config.json'
Write-JsonAtomic -Path $pathRebaseStatePath -Value $pathRebaseState
$pathRebaseOldHash = Get-FileSha256 -Path $pathRebaseManifestPath
Copy-Item -LiteralPath $pathRebaseOldBookRoot -Destination $pathRebaseNewBookRoot -Recurse
$pathRebaseNewAlignment = Join-Path $pathRebaseNewBookRoot 'tmp\alignment'
& (Join-Path $scriptDir 'rebase_alignment_paths.ps1') -AlignmentDir $pathRebaseNewAlignment `
    -ProjectRoot $pathRebaseNewProject
Assert-True -Condition ((Get-FileSha256 -Path $pathRebaseManifestPath) -eq $pathRebaseOldHash) `
    -Message 'Path-rebase dry-run must not alter the source book manifest.'
$pathRebaseApplyArgs = @{
    AlignmentDir = $pathRebaseNewAlignment
    ProjectRoot = $pathRebaseNewProject
    Apply = $true
}
& (Join-Path $scriptDir 'rebase_alignment_paths.ps1') @pathRebaseApplyArgs
$pathRebaseAppliedManifestPath = Join-Path $pathRebaseNewBookRoot 'tmp\book.json'
$pathRebaseAppliedManifest = Read-JsonFile -Path $pathRebaseAppliedManifestPath
$pathRebaseAppliedState = Read-JsonFile -Path (Join-Path $pathRebaseNewAlignment 'state.json')
Assert-True -Condition ([string]$pathRebaseAppliedManifest.project_dir -eq [IO.Path]::GetFullPath($scriptDir) -and
    [string]$pathRebaseAppliedManifest.book_root -eq [IO.Path]::GetFullPath($pathRebaseNewBookRoot) -and
    [string]$pathRebaseAppliedManifest.final_output_dir -eq [IO.Path]::GetFullPath($pathRebaseNewBookRoot) -and
    [string]$pathRebaseAppliedManifest.blocks_path -eq [IO.Path]::GetFullPath((Join-Path $pathRebaseNewBookRoot 'tmp\working\blocks.tsv')) -and
    [string]$pathRebaseAppliedState.config_path -eq [IO.Path]::GetFullPath((Join-Path $scriptDir 'alignment_config.json'))) `
    -Message 'Path rebase must separate the canonical output root from the shared pipeline directory.'
Assert-True -Condition ((Test-Path -LiteralPath $pathRebaseAppliedManifest.jp_input.source_path -PathType Leaf) -and
    (Test-Path -LiteralPath $pathRebaseAppliedManifest.cn_input.source_path -PathType Leaf) -and
    ([string]$pathRebaseAppliedManifest.jp_input.source_path -eq [string]$pathRebaseAppliedManifest.jp_input.copied_path) -and
    ([string]$pathRebaseAppliedManifest.cn_input.source_path -eq [string]$pathRebaseAppliedManifest.cn_input.copied_path) -and
    (Test-Path -LiteralPath (Join-Path $pathRebaseNewAlignment 'revisions') -PathType Container)) `
    -Message 'Path rebase must use hash-matching frozen source copies when converted sources are absent and write an audit revision.'

$explicitBookSourceDir = Join-Path $root 'explicit-book-source'
$explicitBookJp = Join-Path $explicitBookSourceDir 'explicit-book-jp.txt'
$explicitBookCn = Join-Path $explicitBookSourceDir 'explicit-book-cn.txt'
$explicitTestBooksDir = Join-Path $root 'explicit-books'
$explicitTestFinalOutput = Join-Path $root 'explicit-final-output\explicit-book'
New-Item -ItemType Directory -Force -Path $explicitBookSourceDir | Out-Null
Write-Utf8NoBom -Path $explicitBookJp -Text "これはテストです。`r`n"
Write-Utf8NoBom -Path $explicitBookCn -Text "这是测试。サグサグサグサグサグサグサグサグサグサグ`r`n"
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'explicit-book' -JpTxt $explicitBookJp -CnTxt $explicitBookCn `
    -OutputDir $explicitTestBooksDir -FinalOutputDir $explicitTestFinalOutput
$explicitBookRoot = Join-Path $explicitTestBooksDir 'explicit-book\tmp'
$explicitBookManifest = Read-JsonFile -Path (Join-Path $explicitBookRoot 'book.json')
$explicitBlocks = @(Import-Csv -Delimiter "`t" -LiteralPath ([string]$explicitBookManifest.blocks_path) -Encoding UTF8)
Assert-True -Condition (@($explicitBlocks | Where-Object { $_.Lang -eq 'JP' }).Count -eq 1) `
    -Message 'Explicit JP input should remain JP when CN contains kana.'
Assert-True -Condition (@($explicitBlocks | Where-Object { $_.Lang -eq 'CN' }).Count -eq 1) `
    -Message 'Explicit CN input should remain CN when it contains kana.'
$duplicateRejected = $false
try {
    & (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'selftest-book' -TxtDir $newBookSourceDir `
        -OutputDir $testBooksDir -FinalOutputDir $testFinalOutput
} catch { $duplicateRejected = $true }
Assert-True -Condition $duplicateRejected -Message 'New-book setup must reject an existing Book ID.'

$lookaheadDir = Join-Path $root 'jp-lookahead-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
    -AlignmentDir $lookaheadDir -JpEndIndex 4 -CnEndIndex 5
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $lookaheadDir -MaxJpParagraphs 0 -ExtraJpParagraphs 1
$lookaheadJob = Read-JsonFile -Path (Join-Path $lookaheadDir 'current_job.json')
Assert-True -Condition (@($lookaheadJob.jp_required).Count -eq 4) `
    -Message 'Extra JP paragraphs should be included in the current job.'
Assert-True -Condition ([int]$lookaheadJob.extra_jp_paragraphs -eq 1) `
    -Message 'Job metadata should record the JP lookahead count.'
$lookaheadLines = New-Object System.Collections.Generic.List[string]
$lookaheadSeq = 1
foreach ($jp in @($lookaheadJob.jp_required)) {
    $cnRange = Get-CnRangeForJpIndex -Index ([int]$jp.index)
    $lookaheadLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $lookaheadJob.job_id; seq = $lookaheadSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'self_cn-{0:0000}' -f $cnRange[0]; cn_end = 'self_cn-{0:0000}' -f $cnRange[1]
        type = if ($cnRange[0] -ne $cnRange[1]) { '1:N' } else { '1:1' }
        disposition = 'keep'; confidence = 0.99; note = 'JP lookahead synthetic mapping'
    }))) | Out-Null
    $lookaheadSeq++
}
Write-Utf8NoBom -Path (Join-Path $lookaheadDir 'current_result.jsonl') `
    -Text ((@($lookaheadLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $lookaheadDir
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $lookaheadDir
$lookaheadState = Read-JsonFile -Path (Join-Path $lookaheadDir 'state.json')
Assert-True -Condition ([int]$lookaheadState.jp_next_index -eq 5) `
    -Message 'Committing JP lookahead rows should consume them in the same job.'
Assert-True -Condition ([int]$lookaheadState.cn_next_index -eq 6) `
    -Message 'Lookahead synthetic mapping should advance the CN cursor.'

$migrationDir = Join-Path $root 'migration-alignment'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
    -AlignmentDir $migrationDir -JpEndIndex 4 -CnEndIndex 5
$migrationStatePath = Join-Path $migrationDir 'state.json'
$migrationState = Read-JsonFile -Path $migrationStatePath
$migrationState.toolchain[0].sha256 = ('0' * 64)
Write-JsonAtomic -Path $migrationStatePath -Value $migrationState
& (Join-Path $scriptDir 'migrate_alignment_toolchain.ps1') -AlignmentDir $migrationDir `
    -Reason 'Synthetic test: approve migration to the current tested toolchain.' -Apply
$migratedState = Read-JsonFile -Path $migrationStatePath
Assert-True -Condition ($null -ne $migratedState.toolchain_migration) `
    -Message 'Toolchain migration should be recorded in state.json.'
Assert-True -Condition ([string]$migratedState.toolchain[0].sha256 -eq (Get-FileSha256 -Path ([string]$migratedState.toolchain[0].path))) `
    -Message 'Migrated state should contain current toolchain hashes.'
$migrationActivity = Get-JsonlRecords -Path (Join-Path $migrationDir 'activity.jsonl')
Assert-True -Condition (@($migrationActivity | Where-Object { $_.event -eq 'toolchain_migrated' }).Count -eq 1) `
    -Message 'Toolchain migration should append an auditable event.'
$migrationRevisionDirs = @(Get-ChildItem -LiteralPath (Join-Path $migrationDir 'revisions') -Directory)
Assert-True -Condition ($migrationRevisionDirs.Count -eq 1) `
    -Message 'Toolchain migration should create one revision directory.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $migrationRevisionDirs[0].FullName 'state.before.json') -PathType Leaf) `
    -Message 'Toolchain migration should archive the previous state.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $migrationDir -MaxJpParagraphs 0 -ExtraJpParagraphs 1
$migrationJob = Read-JsonFile -Path (Join-Path $migrationDir 'current_job.json')
Assert-True -Condition (@($migrationJob.jp_required).Count -eq 4) `
    -Message 'A migrated alignment should accept the JP lookahead option.'
$migrationGuardRejected = $false
try {
    & (Join-Path $scriptDir 'migrate_alignment_toolchain.ps1') -AlignmentDir $migrationDir `
        -Reason 'Synthetic guard test with a current job.' -Apply
}
catch { $migrationGuardRejected = ($_.Exception.Message -match 'current job exists') }
Assert-True -Condition $migrationGuardRejected `
    -Message 'Toolchain migration must reject a non-empty current job.'

$invalidateMigrationDir = Join-Path $root 'invalidate-current-job-migration'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
    -AlignmentDir $invalidateMigrationDir -JpEndIndex 4 -CnEndIndex 5
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $invalidateMigrationDir
$invalidateStatePath = Join-Path $invalidateMigrationDir 'state.json'
$invalidateState = Read-JsonFile -Path $invalidateStatePath
$invalidateJob = Read-JsonFile -Path (Join-Path $invalidateMigrationDir 'current_job.json')
$invalidateJobId = [string]$invalidateJob.job_id
$invalidatePlanPath = Join-Path $invalidateMigrationDir 'current_result_plan.jsonl'
& (Join-Path $scriptDir 'new_alignment_result_plan.ps1') -AlignmentDir $invalidateMigrationDir -Apply
& (Join-Path $scriptDir 'new_alignment_candidate_draft.ps1') -AlignmentDir $invalidateMigrationDir
Write-JsonAtomic -Path (Join-Path $invalidateMigrationDir 'current_result_plan.expansion.json') -Value ([ordered]@{ schema_version = 1; synthetic = $true })
$invalidateResultPath = Join-Path $invalidateMigrationDir 'current_result.jsonl'
Write-Utf8NoBom -Path $invalidateResultPath -Text "stale current result`r`n"
$invalidateState.toolchain[0].sha256 = ('2' * 64)
Write-JsonAtomic -Path $invalidateStatePath -Value $invalidateState
& (Join-Path $scriptDir 'migrate_alignment_toolchain.ps1') -AlignmentDir $invalidateMigrationDir `
    -Reason 'Synthetic test: invalidate a current job after a core toolchain change.' `
    -InvalidateCurrentJob -Apply
$invalidatedState = Read-JsonFile -Path $invalidateStatePath
Assert-True -Condition (-not [bool]$invalidatedState.current_job_id) `
    -Message 'Unsafe toolchain migration should clear the invalidated current job.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $invalidateMigrationDir 'current_job.json') -PathType Leaf)) `
    -Message 'Invalidated migration should remove the active current_job.json.'
Assert-True -Condition (-not (Test-Path -LiteralPath $invalidateResultPath -PathType Leaf)) `
    -Message 'Invalidated migration should remove the active current_result.jsonl.'
$invalidateRevisionDirs = @(Get-ChildItem -LiteralPath (Join-Path $invalidateMigrationDir 'revisions') -Directory)
Assert-True -Condition ($invalidateRevisionDirs.Count -eq 1) `
    -Message 'Invalidating a current job should create one revision directory.'
$invalidatedJobDir = Join-Path $invalidateRevisionDirs[0].FullName 'invalidated_current_job'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $invalidatedJobDir 'current_job.json') -PathType Leaf) `
    -Message 'Invalidated migration should archive the active current job.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $invalidatedJobDir 'current_result.jsonl') -PathType Leaf) `
    -Message 'Invalidated migration should archive the active current result.'
Assert-True -Condition ((Test-Path -LiteralPath (Join-Path $invalidatedJobDir 'current_result_plan.jsonl') -PathType Leaf) -and
    (Test-Path -LiteralPath (Join-Path $invalidatedJobDir 'current_result_plan.expansion.json') -PathType Leaf) -and
    (Test-Path -LiteralPath (Join-Path $invalidatedJobDir 'current_candidate_draft.json') -PathType Leaf)) `
    -Message 'Invalidated migration should archive active plan and risk-index candidate artifacts.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $invalidatedJobDir ($invalidateJobId + '.json')) -PathType Leaf) `
    -Message 'Invalidated migration should archive the generated job descriptor.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $invalidateMigrationDir
$replacementJob = Read-JsonFile -Path (Join-Path $invalidateMigrationDir 'current_job.json')
Assert-True -Condition ([string]$replacementJob.job_id -eq $invalidateJobId) `
    -Message 'Invalidated migration should allow a same-number replacement job.'
$replacementLines = New-Object System.Collections.Generic.List[string]
$replacementSeq = 1
foreach ($jp in @($replacementJob.jp_required)) {
    $index = [int]$jp.index
    $replacementLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $replacementJob.job_id; seq = $replacementSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'self_cn-{0:0000}' -f $index; cn_end = 'self_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'replacement current job mapping'
    }))) | Out-Null
    $replacementSeq++
}
Write-Utf8NoBom -Path (Join-Path $invalidateMigrationDir 'current_result.jsonl') `
    -Text ((@($replacementLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $invalidateMigrationDir
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $invalidateMigrationDir
$invalidatedCommittedState = Read-JsonFile -Path $invalidateStatePath
Assert-True -Condition ([int]$invalidatedCommittedState.jp_next_index -eq 5) `
    -Message 'A replacement job should commit after invalidation migration.'
Assert-True -Condition ([int]$invalidatedCommittedState.cn_next_index -eq 5) `
    -Message 'A replacement result should advance the CN cursor after invalidation migration.'

$preserveMigrationDir = Join-Path $root 'preserve-current-job-migration'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $blocksPath -ConfigPath $configPath `
    -AlignmentDir $preserveMigrationDir -JpEndIndex 4 -CnEndIndex 5
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $preserveMigrationDir
$preservedJobPath = Join-Path $preserveMigrationDir 'current_job.json'
$preservedResultPath = Join-Path $preserveMigrationDir 'current_result.jsonl'
$preservedJob = Read-JsonFile -Path $preservedJobPath
$preservedLines = New-Object System.Collections.Generic.List[string]
$preservedSeq = 1
foreach ($jp in @($preservedJob.jp_required)) {
    $index = [int]$jp.index
    $preservedLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $preservedJob.job_id; seq = $preservedSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'self_cn-{0:0000}' -f $index; cn_end = 'self_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'preserved current job mapping'
    }))) | Out-Null
    $preservedSeq++
}
Write-Utf8NoBom -Path $preservedResultPath `
    -Text ((@($preservedLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
$preservedJobHash = Get-FileSha256 -Path $preservedJobPath
$preservedResultHash = Get-FileSha256 -Path $preservedResultPath
$preserveStatePath = Join-Path $preserveMigrationDir 'state.json'
$preserveState = Read-JsonFile -Path $preserveStatePath
@($preserveState.toolchain | Where-Object { $_.name -eq 'make_alignment_job.ps1' })[0].sha256 = ('0' * 64)
@($preserveState.toolchain | Where-Object { $_.name -eq 'commit_alignment_job.ps1' })[0].sha256 = ('1' * 64)
Write-JsonAtomic -Path $preserveStatePath -Value $preserveState
$unsafePreserveRejected = $false
try {
    & (Join-Path $scriptDir 'migrate_alignment_toolchain.ps1') -AlignmentDir $preserveMigrationDir `
        -Reason 'Synthetic unsafe migration guard.' -PreserveCurrentJob -Apply
}
catch { $unsafePreserveRejected = ($_.Exception.Message -match 'changed files include') }
Assert-True -Condition $unsafePreserveRejected `
    -Message 'Preserving a current job must reject validator or submitter changes.'

$preserveState = Read-JsonFile -Path $preserveStatePath
$commitEntry = @($preserveState.toolchain | Where-Object { $_.name -eq 'commit_alignment_job.ps1' })[0]
$commitEntry.sha256 = Get-FileSha256 -Path ([string]$commitEntry.path)
Write-JsonAtomic -Path $preserveStatePath -Value $preserveState
& (Join-Path $scriptDir 'migrate_alignment_toolchain.ps1') -AlignmentDir $preserveMigrationDir `
    -Reason 'Synthetic safe migration preserving a materialized job and result.' -PreserveCurrentJob -Apply
$preservedMigratedState = Read-JsonFile -Path $preserveStatePath
Assert-True -Condition ([string]$preservedMigratedState.current_job_id -eq [string]$preservedJob.job_id) `
    -Message 'Safe migration should retain the registered current job.'
Assert-True -Condition ((Get-FileSha256 -Path $preservedJobPath) -eq $preservedJobHash) `
    -Message 'Safe migration must not rewrite current_job.json.'
Assert-True -Condition ((Get-FileSha256 -Path $preservedResultPath) -eq $preservedResultHash) `
    -Message 'Safe migration must not rewrite current_result.jsonl.'
$preserveRevisionDirs = @(Get-ChildItem -LiteralPath (Join-Path $preserveMigrationDir 'revisions') -Directory)
Assert-True -Condition ($preserveRevisionDirs.Count -eq 1) `
    -Message 'Safe current-job migration should create one revision directory.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $preserveRevisionDirs[0].FullName 'current_job.before.json') -PathType Leaf) `
    -Message 'Safe migration should archive current_job.json.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $preserveRevisionDirs[0].FullName 'current_result.before.jsonl') -PathType Leaf) `
    -Message 'Safe migration should archive current_result.jsonl.'
Approve-SyntheticSemanticReview -AlignmentDir $preserveMigrationDir
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $preserveMigrationDir
$preservedCommittedState = Read-JsonFile -Path $preserveStatePath
Assert-True -Condition ([int]$preservedCommittedState.jp_next_index -eq 5) `
    -Message 'A preserved current job should commit after safe migration.'
Assert-True -Condition ([int]$preservedCommittedState.cn_next_index -eq 5) `
    -Message 'A preserved current result should advance the CN cursor after migration.'

$sourcePatchSourceDir = Join-Path $root 'source-patch-source'
$sourcePatchJp = Join-Path $sourcePatchSourceDir 'source-patch-jp.txt'
$sourcePatchCn = Join-Path $sourcePatchSourceDir 'source-patch-cn.txt'
$sourcePatchBooksDir = Join-Path $root 'source-patch-books'
$sourcePatchOutputDir = Join-Path $root 'source-patch-output\sourcepatch-book'
New-Item -ItemType Directory -Force -Path $sourcePatchSourceDir | Out-Null
$sourcePatchJpLines = @(for ($i = 1; $i -le 60; $i++) { "JP source patch paragraph $i です。" })
$sourcePatchCnLines = @(
    for ($i = 1; $i -le 60; $i++) {
        if ($i -ne 53) {
            if ($i -eq 52) { '"CN source patch paragraph 52。"' }
            else { "CN source patch paragraph $i。" }
        }
    }
)
Write-Utf8NoBom -Path $sourcePatchJp -Text (($sourcePatchJpLines -join "`r`n") + "`r`n")
Write-Utf8NoBom -Path $sourcePatchCn -Text (($sourcePatchCnLines -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'sourcepatch-book' `
    -JpTxt $sourcePatchJp -CnTxt $sourcePatchCn -OutputDir $sourcePatchBooksDir `
    -FinalOutputDir $sourcePatchOutputDir
$sourcePatchBookRoot = Join-Path $sourcePatchBooksDir 'sourcepatch-book\tmp'
$sourcePatchManifestPath = Join-Path $sourcePatchBookRoot 'book.json'
$sourcePatchManifest = Read-JsonFile -Path $sourcePatchManifestPath
$sourcePatchAlignment = [string]$sourcePatchManifest.alignment_dir
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment -MaxJpParagraphs 0
$sourcePatchFirstJob = Read-JsonFile -Path (Join-Path $sourcePatchAlignment 'current_job.json')
$sourcePatchFirstLines = New-Object System.Collections.Generic.List[string]
$sourcePatchSeq = 1
foreach ($jp in @($sourcePatchFirstJob.jp_required)) {
    $index = [int]$jp.index
    $sourcePatchFirstLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $sourcePatchFirstJob.job_id; seq = $sourcePatchSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'sourcepatch-book_cn-{0:0000}' -f $index
        cn_end = 'sourcepatch-book_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'source patch prefix mapping'
    }))) | Out-Null
    $sourcePatchSeq++
}
Write-Utf8NoBom -Path (Join-Path $sourcePatchAlignment 'current_result.jsonl') `
    -Text ((@($sourcePatchFirstLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $sourcePatchAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment
$sourcePatchCurrentJobPath = Join-Path $sourcePatchAlignment 'current_job.json'
$sourcePatchOldJob = Read-JsonFile -Path $sourcePatchCurrentJobPath
$sourcePatchOldJobId = [string]$sourcePatchOldJob.job_id
$sourcePatchStatePath = Join-Path $sourcePatchAlignment 'state.json'
$sourcePatchBeforeState = Read-JsonFile -Path $sourcePatchStatePath
$sourcePatchBeforeBlocksHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.blocks_path)
$sourcePatchBeforeInputHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.cn_input.copied_path)
$sourcePatchBeforeStateHash = Get-FileSha256 -Path $sourcePatchStatePath

$committedPatchRejected = $false
try {
    & (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
        -ForJpId 'sourcepatch-book_jp-0053' -BeforeCnId 'sourcepatch-book_cn-0050' `
        -Translation 'CN source patch paragraph 53。' -ApprovalReference 'self-test approval' `
        -Reason 'Synthetic guard: committed CN prefix must not change.'
} catch { $committedPatchRejected = ($_.Exception.Message -match 'must be uncommitted') }
Assert-True -Condition $committedPatchRejected `
    -Message 'A source patch must reject insertion into the committed CN prefix.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -ForJpId 'sourcepatch-book_jp-0053' -BeforeCnId 'sourcepatch-book_cn-0053' `
    -Translation 'CN source patch paragraph 53。' -ApprovalReference 'self-test approval' `
    -Reason 'Synthetic dry run for an approved missing translation.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchManifest.blocks_path)) -eq $sourcePatchBeforeBlocksHash) `
    -Message 'Source patch dry run must not change blocks.tsv.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchManifest.cn_input.copied_path)) -eq $sourcePatchBeforeInputHash) `
    -Message 'Source patch dry run must not change the frozen CN input.'
Assert-True -Condition ((Get-FileSha256 -Path $sourcePatchStatePath) -eq $sourcePatchBeforeStateHash) `
    -Message 'Source patch dry run must not change state.json.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -ForJpId 'sourcepatch-book_jp-0053' -BeforeCnId 'sourcepatch-book_cn-0053' `
    -Translation 'CN source patch paragraph 53。' -ApprovalReference 'self-test approval' `
    -Reason 'Synthetic approved missing translation.' -Apply
$sourcePatchAfterState = Read-JsonFile -Path $sourcePatchStatePath
$sourcePatchAfterManifest = Read-JsonFile -Path $sourcePatchManifestPath
$sourcePatchAfterBlocks = Get-BlocksData -BlocksPath ([string]$sourcePatchAfterManifest.blocks_path)
Assert-True -Condition ([int]$sourcePatchAfterState.jp_next_index -eq [int]$sourcePatchBeforeState.jp_next_index) `
    -Message 'Source patch must preserve the JP cursor.'
Assert-True -Condition ([int]$sourcePatchAfterState.cn_next_index -eq [int]$sourcePatchBeforeState.cn_next_index) `
    -Message 'Source patch must preserve the CN cursor.'
Assert-True -Condition ([int]$sourcePatchAfterState.cn_end_index -eq ([int]$sourcePatchBeforeState.cn_end_index + 1)) `
    -Message 'Source patch must extend the CN range by exactly one paragraph.'
Assert-True -Condition (-not [bool]$sourcePatchAfterState.current_job_id) `
    -Message 'Source patch must invalidate the materialized current job.'
Assert-True -Condition (-not (Test-Path -LiteralPath $sourcePatchCurrentJobPath -PathType Leaf)) `
    -Message 'Source patch must remove the obsolete current_job.json after archiving it.'
Assert-True -Condition ([string]$sourcePatchAfterBlocks.CN[52].Content -eq 'CN source patch paragraph 53。') `
    -Message 'Approved translation must appear at the requested CN position.'
Assert-True -Condition ([string]$sourcePatchAfterBlocks.CN[53].Content -eq 'CN source patch paragraph 54。') `
    -Message 'Existing CN tail must shift without content loss.'
Assert-True -Condition ([string]$sourcePatchAfterBlocks.CN[51].Content -eq 'CN source patch paragraph 52。') `
    -Message 'Legacy TSV quote wrappers must not alter retained CN content.'
Assert-True -Condition ([string]$sourcePatchAfterManifest.blocks_sha256 -eq (Get-FileSha256 -Path ([string]$sourcePatchAfterManifest.blocks_path))) `
    -Message 'book.json must record the revised blocks hash.'
Assert-True -Condition ([string]$sourcePatchAfterState.blocks_sha256 -eq [string]$sourcePatchAfterManifest.blocks_sha256) `
    -Message 'state.json and book.json must use the same revised blocks hash.'
$sourcePatchRevisions = @(Get-ChildItem -LiteralPath (Join-Path $sourcePatchAlignment 'revisions') -Directory -Filter 'source-patch-*' |
    Where-Object { $_.Name -notlike 'source-patch-revert-*' })
Assert-True -Condition ($sourcePatchRevisions.Count -eq 1) `
    -Message 'Source patch must create one revision archive.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $sourcePatchRevisions[0].FullName 'source-patch.json') -PathType Leaf) `
    -Message 'Source patch revision must contain its manifest.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $sourcePatchRevisions[0].FullName 'invalidated_current_job\current_job.json') -PathType Leaf) `
    -Message 'Source patch revision must archive the invalidated current job.'
$sourcePatchActivity = Get-JsonlRecords -Path (Join-Path $sourcePatchAlignment 'activity.jsonl')
Assert-True -Condition (@($sourcePatchActivity | Where-Object { $_.event -eq 'cn_source_patched' }).Count -eq 1) `
    -Message 'Source patch must append an auditable activity event.'

$sourcePatchAppliedStateHash = Get-FileSha256 -Path $sourcePatchStatePath
$sourcePatchAppliedBookHash = Get-FileSha256 -Path $sourcePatchManifestPath
$sourcePatchAppliedBlocksHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.blocks_path)
$sourcePatchAppliedInputHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.cn_input.copied_path)
$sourcePatchRevisionDir = $sourcePatchRevisions[0].FullName
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -RestoreRevisionDir $sourcePatchRevisionDir `
    -Reason 'Synthetic dry run for restoring an erroneous source patch.'
Assert-True -Condition ((Get-FileSha256 -Path $sourcePatchStatePath) -eq $sourcePatchAppliedStateHash) `
    -Message 'Source-patch restore dry run must not change state.json.'
Assert-True -Condition ((Get-FileSha256 -Path $sourcePatchManifestPath) -eq $sourcePatchAppliedBookHash) `
    -Message 'Source-patch restore dry run must not change book.json.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchManifest.blocks_path)) -eq $sourcePatchAppliedBlocksHash) `
    -Message 'Source-patch restore dry run must not change blocks.tsv.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchManifest.cn_input.copied_path)) -eq $sourcePatchAppliedInputHash) `
    -Message 'Source-patch restore dry run must not change the frozen CN input.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -RestoreRevisionDir $sourcePatchRevisionDir `
    -Reason 'Synthetic approved restore of an erroneous source patch.' -Apply
$sourcePatchRestoredState = Read-JsonFile -Path $sourcePatchStatePath
$sourcePatchRestoredManifest = Read-JsonFile -Path $sourcePatchManifestPath
$sourcePatchRestoredBlocks = Get-BlocksData -BlocksPath ([string]$sourcePatchRestoredManifest.blocks_path)
Assert-True -Condition ([int]$sourcePatchRestoredState.jp_next_index -eq [int]$sourcePatchBeforeState.jp_next_index) `
    -Message 'Source-patch restore must preserve the JP cursor.'
Assert-True -Condition ([int]$sourcePatchRestoredState.cn_next_index -eq [int]$sourcePatchBeforeState.cn_next_index) `
    -Message 'Source-patch restore must preserve the CN cursor.'
Assert-True -Condition ([int]$sourcePatchRestoredState.cn_end_index -eq [int]$sourcePatchBeforeState.cn_end_index) `
    -Message 'Source-patch restore must restore the previous CN range.'
Assert-True -Condition ([string]$sourcePatchRestoredManifest.blocks_sha256 -eq $sourcePatchBeforeBlocksHash) `
    -Message 'Source-patch restore must restore book.json blocks hash.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchRestoredManifest.blocks_path)) -eq $sourcePatchBeforeBlocksHash) `
    -Message 'Source-patch restore must restore blocks.tsv.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$sourcePatchRestoredManifest.cn_input.copied_path)) -eq $sourcePatchBeforeInputHash) `
    -Message 'Source-patch restore must restore the frozen CN input.'
Assert-True -Condition (@($sourcePatchRestoredState.PSObject.Properties.Name) -notcontains 'source_revisions') `
    -Message 'Source-patch restore must remove the reverted source revision from state.json.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath (Join-Path $sourcePatchAlignment 'revisions') -Directory -Filter 'source-patch-revert-*').Count -eq 1) `
    -Message 'Source-patch restore must create one recovery archive.'
$sourcePatchActivity = Get-JsonlRecords -Path (Join-Path $sourcePatchAlignment 'activity.jsonl')
Assert-True -Condition (@($sourcePatchActivity | Where-Object { $_.event -eq 'source_patch_reverted' }).Count -eq 1) `
    -Message 'Source-patch restore must append an auditable activity event.'

# Reapply the synthetic patch so the remainder of this scenario verifies the replacement-job path.
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -ForJpId 'sourcepatch-book_jp-0053' -BeforeCnId 'sourcepatch-book_cn-0053' `
    -Translation 'CN source patch paragraph 53。' -ApprovalReference 'self-test approval' `
    -Reason 'Synthetic approved missing translation after restore.' -Apply
$sourcePatchAfterState = Read-JsonFile -Path $sourcePatchStatePath
$sourcePatchAfterManifest = Read-JsonFile -Path $sourcePatchManifestPath
$sourcePatchAfterBlocks = Get-BlocksData -BlocksPath ([string]$sourcePatchAfterManifest.blocks_path)
$sourcePatchRevisions = @(Get-ChildItem -LiteralPath (Join-Path $sourcePatchAlignment 'revisions') -Directory -Filter 'source-patch-*' |
    Where-Object { $_.Name -notlike 'source-patch-revert-*' })
Assert-True -Condition ($sourcePatchRevisions.Count -eq 2) `
    -Message 'Reapplying after source-patch restore must preserve both source-patch archives.'

# An approved correction changes one uncommitted frozen CN paragraph in place.
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment
$correctionBeforeState = Read-JsonFile -Path $sourcePatchStatePath
$correctionBeforeBookHash = Get-FileSha256 -Path $sourcePatchManifestPath
$correctionBeforeBlocksHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.blocks_path)
$correctionBeforeInputHash = Get-FileSha256 -Path ([string]$sourcePatchManifest.cn_input.copied_path)
$correctionText = 'CN source patch paragraph 53 with a confirmed ending。'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -ForJpId 'sourcepatch-book_jp-0053' -CorrectionCnId 'sourcepatch-book_cn-0053' `
    -ExpectedCnText 'CN source patch paragraph 53。' -Translation $correctionText `
    -ApprovalReference 'Synthetic explicit approval of the exact corrected text.' `
    -Reason 'Synthetic correction of an existing uncommitted CN source paragraph.'
Assert-True -Condition ((Get-FileSha256 -Path $sourcePatchManifest.blocks_path) -eq $correctionBeforeBlocksHash) `
    -Message 'CN correction dry run must not change blocks.tsv.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -ForJpId 'sourcepatch-book_jp-0053' -CorrectionCnId 'sourcepatch-book_cn-0053' `
    -ExpectedCnText 'CN source patch paragraph 53。' -Translation $correctionText `
    -ApprovalReference 'Synthetic explicit approval of the exact corrected text.' `
    -Reason 'Synthetic correction of an existing uncommitted CN source paragraph.' -Apply
$correctionAfterState = Read-JsonFile -Path $sourcePatchStatePath
$correctionAfterBook = Read-JsonFile -Path $sourcePatchManifestPath
$correctionAfterBookHash = Get-FileSha256 -Path $sourcePatchManifestPath
$correctionAfterBlocks = Get-BlocksData -BlocksPath ([string]$correctionAfterBook.blocks_path)
$correctionAfterBlocksHash = Get-FileSha256 -Path ([string]$correctionAfterBook.blocks_path)
$correctionAfterInputHash = Get-FileSha256 -Path ([string]$correctionAfterBook.cn_input.copied_path)
$correctionRevision = @(Get-ChildItem -LiteralPath (Join-Path $sourcePatchAlignment 'revisions') -Directory -Filter 'source-patch-*' |
    Where-Object { $_.Name -notlike 'source-patch-revert-*' } | Sort-Object Name -Descending)[0]
Assert-True -Condition ([int]$correctionAfterBlocks.CN.Count -eq [int]$sourcePatchAfterBlocks.CN.Count -and
    [int]$correctionAfterState.cn_end_index -eq [int]$correctionBeforeState.cn_end_index -and
    [int]$correctionAfterState.cn_next_index -eq [int]$correctionBeforeState.cn_next_index -and
    [string]$correctionAfterBlocks.CN[52].Content -eq $correctionText) `
    -Message 'CN correction must change only the approved paragraph and preserve indices and cursors.'
$correctionManifest = Read-JsonFile -Path (Join-Path $correctionRevision.FullName 'source-patch.json')
Assert-True -Condition ([string]$correctionManifest.source_revision.patch_mode -eq 'user_approved_cn_text_correction' -and
    [string]$correctionManifest.source_revision.corrected_cn_id -eq 'sourcepatch-book_cn-0053' -and
    [string]$correctionManifest.source_revision.expected_cn_text_sha256 -eq (Get-TestStringSha256 'CN source patch paragraph 53。') -and
    [string]$correctionManifest.source_revision.corrected_cn_text_sha256 -eq (Get-TestStringSha256 $correctionText)) `
    -Message 'CN correction revision must record the exact old and approved text hashes.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -RestoreRevisionDir $correctionRevision.FullName -Reason 'Synthetic correction rollback dry run.'
Assert-True -Condition ((Get-FileSha256 -Path $sourcePatchManifestPath) -eq $correctionAfterBookHash -and
    (Get-FileSha256 -Path ([string]$correctionAfterBook.blocks_path)) -eq $correctionAfterBlocksHash -and
    (Get-FileSha256 -Path ([string]$correctionAfterBook.cn_input.copied_path)) -eq $correctionAfterInputHash) `
    -Message 'CN correction restore dry run must leave book.json intact.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $sourcePatchAlignment `
    -RestoreRevisionDir $correctionRevision.FullName -Reason 'Synthetic approved correction rollback.' -Apply
$correctionRestoredBlocks = Get-BlocksData -BlocksPath ([string](Read-JsonFile -Path $sourcePatchManifestPath).blocks_path)
Assert-True -Condition ([string]$correctionRestoredBlocks.CN[52].Content -eq 'CN source patch paragraph 53。' -and
    [int]$correctionRestoredBlocks.CN.Count -eq [int]$correctionAfterBlocks.CN.Count) `
    -Message 'CN correction rollback must restore the exact prior text without changing paragraph count.'

& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment
$sourcePatchReplacementJob = Read-JsonFile -Path $sourcePatchCurrentJobPath
Assert-True -Condition ([string]$sourcePatchReplacementJob.job_id -eq $sourcePatchOldJobId) `
    -Message 'Source patch should recreate the invalidated job number.'
$sourcePatchReplacementLines = New-Object System.Collections.Generic.List[string]
$sourcePatchSeq = 1
foreach ($jp in @($sourcePatchReplacementJob.jp_required)) {
    $index = [int]$jp.index
    $sourcePatchReplacementLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $sourcePatchReplacementJob.job_id; seq = $sourcePatchSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'sourcepatch-book_cn-{0:0000}' -f $index
        cn_end = 'sourcepatch-book_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'source patch replacement mapping'
    }))) | Out-Null
    $sourcePatchSeq++
}
Write-Utf8NoBom -Path (Join-Path $sourcePatchAlignment 'current_result.jsonl') `
    -Text ((@($sourcePatchReplacementLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $sourcePatchAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $sourcePatchAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $sourcePatchAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $sourcePatchAlignment -OutputDir $sourcePatchOutputDir
$sourcePatchMergeReport = Read-JsonFile -Path (Join-Path $sourcePatchAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$sourcePatchMergeReport.valid) `
    -Message 'A source-patched run must pass final merge validation.'
Assert-True -Condition ([int]$sourcePatchMergeReport.cn_ids -eq 60) `
    -Message 'A source-patched run must cover the revised CN range.'
Assert-True -Condition ([int]$sourcePatchMergeReport.review_mappings -eq 0) `
    -Message 'A source-patched run must finish without review mappings.'

$multiPatchSourceDir = Join-Path $root 'multi-source-patch-source'
$multiPatchJp = Join-Path $multiPatchSourceDir 'multi-source-patch-jp.txt'
$multiPatchCn = Join-Path $multiPatchSourceDir 'multi-source-patch-cn.txt'
$multiPatchBooksDir = Join-Path $root 'multi-source-patch-books'
$multiPatchOutputDir = Join-Path $root 'multi-source-patch-output\multipatch-book'
New-Item -ItemType Directory -Force -Path $multiPatchSourceDir | Out-Null
$multiPatchJpLines = @(for ($i = 1; $i -le 8; $i++) { "JP multi patch paragraph $i です。" })
$multiPatchCnLines = @(
    for ($i = 1; $i -le 8; $i++) {
        if ($i -notin @(4, 5, 7)) { "CN multi patch paragraph $i。" }
    }
)
Write-Utf8NoBom -Path $multiPatchJp -Text (($multiPatchJpLines -join "`r`n") + "`r`n")
Write-Utf8NoBom -Path $multiPatchCn -Text (($multiPatchCnLines -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'multipatch-book' `
    -JpTxt $multiPatchJp -CnTxt $multiPatchCn -OutputDir $multiPatchBooksDir `
    -FinalOutputDir $multiPatchOutputDir
$multiPatchBookRoot = Join-Path $multiPatchBooksDir 'multipatch-book\tmp'
$multiPatchManifest = Read-JsonFile -Path (Join-Path $multiPatchBookRoot 'book.json')
$multiPatchAlignment = [string]$multiPatchManifest.alignment_dir
$multiPatchStatePath = Join-Path $multiPatchAlignment 'state.json'

& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $multiPatchAlignment
$multiPatchPrePatchStateHash = Get-FileSha256 -Path $multiPatchStatePath
$multiPatchPrePatchBlocksHash = Get-FileSha256 -Path ([string]$multiPatchManifest.blocks_path)
$multiPatchGroupsJson = @(
    [ordered]@{ for_jp_ids = @('multipatch-book_jp-0004', 'multipatch-book_jp-0005'); before_cn_id = 'multipatch-book_cn-0004'; translations = @('CN multi patch paragraph 4。', 'CN multi patch paragraph 5。') }
    [ordered]@{ for_jp_ids = @('multipatch-book_jp-0007'); before_cn_id = 'multipatch-book_cn-0005'; translations = @('CN multi patch paragraph 7。') }
) | ConvertTo-Json -Depth 8 -Compress

$mismatchedMultiPatchRejected = $false
try {
    & (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
        -ForJpIds @('multipatch-book_jp-0004', 'multipatch-book_jp-0005') `
        -BeforeCnId 'multipatch-book_cn-0004' -Translations @('CN multi patch paragraph 4。') `
        -ApprovalReference 'self-test approval' -Reason 'Synthetic mismatched multi-patch arrays.'
} catch { $mismatchedMultiPatchRejected = ($_.Exception.Message -match 'same number') }
Assert-True -Condition $mismatchedMultiPatchRejected `
    -Message 'Multi-paragraph source patch must reject mismatched JP and translation counts.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
    -PatchGroupsJson $multiPatchGroupsJson `
    -ApprovalReference 'self-test approval for two non-contiguous groups' `
    -Reason 'Synthetic atomic multi-gap source patch.'
Assert-True -Condition ((Get-FileSha256 -Path $multiPatchStatePath) -eq $multiPatchPrePatchStateHash) `
    -Message 'Multi-gap source patch dry-run must not change state.json.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$multiPatchManifest.blocks_path)) -eq $multiPatchPrePatchBlocksHash) `
    -Message 'Multi-gap source patch dry-run must not change blocks.tsv.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
    -PatchGroupsJson $multiPatchGroupsJson `
    -ApprovalReference 'self-test approval for two non-contiguous groups' `
    -Reason 'Synthetic atomic multi-gap source patch.' -Apply
$multiPatchAfterState = Read-JsonFile -Path $multiPatchStatePath
$multiPatchAfterManifest = Read-JsonFile -Path (Join-Path $multiPatchBookRoot 'book.json')
$multiPatchAfterBlocks = Get-BlocksData -BlocksPath ([string]$multiPatchAfterManifest.blocks_path)
Assert-True -Condition ([int]$multiPatchAfterState.cn_end_index -eq 8) `
    -Message 'Multi-paragraph source patch must extend the CN range by the patch count.'
Assert-True -Condition ([string]$multiPatchAfterBlocks.CN[3].Content -eq 'CN multi patch paragraph 4。') `
    -Message 'First approved multi-patch translation must retain its order.'
Assert-True -Condition ([string]$multiPatchAfterBlocks.CN[4].Content -eq 'CN multi patch paragraph 5。') `
    -Message 'Second approved multi-patch translation must retain its order.'
Assert-True -Condition ([string]$multiPatchAfterBlocks.CN[5].Content -eq 'CN multi patch paragraph 6。') `
    -Message 'Existing CN paragraph between the two gaps must retain its relative position.'
Assert-True -Condition ([string]$multiPatchAfterBlocks.CN[6].Content -eq 'CN multi patch paragraph 7。') `
    -Message 'Second non-contiguous gap translation must be inserted at its own boundary.'
Assert-True -Condition ([int]$multiPatchAfterState.cn_end_index -eq 8) `
    -Message 'Multi-gap transaction must add the total inserted paragraph count once.'
$multiPatchRevision = @(Get-ChildItem -LiteralPath (Join-Path $multiPatchAlignment 'revisions') -Directory -Filter 'source-patch-*')[0]
$multiPatchRevisionManifest = Read-JsonFile -Path (Join-Path $multiPatchRevision.FullName 'source-patch.json')
Assert-True -Condition ([string]$multiPatchRevisionManifest.source_revision.patch_mode -eq 'multi_gap_transaction') `
    -Message 'Source-patch manifest must identify one multi-gap transaction.'
Assert-True -Condition ([int]$multiPatchRevisionManifest.source_revision.inserted_cn_count -eq 3) `
    -Message 'Source-patch manifest must record the total insertion count across all groups.'
Assert-True -Condition (@($multiPatchRevisionManifest.source_revision.patch_groups).Count -eq 2) `
    -Message 'Source-patch manifest must record both non-contiguous insertion groups.'
Assert-True -Condition (@((Get-ChildItem -LiteralPath (Join-Path $multiPatchAlignment 'revisions') -Directory -Filter 'source-patch-*')).Count -eq 1) `
    -Message 'Both groups must be archived in one source-patch revision.'
$multiPatchRevisionPath = $multiPatchRevision.FullName
$multiPatchAppliedStateHash = Get-FileSha256 -Path $multiPatchStatePath
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
    -RestoreRevisionDir $multiPatchRevisionPath -Reason 'Synthetic multi-gap restore dry-run.'
Assert-True -Condition ((Get-FileSha256 -Path $multiPatchStatePath) -eq $multiPatchAppliedStateHash) `
    -Message 'Multi-gap restore dry-run must leave the applied state unchanged.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
    -RestoreRevisionDir $multiPatchRevisionPath -Reason 'Synthetic multi-gap restore regression.' -Apply
$multiPatchRestoredState = Read-JsonFile -Path $multiPatchStatePath
Assert-True -Condition ([int]$multiPatchRestoredState.cn_end_index -eq 5 -and $null -eq $multiPatchRestoredState.current_job_id) `
    -Message 'Multi-gap restore must atomically restore the pre-patch paragraph count and clear current job.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $multiPatchAlignment `
    -PatchGroupsJson $multiPatchGroupsJson `
    -ApprovalReference 'self-test approval for two non-contiguous groups after restore' `
    -Reason 'Synthetic atomic multi-gap source patch after restore regression.' -Apply

& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $multiPatchAlignment
$multiPatchJob = Read-JsonFile -Path (Join-Path $multiPatchAlignment 'current_job.json')
$multiPatchLines = New-Object System.Collections.Generic.List[string]
$multiPatchSeq = 1
foreach ($jp in @($multiPatchJob.jp_required)) {
    $index = [int]$jp.index
    $multiPatchLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $multiPatchJob.job_id; seq = $multiPatchSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'multipatch-book_cn-{0:0000}' -f $index
        cn_end = 'multipatch-book_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'multi source patch mapping'
    }))) | Out-Null
    $multiPatchSeq++
}
Write-Utf8NoBom -Path (Join-Path $multiPatchAlignment 'current_result.jsonl') `
    -Text ((@($multiPatchLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $multiPatchAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $multiPatchAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $multiPatchAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $multiPatchAlignment -OutputDir $multiPatchOutputDir
$multiPatchMergeReport = Read-JsonFile -Path (Join-Path $multiPatchAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$multiPatchMergeReport.valid -and [int]$multiPatchMergeReport.review_mappings -eq 0) `
    -Message 'A multi-paragraph source-patched run must complete and merge without reviews.'

$internalPatchSourceDir = Join-Path $root 'internal-source-patch-source'
$internalPatchJp = Join-Path $internalPatchSourceDir 'internal-source-patch-jp.txt'
$internalPatchCn = Join-Path $internalPatchSourceDir 'internal-source-patch-cn.txt'
$internalPatchBooksDir = Join-Path $root 'internal-source-patch-books'
$internalPatchOutputDir = Join-Path $root 'internal-source-patch-output\internalpatch-book'
New-Item -ItemType Directory -Force -Path $internalPatchSourceDir | Out-Null
$internalPatchJpLines = @(for ($i = 1; $i -le 8; $i++) { "JP internal patch paragraph $i です。" })
$internalPatchCnLines = @(
    'CN internal patch paragraph 1。'
    'CN internal patch paragraph 2。'
    'CN internal patch paragraph 3。CN internal patch paragraph 5。'
    'CN internal patch paragraph 6。'
    'CN internal patch paragraph 7。'
    'CN internal patch paragraph 8。'
)
Write-Utf8NoBom -Path $internalPatchJp -Text (($internalPatchJpLines -join "`r`n") + "`r`n")
Write-Utf8NoBom -Path $internalPatchCn -Text (($internalPatchCnLines -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'internalpatch-book' `
    -JpTxt $internalPatchJp -CnTxt $internalPatchCn -OutputDir $internalPatchBooksDir `
    -FinalOutputDir $internalPatchOutputDir
$internalPatchBookRoot = Join-Path $internalPatchBooksDir 'internalpatch-book\tmp'
$internalPatchManifestPath = Join-Path $internalPatchBookRoot 'book.json'
$internalPatchManifest = Read-JsonFile -Path $internalPatchManifestPath
$internalPatchAlignment = [string]$internalPatchManifest.alignment_dir
$internalPatchStatePath = Join-Path $internalPatchAlignment 'state.json'
$internalPatchBlocksPath = [string]$internalPatchManifest.blocks_path
$internalPatchInputPath = [string]$internalPatchManifest.cn_input.copied_path
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $internalPatchAlignment
$internalPatchCurrentJob = Read-JsonFile -Path (Join-Path $internalPatchAlignment 'current_job.json')
$internalPatchOldJobId = [string]$internalPatchCurrentJob.job_id

$internalSplitMismatchRejected = $false
try {
    & (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $internalPatchAlignment `
        -ForJpId 'internalpatch-book_jp-0004' -Translation 'CN internal patch paragraph 4。' `
        -SplitCnId 'internalpatch-book_cn-0003' -ExpectedCnPrefix 'CN internal patch paragraph 3。' `
        -ExpectedCnSuffix 'incorrect suffix' -ApprovalReference 'Synthetic internal split approval.' `
        -Reason 'Synthetic invalid internal paragraph boundary.'
} catch { $internalSplitMismatchRejected = ($_.Exception.Message -match 'exactly reproduce') }
Assert-True -Condition $internalSplitMismatchRejected `
    -Message 'Internal source patch must reject a prefix/suffix pair that does not exactly reproduce the frozen paragraph.'

$internalBeforeStateHash = Get-FileSha256 -Path $internalPatchStatePath
$internalBeforeBlocksHash = Get-FileSha256 -Path $internalPatchBlocksPath
$internalBeforeInputHash = Get-FileSha256 -Path $internalPatchInputPath
$internalPatchParameters = @{
    AlignmentDir = $internalPatchAlignment
    ForJpId = 'internalpatch-book_jp-0004'
    Translation = 'CN internal patch paragraph 4。'
    SplitCnId = 'internalpatch-book_cn-0003'
    ExpectedCnPrefix = 'CN internal patch paragraph 3。'
    ExpectedCnSuffix = 'CN internal patch paragraph 5。'
    ApprovalReference = 'Synthetic user approval of the translation and exact internal boundary.'
    Reason = 'Synthetic translation missing inside one physical CN paragraph.'
}
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') @internalPatchParameters
Assert-True -Condition ((Get-FileSha256 -Path $internalPatchStatePath) -eq $internalBeforeStateHash) `
    -Message 'Internal source-patch dry run must not change state.json.'
Assert-True -Condition ((Get-FileSha256 -Path $internalPatchBlocksPath) -eq $internalBeforeBlocksHash) `
    -Message 'Internal source-patch dry run must not change blocks.tsv.'
Assert-True -Condition ((Get-FileSha256 -Path $internalPatchInputPath) -eq $internalBeforeInputHash) `
    -Message 'Internal source-patch dry run must not change the frozen CN input.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') @internalPatchParameters -Apply
$internalAfterState = Read-JsonFile -Path $internalPatchStatePath
$internalAfterManifest = Read-JsonFile -Path $internalPatchManifestPath
$internalAfterBlocks = Get-BlocksData -BlocksPath ([string]$internalAfterManifest.blocks_path)
Assert-True -Condition ([int]$internalAfterState.cn_end_index -eq 8 -and -not $internalAfterState.current_job_id) `
    -Message 'Internal source patch must add one translation plus one split paragraph and invalidate the current job.'
Assert-True -Condition (
    [string]$internalAfterBlocks.CN[2].Content -eq 'CN internal patch paragraph 3。' -and
    [string]$internalAfterBlocks.CN[3].Content -eq 'CN internal patch paragraph 4。' -and
    [string]$internalAfterBlocks.CN[4].Content -eq 'CN internal patch paragraph 5。' -and
    [string]$internalAfterBlocks.CN[5].Content -eq 'CN internal patch paragraph 6。'
) -Message 'Internal source patch must preserve prefix and suffix around the approved translation in exact order.'
$internalPatchRevision = @(Get-ChildItem -LiteralPath (Join-Path $internalPatchAlignment 'revisions') -Directory -Filter 'source-patch-*' |
    Where-Object { $_.Name -notlike 'source-patch-revert-*' })[0]
$internalRevisionManifest = Read-JsonFile -Path (Join-Path $internalPatchRevision.FullName 'source-patch.json')
Assert-True -Condition (
    [string]$internalRevisionManifest.source_revision.patch_mode -eq 'internal_paragraph_split' -and
    [int]$internalRevisionManifest.source_revision.inserted_cn_count -eq 1 -and
    [int]$internalRevisionManifest.source_revision.cn_paragraph_delta -eq 2 -and
    [string]$internalRevisionManifest.source_revision.split_cn_id -eq 'internalpatch-book_cn-0003'
) -Message 'Internal source-patch revision must distinguish translation count, paragraph delta, and split target.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $internalPatchAlignment `
    -RestoreRevisionDir $internalPatchRevision.FullName -Reason 'Synthetic internal source-patch restore dry run.'
Assert-True -Condition ([int](Read-JsonFile -Path $internalPatchStatePath).cn_end_index -eq 8) `
    -Message 'Internal source-patch restore dry run must not change the active state.'
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $internalPatchAlignment `
    -RestoreRevisionDir $internalPatchRevision.FullName -Reason 'Synthetic approved internal source-patch restore.' -Apply
$internalRestoredState = Read-JsonFile -Path $internalPatchStatePath
$internalRestoredManifest = Read-JsonFile -Path $internalPatchManifestPath
$internalRestoredBlocks = Get-BlocksData -BlocksPath ([string]$internalRestoredManifest.blocks_path)
Assert-True -Condition ([int]$internalRestoredState.cn_end_index -eq 6 -and
    [string]$internalRestoredBlocks.CN[2].Content -eq 'CN internal patch paragraph 3。CN internal patch paragraph 5。') `
    -Message 'Internal source-patch restore must recover the exact original merged paragraph.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') @internalPatchParameters -Apply
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $internalPatchAlignment
$internalReplacementJob = Read-JsonFile -Path (Join-Path $internalPatchAlignment 'current_job.json')
Assert-True -Condition ([string]$internalReplacementJob.job_id -eq $internalPatchOldJobId) `
    -Message 'Internal source patch must regenerate the invalidated job number.'
$internalResultLines = New-Object System.Collections.Generic.List[string]
for ($i = 1; $i -le 8; $i++) {
    $internalResultLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $internalReplacementJob.job_id; seq = $i
        jp_start = 'internalpatch-book_jp-{0:0000}' -f $i
        jp_end = 'internalpatch-book_jp-{0:0000}' -f $i
        cn_start = 'internalpatch-book_cn-{0:0000}' -f $i
        cn_end = 'internalpatch-book_cn-{0:0000}' -f $i
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'internal source patch mapping'
    }))) | Out-Null
}
Write-Utf8NoBom -Path (Join-Path $internalPatchAlignment 'current_result.jsonl') `
    -Text ((@($internalResultLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $internalPatchAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $internalPatchAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $internalPatchAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $internalPatchAlignment -OutputDir $internalPatchOutputDir
$internalMergeReport = Read-JsonFile -Path (Join-Path $internalPatchAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$internalMergeReport.valid -and [int]$internalMergeReport.review_mappings -eq 0) `
    -Message 'An internal source-patched run must complete and merge without reviews.'

$bulkPatchSourceDir = Join-Path $root 'bulk-source-patch-source'
$bulkPatchJp = Join-Path $bulkPatchSourceDir 'bulk-source-patch-jp.txt'
$bulkPatchCn = Join-Path $bulkPatchSourceDir 'bulk-source-patch-cn.txt'
$bulkPatchBooksDir = Join-Path $root 'bulk-source-patch-books'
$bulkPatchOutputDir = Join-Path $root 'bulk-source-patch-output\bulkpatch-book'
New-Item -ItemType Directory -Force -Path $bulkPatchSourceDir | Out-Null
$bulkPatchJpLines = @(for ($i = 1; $i -le 15; $i++) { "JP bulk patch paragraph $i です。" })
$bulkPatchCnLines = @(for ($i = 13; $i -le 15; $i++) { "CN bulk patch paragraph $i。" })
Write-Utf8NoBom -Path $bulkPatchJp -Text (($bulkPatchJpLines -join "`r`n") + "`r`n")
Write-Utf8NoBom -Path $bulkPatchCn -Text (($bulkPatchCnLines -join "`r`n") + "`r`n")
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'bulkpatch-book' `
    -JpTxt $bulkPatchJp -CnTxt $bulkPatchCn -OutputDir $bulkPatchBooksDir `
    -FinalOutputDir $bulkPatchOutputDir
$bulkPatchBookRoot = Join-Path $bulkPatchBooksDir 'bulkpatch-book\tmp'
$bulkPatchManifest = Read-JsonFile -Path (Join-Path $bulkPatchBookRoot 'book.json')
$bulkPatchAlignment = [string]$bulkPatchManifest.alignment_dir
$bulkPatchStatePath = Join-Path $bulkPatchAlignment 'state.json'
& (Join-Path $scriptDir 'new_cn_translation_draft.ps1') -AlignmentDir $bulkPatchAlignment `
    -JpStartId 'bulkpatch-book_jp-0001' -JpEndId 'bulkpatch-book_jp-0012' `
    -BeforeCnId 'bulkpatch-book_cn-0001'
$bulkDraftPath = Join-Path $bulkPatchOutputDir 'tmp\bulk-translation\cn-translation-draft-jp-0001-0012.jsonl'
$bulkDraftRecords = @(Get-JsonlRecords -Path $bulkDraftPath)
Assert-True -Condition ($bulkDraftRecords.Count -eq 12) `
    -Message 'Bulk translation draft must contain one record per JP paragraph.'
Assert-True -Condition ([string]$bulkDraftRecords[0].jp_text -eq $bulkPatchJpLines[0] -and [string]$bulkDraftRecords[0].jp_sha256 -match '^[0-9a-f]{64}$') `
    -Message 'Bulk translation draft must preserve the Japanese comparison text and its hash.'
Assert-True -Condition (@($bulkDraftRecords | Where-Object { -not [string]::IsNullOrEmpty([string]$_.cn_translation) }).Count -eq 0) `
    -Message 'A new bulk translation draft must not invent unreviewed translations.'
for ($i = 0; $i -lt $bulkDraftRecords.Count; $i++) {
    $bulkDraftRecords[$i].cn_translation = "CN bulk patch paragraph $($i + 1)。"
}
Write-Utf8NoBom -Path $bulkDraftPath `
    -Text ((@($bulkDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$bulkOriginalJpText = [string]$bulkDraftRecords[0].jp_text
$bulkDraftRecords[0].jp_text = 'tampered Japanese comparison text'
Write-Utf8NoBom -Path $bulkDraftPath `
    -Text ((@($bulkDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$bulkTamperedDraftHash = Get-FileSha256 -Path $bulkDraftPath
$bulkJpTamperRejected = $false
try {
    & (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $bulkPatchAlignment `
        -DraftPath $bulkDraftPath -ApprovedDraftSha256 $bulkTamperedDraftHash `
        -BeforeCnId 'bulkpatch-book_cn-0001' -ApprovalReference 'Synthetic approval cannot authorize JP tampering.' `
        -Reason 'Synthetic bulk translation JP integrity guard.'
} catch { $bulkJpTamperRejected = ($_.Exception.Message -match 'JP text changed') }
Assert-True -Condition $bulkJpTamperRejected `
    -Message 'Bulk source patch must reject modified Japanese comparison text even when its file hash is supplied.'
$bulkDraftRecords[0].jp_text = $bulkOriginalJpText
Write-Utf8NoBom -Path $bulkDraftPath `
    -Text ((@($bulkDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$bulkDraftHash = Get-FileSha256 -Path $bulkDraftPath
$bulkBeforeStateHash = Get-FileSha256 -Path $bulkPatchStatePath
$bulkBeforeBlocksHash = Get-FileSha256 -Path ([string]$bulkPatchManifest.blocks_path)
$bulkBeforeInputHash = Get-FileSha256 -Path ([string]$bulkPatchManifest.cn_input.copied_path)
$bulkHashRejected = $false
try {
    & (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $bulkPatchAlignment `
        -DraftPath $bulkDraftPath -ApprovedDraftSha256 ('0' * 64) `
        -BeforeCnId 'bulkpatch-book_cn-0001' -ApprovalReference 'Synthetic user approval.' `
        -Reason 'Synthetic bulk translation draft hash guard.'
} catch { $bulkHashRejected = ($_.Exception.Message -match 'user-approved hash') }
Assert-True -Condition $bulkHashRejected `
    -Message 'Bulk source patch must reject a draft whose hash was not approved.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $bulkPatchAlignment `
    -DraftPath $bulkDraftPath -ApprovedDraftSha256 $bulkDraftHash `
    -BeforeCnId 'bulkpatch-book_cn-0001' -ApprovalReference 'Synthetic user approval of the exact draft hash.' `
    -Reason 'Synthetic bulk source patch dry run.'
Assert-True -Condition ((Get-FileSha256 -Path $bulkPatchStatePath) -eq $bulkBeforeStateHash) `
    -Message 'Bulk source patch dry run must not change state.json.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$bulkPatchManifest.blocks_path)) -eq $bulkBeforeBlocksHash) `
    -Message 'Bulk source patch dry run must not change blocks.tsv.'
Assert-True -Condition ((Get-FileSha256 -Path ([string]$bulkPatchManifest.cn_input.copied_path)) -eq $bulkBeforeInputHash) `
    -Message 'Bulk source patch dry run must not change the frozen CN input.'

& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') -AlignmentDir $bulkPatchAlignment `
    -DraftPath $bulkDraftPath -ApprovedDraftSha256 $bulkDraftHash `
    -BeforeCnId 'bulkpatch-book_cn-0001' -ApprovalReference 'Synthetic user approval of the exact draft hash.' `
    -Reason 'Synthetic approved bulk translation source patch.' -Apply
$bulkPatchAfterState = Read-JsonFile -Path $bulkPatchStatePath
$bulkPatchAfterManifest = Read-JsonFile -Path (Join-Path $bulkPatchBookRoot 'book.json')
$bulkPatchAfterBlocks = Get-BlocksData -BlocksPath ([string]$bulkPatchAfterManifest.blocks_path)
Assert-True -Condition ([int]$bulkPatchAfterState.cn_end_index -eq 15) `
    -Message 'Bulk source patch must extend the CN range by the approved draft count.'
Assert-True -Condition ([string]$bulkPatchAfterBlocks.CN[0].Content -eq 'CN bulk patch paragraph 1。' -and [string]$bulkPatchAfterBlocks.CN[12].Content -eq 'CN bulk patch paragraph 13。') `
    -Message 'Bulk source patch must insert every approved translation and shift the old CN tail once.'
$bulkPatchRevision = @(Get-ChildItem -LiteralPath (Join-Path $bulkPatchAlignment 'revisions') -Directory -Filter 'source-patch-*')[0]
$bulkPatchRevisionManifest = Read-JsonFile -Path (Join-Path $bulkPatchRevision.FullName 'source-patch.json')
Assert-True -Condition ([string]$bulkPatchRevisionManifest.source_revision.patch_mode -eq 'bulk_translation_draft') `
    -Message 'Bulk source-patch revision must identify its patch mode.'
Assert-True -Condition ([string]$bulkPatchRevisionManifest.source_revision.approved_draft_sha256 -eq $bulkDraftHash) `
    -Message 'Bulk source-patch revision must record the approved draft hash.'
Assert-True -Condition ((Get-FileSha256 -Path (Join-Path $bulkPatchRevision.FullName 'approved-translation-draft.jsonl')) -eq $bulkDraftHash) `
    -Message 'Bulk source-patch revision must archive the exact approved bilingual draft.'

& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $bulkPatchAlignment
$bulkPatchJob = Read-JsonFile -Path (Join-Path $bulkPatchAlignment 'current_job.json')
$bulkPatchLines = New-Object System.Collections.Generic.List[string]
$bulkPatchSeq = 1
foreach ($jp in @($bulkPatchJob.jp_required)) {
    $index = [int]$jp.index
    $bulkPatchLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $bulkPatchJob.job_id; seq = $bulkPatchSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'bulkpatch-book_cn-{0:0000}' -f $index
        cn_end = 'bulkpatch-book_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'bulk source patch mapping'
    }))) | Out-Null
    $bulkPatchSeq++
}
Write-Utf8NoBom -Path (Join-Path $bulkPatchAlignment 'current_result.jsonl') `
    -Text ((@($bulkPatchLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $bulkPatchAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $bulkPatchAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $bulkPatchAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $bulkPatchAlignment -OutputDir $bulkPatchOutputDir
$bulkPatchMergeReport = Read-JsonFile -Path (Join-Path $bulkPatchAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$bulkPatchMergeReport.valid -and [int]$bulkPatchMergeReport.review_mappings -eq 0) `
    -Message 'A bulk source-patched run must complete and merge without reviews.'

$prepareFixtureRoot = Join-Path $root 'prepare-new-book-fixture'
$prepareFixtureInput = Join-Path $prepareFixtureRoot 'input'
$prepareFixturePipeline = Join-Path $prepareFixtureRoot 'TXT对照生成'
New-Item -ItemType Directory -Force -Path $prepareFixtureInput, $prepareFixturePipeline | Out-Null
$prepareScript = Join-Path $prepareFixtureRoot 'prepare_new_book.ps1'
Copy-Item -LiteralPath (Join-Path $projectRoot 'prepare_new_book.ps1') -Destination $prepareScript

$mockConverter = @'
param(
    [string[]]$InputPath,
    [string]$OutputDir,
    [string]$CalibreConfigDir,
    [switch]$NoMerge
)
$ErrorActionPreference = 'Stop'
$bookOutputDir = Split-Path -Parent (Split-Path -Parent $OutputDir)
foreach ($source in $InputPath) {
    $copy = Join-Path $bookOutputDir ([IO.Path]::GetFileName($source))
    if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) {
        throw "Source ebook was not copied before conversion: $copy"
    }
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash) {
        throw "Source ebook copy differs before conversion: $copy"
    }
}
New-Item -ItemType Directory -Force -Path $OutputDir, $CalibreConfigDir | Out-Null
[IO.File]::WriteAllText((Join-Path $OutputDir 'fixture_jp.txt'), "これは準備テストです。`r`n", [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $OutputDir 'fixture_cn.txt'), "这是准备测试。`r`n", [Text.UTF8Encoding]::new($false))
'@
Write-Utf8NoBom -Path (Join-Path $prepareFixtureRoot 'convert_ebook_to_txt.ps1') -Text ($mockConverter + "`r`n")

$mockInitializer = @'
param(
    [string]$BookId,
    [string]$TxtDir,
    [string]$OutputDir,
    [string]$FinalOutputDir,
    [switch]$IncludeAfterword
)
$bookRoot = Join-Path $OutputDir $BookId
$tmpDir = Join-Path $bookRoot 'tmp'
New-Item -ItemType Directory -Force -Path $tmpDir | Out-Null
$manifest = [ordered]@{
    book_id = $BookId
    final_output_dir = $FinalOutputDir
    txt_dir = $TxtDir
}
[IO.File]::WriteAllText((Join-Path $tmpDir 'book.json'), ($manifest | ConvertTo-Json), [Text.UTF8Encoding]::new($false))
[IO.File]::WriteAllText((Join-Path $tmpDir 'START_PROMPT.txt'), "开始处理书籍：$BookId`r`n", [Text.UTF8Encoding]::new($false))
'@
Write-Utf8NoBom -Path (Join-Path $prepareFixturePipeline 'new_alignment_book.ps1') -Text ($mockInitializer + "`r`n")

$prepareJpSource = Join-Path $prepareFixtureInput 'original-jp.azw3'
$prepareCnSource = Join-Path $prepareFixtureInput 'original-cn.epub'
Write-Utf8NoBom -Path $prepareJpSource -Text 'synthetic jp ebook bytes'
Write-Utf8NoBom -Path $prepareCnSource -Text 'synthetic cn ebook bytes'
$prepareJpHash = Get-FileSha256 -Path $prepareJpSource
$prepareCnHash = Get-FileSha256 -Path $prepareCnSource
& $prepareScript -BookId 'prepare-copy-test' -JpEbook $prepareJpSource -CnEbook $prepareCnSource
$preparedOutput = Join-Path $prepareFixtureRoot 'output\prepare-copy-test'
$preparedJpCopy = Join-Path $preparedOutput 'original-jp.azw3'
$preparedCnCopy = Join-Path $preparedOutput 'original-cn.epub'
Assert-True -Condition (Test-Path -LiteralPath $prepareJpSource -PathType Leaf) `
    -Message 'New-book preparation must not move or delete the JP source ebook.'
Assert-True -Condition (Test-Path -LiteralPath $prepareCnSource -PathType Leaf) `
    -Message 'New-book preparation must not move or delete the CN source ebook.'
Assert-True -Condition ((Get-FileSha256 -Path $preparedJpCopy) -eq $prepareJpHash) `
    -Message 'The JP ebook copy in the book output root must match its source.'
Assert-True -Condition ((Get-FileSha256 -Path $preparedCnCopy) -eq $prepareCnHash) `
    -Message 'The CN ebook copy in the book output root must match its source.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath (Join-Path $preparedOutput 'tmp\source') -File -Filter '*.txt').Count -eq 2) `
    -Message 'Conversion must still write exactly two TXT files under the book tmp directory.'
Assert-True -Condition ((Test-Path -LiteralPath (Join-Path $preparedOutput 'tmp\book.json') -PathType Leaf) -and
    (Test-Path -LiteralPath (Join-Path $preparedOutput 'tmp\START_PROMPT.txt') -PathType Leaf)) `
    -Message 'New-book preparation must store book state and the start prompt under the unified output book root.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $preparedOutput -File).Count -eq 2 -and
    @(Get-ChildItem -LiteralPath $preparedOutput -Directory).Count -eq 1 -and
    (Test-Path -LiteralPath (Join-Path $preparedOutput 'tmp\calibre-config') -PathType Container)) `
    -Message 'Preparation must keep only the two original ebooks at the root and every process directory in tmp.'

$conflictBookId = 'prepare-copy-conflict'
$conflictOutput = Join-Path $prepareFixtureRoot ("output\{0}" -f $conflictBookId)
$conflictConverted = Join-Path $conflictOutput 'tmp\source'
New-Item -ItemType Directory -Force -Path $conflictConverted | Out-Null
Write-Utf8NoBom -Path (Join-Path $conflictConverted 'fixture_jp.txt') -Text "これは競合テストです。`r`n"
Write-Utf8NoBom -Path (Join-Path $conflictConverted 'fixture_cn.txt') -Text "这是冲突测试。`r`n"
Write-Utf8NoBom -Path (Join-Path $conflictOutput 'original-jp.azw3') -Text 'different destination bytes'
$copyConflictRejected = $false
try {
    & $prepareScript -BookId $conflictBookId -ReuseConvertedTxt `
        -JpEbook $prepareJpSource -CnEbook $prepareCnSource
} catch {
    $copyConflictRejected = ($_.Exception.Message -match 'Refusing to overwrite')
}
Assert-True -Condition $copyConflictRejected `
    -Message 'New-book preparation must reject an existing same-name ebook with different content.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $conflictOutput 'original-cn.epub'))) `
    -Message 'Ebook collision preflight must prevent a partial second copy.'
Assert-True -Condition ((Get-Content -Raw -LiteralPath (Join-Path $conflictOutput 'original-jp.azw3')) -eq 'different destination bytes') `
    -Message 'Ebook collision handling must not overwrite the existing file.'

$converterTestRoot = Join-Path $root 'ebook-converter-tests'
$converterScript = Join-Path $projectRoot 'convert_ebook_to_txt.ps1'
$epub3Fixture = Join-Path $converterTestRoot 'epub3-title-ruby.epub'
$epub3Output = Join-Path $converterTestRoot 'epub3-title-ruby.txt'
$epub3Calibre = Join-Path $converterTestRoot 'epub3-calibre-config'
Write-Epub3TitleFixture -Path $epub3Fixture
$epub3FixtureHash = Get-FileSha256 -Path $epub3Fixture
& $converterScript -InputPath $epub3Fixture -OutputFile $epub3Output -CalibreConfigDir $epub3Calibre
$epub3Text = Get-Content -Raw -LiteralPath $epub3Output -Encoding UTF8
Assert-True -Condition ($epub3Text.Contains('第一章')) `
    -Message 'EPUB3 navigation-backed title missing from the body must be recovered.'
Assert-True -Condition ($epub3Text.Contains('妖精') -and -not $epub3Text.Contains('ようせい')) `
    -Message 'EPUB3 title preprocessing must preserve ruby base text and remove Japanese pronunciation text.'
Assert-True -Condition ((Get-FileSha256 -Path $epub3Fixture) -eq $epub3FixtureHash) `
    -Message 'EPUB title preprocessing must not modify the source EPUB.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $epub3Calibre -File -Filter 'preprocessed-*.epub' -ErrorAction SilentlyContinue).Count -eq 0) `
    -Message 'Temporary preprocessed EPUB3 files must be removed after conversion.'

$imageHeadingFixture = Join-Path $converterTestRoot 'epub3-image-heading.epub'
$imageHeadingOutput = Join-Path $converterTestRoot 'epub3-image-heading.txt'
$imageHeadingCalibre = Join-Path $converterTestRoot 'image-heading-calibre-config'
Write-Epub3ImageHeadingFixture -Path $imageHeadingFixture
$imageHeadingFixtureHash = Get-FileSha256 -Path $imageHeadingFixture
& $converterScript -InputPath $imageHeadingFixture -OutputFile $imageHeadingOutput -CalibreConfigDir $imageHeadingCalibre
$imageHeadingText = Get-Content -Raw -LiteralPath $imageHeadingOutput -Encoding UTF8
$beforeHeadingIndex = $imageHeadingText.IndexOf('章題前の本文です。')
$recoveredHeadingIndex = $imageHeadingText.LastIndexOf('二章　画像だけの章題ですか？')
$afterHeadingIndex = $imageHeadingText.IndexOf('妖精章題後の本文です。')
Assert-True -Condition ([regex]::Matches($imageHeadingText, [regex]::Escape('二章　画像だけの章題ですか？')).Count -eq 2) `
    -Message 'The synthetic EPUB must contain one navigation title plus one recovered body heading.'
Assert-True -Condition ($beforeHeadingIndex -ge 0 -and $beforeHeadingIndex -lt $recoveredHeadingIndex -and $recoveredHeadingIndex -lt $afterHeadingIndex) `
    -Message 'A recovered image heading must be inserted at its navigation anchor, not merely at the start of the XHTML body.'
Assert-True -Condition ($imageHeadingText.Contains('妖精') -and -not $imageHeadingText.Contains('ようせい')) `
    -Message 'Image-heading preprocessing must preserve ruby base text and remove Japanese pronunciation text.'
Assert-True -Condition ((Get-FileSha256 -Path $imageHeadingFixture) -eq $imageHeadingFixtureHash) `
    -Message 'Image-heading preprocessing must not modify the source EPUB.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $imageHeadingCalibre -File -Filter 'preprocessed-*.epub' -ErrorAction SilentlyContinue).Count -eq 0) `
    -Message 'Temporary image-heading EPUB files must be removed after conversion.'
Assert-True -Condition ([regex]::Matches($imageHeadingText, [regex]::Escape('序章　整页图片标题')).Count -eq 2) `
    -Message 'A navigation title targeting a whole image-only XHTML document must be recovered into the body.'

$explicitImageHeadingFixture = Join-Path $converterTestRoot 'epub3-explicit-image-heading.epub'
$explicitImageHeadingMap = Join-Path $converterTestRoot 'epub3-explicit-image-heading.title-recovery.json'
$explicitImageHeadingOutput = Join-Path $converterTestRoot 'epub3-explicit-image-heading.txt'
$explicitImageHeadingCalibre = Join-Path $converterTestRoot 'explicit-image-heading-calibre-config'
Write-Epub3ExplicitImageHeadingFixture -Path $explicitImageHeadingFixture -MapPath $explicitImageHeadingMap
$explicitImageHeadingFixtureHash = Get-FileSha256 -Path $explicitImageHeadingFixture
& $converterScript -InputPath $explicitImageHeadingFixture -OutputFile $explicitImageHeadingOutput `
    -CalibreConfigDir $explicitImageHeadingCalibre -TitleRecoveryMapPath $explicitImageHeadingMap
$explicitImageHeadingText = Get-Content -Raw -LiteralPath $explicitImageHeadingOutput -Encoding UTF8
$explicitBeforeHeadingIndex = $explicitImageHeadingText.IndexOf('章題前の本文です。')
$explicitRecoveredHeadingIndex = $explicitImageHeadingText.IndexOf('二章　画像だけの章題ですか？')
$explicitAfterHeadingIndex = $explicitImageHeadingText.IndexOf('章題後の本文です。')
Assert-True -Condition ([regex]::Matches($explicitImageHeadingText, [regex]::Escape('二章　画像だけの章題ですか？')).Count -eq 1) `
    -Message 'An explicit title recovery map must inject one heading for a unique image target.'
Assert-True -Condition ($explicitBeforeHeadingIndex -ge 0 -and
    $explicitBeforeHeadingIndex -lt $explicitRecoveredHeadingIndex -and
    $explicitRecoveredHeadingIndex -lt $explicitAfterHeadingIndex) `
    -Message 'An explicit image title must be inserted at the image position.'
Assert-True -Condition ((Get-FileSha256 -Path $explicitImageHeadingFixture) -eq $explicitImageHeadingFixtureHash) `
    -Message 'Explicit title recovery must not modify the source EPUB.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $explicitImageHeadingCalibre -File -Filter 'preprocessed-*.epub' -ErrorAction SilentlyContinue).Count -eq 0) `
    -Message 'Temporary explicit-title recovery EPUB files must be removed after conversion.'

$badExplicitImageHeadingMap = Join-Path $converterTestRoot 'epub3-explicit-image-heading.bad.title-recovery.json'
$badExplicitMap = Read-JsonFile -Path $explicitImageHeadingMap
$badExplicitMap.epub_sha256 = ('0' * 64)
Write-JsonAtomic -Path $badExplicitImageHeadingMap -Value $badExplicitMap
$badExplicitRejected = $false
try {
    & $converterScript -InputPath $explicitImageHeadingFixture `
        -OutputFile (Join-Path $converterTestRoot 'epub3-explicit-image-heading.bad.txt') `
        -CalibreConfigDir (Join-Path $converterTestRoot 'explicit-image-heading-bad-calibre-config') `
        -TitleRecoveryMapPath $badExplicitImageHeadingMap
}
catch {
    $badExplicitRejected = $_.Exception.Message -match 'different EPUB'
}
Assert-True -Condition $badExplicitRejected `
    -Message 'An explicit title recovery map must reject an EPUB hash mismatch.'

$ncxFixture = Join-Path $converterTestRoot 'book-structure-title-ruby.epub'
$ncxOutput = Join-Path $converterTestRoot 'book-structure-title-ruby.txt'
$ncxCalibre = Join-Path $converterTestRoot 'ncx-calibre-config'
Write-NcxBookStructureFixture -Path $ncxFixture
$ncxFixtureHash = Get-FileSha256 -Path $ncxFixture
& $converterScript -InputPath $ncxFixture -OutputFile $ncxOutput -CalibreConfigDir $ncxCalibre
$ncxText = Get-Content -Raw -LiteralPath $ncxOutput -Encoding UTF8
Assert-True -Condition ([regex]::Matches($ncxText, [regex]::Escape('妖精的漂流生活')).Count -eq 1) `
    -Message 'The NCX-backed Section010 title missing from its body must be recovered exactly once.'
Assert-True -Condition ([regex]::Matches($ncxText, [regex]::Escape('妖精笔记')).Count -eq 1) `
    -Message 'A title already present in the XHTML body must not be duplicated.'
Assert-True -Condition (-not $ncxText.Contains('章节二part2')) `
    -Message 'An internal XHTML title that does not match its NCX label must not leak into TXT output.'
Assert-True -Condition ($ncxText.Contains('妖精') -and -not $ncxText.Contains('ようせい')) `
    -Message 'NCX title preprocessing must preserve ruby base text and remove Japanese pronunciation text.'
Assert-True -Condition ((Get-FileSha256 -Path $ncxFixture) -eq $ncxFixtureHash) `
    -Message 'Book-structure title preprocessing must not modify the source EPUB.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $ncxCalibre -File -Filter 'preprocessed-*.epub' -ErrorAction SilentlyContinue).Count -eq 0) `
    -Message 'Temporary preprocessed NCX EPUB files must be removed after conversion.'

$ncxTocFixture = Join-Path $converterTestRoot 'ncx-toc-link-expansion.epub'
$ncxTocOutput = Join-Path $converterTestRoot 'ncx-toc-link-expansion.txt'
$ncxTocCalibre = Join-Path $converterTestRoot 'ncx-toc-link-calibre-config'
Write-NcxTocLinkExpansionFixture -Path $ncxTocFixture
$ncxTocFixtureHash = Get-FileSha256 -Path $ncxTocFixture
& $converterScript -InputPath $ncxTocFixture -OutputFile $ncxTocOutput -CalibreConfigDir $ncxTocCalibre
$ncxTocText = Get-Content -Raw -LiteralPath $ncxTocOutput -Encoding UTF8
Assert-True -Condition ($ncxTocText.Contains('目次') -and $ncxTocText.Contains('目标章节')) `
    -Message 'Traditional NCX TOC link text must remain in the converted TXT.'
Assert-True -Condition ([regex]::Matches($ncxTocText, [regex]::Escape('唯一正文展开标记。')).Count -eq 1) `
    -Message 'Traditional NCX TOC links must not cause the target body to be expanded at the TOC position.'
Assert-True -Condition ((Get-FileSha256 -Path $ncxTocFixture) -eq $ncxTocFixtureHash) `
    -Message 'Traditional NCX TOC preprocessing must not modify the source EPUB.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $ncxTocCalibre -File -Filter 'preprocessed-*.epub' -ErrorAction SilentlyContinue).Count -eq 0) `
    -Message 'Temporary traditional NCX TOC EPUB files must be removed after conversion.'

$ncxEmptyLabelFixture = Join-Path $converterTestRoot 'ncx-empty-nav-label.epub'
$ncxEmptyLabelOutput = Join-Path $converterTestRoot 'ncx-empty-nav-label.txt'
$ncxEmptyLabelCalibre = Join-Path $converterTestRoot 'ncx-empty-label-calibre-config'
Write-NcxEmptyLabelFixture -Path $ncxEmptyLabelFixture
$ncxEmptyLabelFixtureHash = Get-FileSha256 -Path $ncxEmptyLabelFixture
$ncxEmptyLabelError = $null
try {
    & $converterScript -InputPath $ncxEmptyLabelFixture -OutputFile $ncxEmptyLabelOutput -CalibreConfigDir $ncxEmptyLabelCalibre
} catch {
    $ncxEmptyLabelError = $_.Exception.Message
}
Assert-True -Condition ($null -eq $ncxEmptyLabelError) `
    -Message ("An empty NCX navLabel text must be skipped instead of aborting conversion: {0}" -f $ncxEmptyLabelError)
$ncxEmptyLabelText = Get-Content -Raw -LiteralPath $ncxEmptyLabelOutput -Encoding UTF8
Assert-True -Condition ([regex]::Matches($ncxEmptyLabelText, [regex]::Escape('空标签章节正文段落。')).Count -eq 1) `
    -Message 'The section behind an empty NCX navLabel must still convert with its body text intact.'
Assert-True -Condition ([regex]::Matches($ncxEmptyLabelText, [regex]::Escape('带标题章节正文段落。')).Count -eq 1) `
    -Message 'A sibling section next to an empty NCX navLabel must keep its body text.'
Assert-True -Condition ([regex]::Matches($ncxEmptyLabelText, [regex]::Escape('第一章')).Count -eq 1) `
    -Message 'A sibling NCX label must still be recovered exactly once next to an empty navLabel.'
Assert-True -Condition ((Get-FileSha256 -Path $ncxEmptyLabelFixture) -eq $ncxEmptyLabelFixtureHash) `
    -Message 'Empty NCX navLabel preprocessing must not modify the source EPUB.'

$omissionBlocksPath = Join-Path $root 'body-omission-blocks.tsv'
$omissionLines = @(
    "ID`tLang`tSource`tIndex`tKind`tContent",
    "omit_jp-0001`tJP`tomit_jp`t1`tPARAGRAPH`tJP kept paragraph 1",
    "omit_jp-0002`tJP`tomit_jp`t2`tPARAGRAPH`tJP omitted paragraph 2",
    "omit_jp-0003`tJP`tomit_jp`t3`tPARAGRAPH`tJP omitted paragraph 3",
    "omit_jp-0004`tJP`tomit_jp`t4`tPARAGRAPH`tJP kept paragraph 4",
    "omit_cn-0001`tCN`tomit_cn`t1`tPARAGRAPH`tCN kept paragraph 1",
    "omit_cn-0002`tCN`tomit_cn`t2`tPARAGRAPH`tCN kept paragraph 2"
)
Write-Utf8NoBom -Path $omissionBlocksPath -Text (($omissionLines -join "`r`n") + "`r`n")
$omissionConfigPath = Join-Path $root 'body-omission-config.json'
$omissionConfig = [ordered]@{
    schema_version = 1; jp_core_paragraphs = 4; jp_core_characters = 10000
    cn_candidate_paragraphs = 2; cn_candidate_characters = 10000; anchor_mappings = 1
    max_batch_jobs = 1; max_batch_jp_paragraphs = 100; max_batch_input_characters = 100000
    absolute_batch_input_characters = 120000; minimum_keep_confidence = 0.9
}
Write-JsonAtomic -Path $omissionConfigPath -Value $omissionConfig

$unapprovedOmissionAlignment = Join-Path $root 'unapproved-body-omission'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $omissionBlocksPath `
    -ConfigPath $omissionConfigPath -AlignmentDir $unapprovedOmissionAlignment
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $unapprovedOmissionAlignment
$unapprovedJob = Read-JsonFile -Path (Join-Path $unapprovedOmissionAlignment 'current_job.json')
$unapprovedRecords = @(
    [ordered]@{ job_id=$unapprovedJob.job_id;seq=1;jp_start='omit_jp-0001';jp_end='omit_jp-0001';cn_start='omit_cn-0001';cn_end='omit_cn-0001';type='1:1';disposition='keep';confidence=0.99;note='kept before gap' },
    [ordered]@{ job_id=$unapprovedJob.job_id;seq=2;jp_start='omit_jp-0002';jp_end='omit_jp-0003';cn_start=$null;cn_end=$null;type='jp_only';disposition='omit_user_approved';confidence=1.0;note='attempt without approval' },
    [ordered]@{ job_id=$unapprovedJob.job_id;seq=3;jp_start='omit_jp-0004';jp_end='omit_jp-0004';cn_start='omit_cn-0002';cn_end='omit_cn-0002';type='1:1';disposition='keep';confidence=0.99;note='kept after gap' }
)
Write-Utf8NoBom -Path (Join-Path $unapprovedOmissionAlignment 'current_result.jsonl') `
    -Text ((@($unapprovedRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$unapprovedOmissionRejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $unapprovedOmissionAlignment }
catch { $unapprovedOmissionRejected = ($_.Exception.Message -match 'did not pass validation') }
Assert-True -Condition $unapprovedOmissionRejected `
    -Message 'Body text omission without an exact user approval must be rejected.'
$unapprovedValidation = Read-JsonFile -Path (Join-Path $unapprovedOmissionAlignment 'results\batch-0001-job-000001.validation.json')
Assert-True -Condition ((@($unapprovedValidation.errors) -join ' ') -match 'active user-approved JP body-omission range') `
    -Message 'Unapproved omission rejection must explain that an active exact-range approval is missing.'

$approvedOmissionAlignment = Join-Path $root 'approved-body-omission'
$approvedOmissionOutput = Join-Path $root 'approved-body-omission-output'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $omissionBlocksPath `
    -ConfigPath $omissionConfigPath -AlignmentDir $approvedOmissionAlignment
& (Join-Path $scriptDir 'approve_body_omission.ps1') -AlignmentDir $approvedOmissionAlignment `
    -JpStartId 'omit_jp-0002' -JpEndId 'omit_jp-0003' `
    -ApprovalReference 'User explicitly approved omitting this exact synthetic range.' `
    -Reason 'Synthetic frozen CN source omits two JP body paragraphs.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $approvedOmissionAlignment 'approvals') -PathType Container)) `
    -Message 'Body-omission approval dry run must not create the approvals directory.'
& (Join-Path $scriptDir 'approve_body_omission.ps1') -AlignmentDir $approvedOmissionAlignment `
    -JpStartId 'omit_jp-0002' -JpEndId 'omit_jp-0003' `
    -ApprovalReference 'User explicitly approved omitting this exact synthetic range.' `
    -Reason 'Synthetic frozen CN source omits two JP body paragraphs.' -Apply
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $approvedOmissionAlignment
$approvedJob = Read-JsonFile -Path (Join-Path $approvedOmissionAlignment 'current_job.json')
$approvedRecords = @(
    [ordered]@{ job_id=$approvedJob.job_id;seq=1;jp_start='omit_jp-0001';jp_end='omit_jp-0001';cn_start='omit_cn-0001';cn_end='omit_cn-0001';type='1:1';disposition='keep';confidence=0.99;note='kept before approved gap' },
    [ordered]@{ job_id=$approvedJob.job_id;seq=2;jp_start='omit_jp-0002';jp_end='omit_jp-0003';cn_start=$null;cn_end=$null;type='jp_only';disposition='omit_user_approved';confidence=1.0;note='exact user-approved source omission' },
    [ordered]@{ job_id=$approvedJob.job_id;seq=3;jp_start='omit_jp-0004';jp_end='omit_jp-0004';cn_start='omit_cn-0002';cn_end='omit_cn-0002';type='1:1';disposition='keep';confidence=0.99;note='kept after approved gap' }
)
Write-Utf8NoBom -Path (Join-Path $approvedOmissionAlignment 'current_result.jsonl') `
    -Text ((@($approvedRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $approvedOmissionAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $approvedOmissionAlignment
$approvedOmissionState = Read-JsonFile -Path (Join-Path $approvedOmissionAlignment 'state.json')
Assert-True -Condition ([bool]$approvedOmissionState.completed) `
    -Message 'An approved omission must still allow complete JP and CN cursor coverage.'
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $approvedOmissionAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $approvedOmissionAlignment -OutputDir $approvedOmissionOutput
$approvedOmissionReport = Read-JsonFile -Path (Join-Path $approvedOmissionOutput 'tmp\export\merge-report.json')
Assert-True -Condition ([bool]$approvedOmissionReport.valid -and [int]$approvedOmissionReport.review_mappings -eq 0) `
    -Message 'A user-approved body omission must merge without being disguised as review.'
Assert-True -Condition ([int]$approvedOmissionReport.user_approved_omission_mappings -eq 1) `
    -Message 'Merge report must count the approved omission mapping.'
Assert-True -Condition ([int]$approvedOmissionReport.user_approved_omitted_jp_paragraphs -eq 2) `
    -Message 'Merge report must count every omitted JP body paragraph.'
$approvedOmissionTsv = [IO.File]::ReadAllLines((Join-Path $approvedOmissionOutput 'tmp\export\aligned.tsv'), [Text.Encoding]::UTF8)
Assert-True -Condition ($approvedOmissionTsv.Count -eq 3) `
    -Message 'Export must omit the approved JP-only body range while retaining both aligned pairs.'
$approvedOmissionActivity = Get-JsonlRecords -Path (Join-Path $approvedOmissionAlignment 'activity.jsonl')
Assert-True -Condition (@($approvedOmissionActivity | Where-Object { $_.event -eq 'body_omission_approved' }).Count -eq 1) `
    -Message 'Approved omission must have one auditable approval event.'

$cnOnlyOmissionBlocksPath = Join-Path $root 'cn-only-body-omission-blocks.tsv'
$cnOnlyOmissionLines = @(
    "ID`tLang`tSource`tIndex`tKind`tContent",
    "cn_only_jp-0001`tJP`tcn_only_jp`t1`tPARAGRAPH`tCN-only JP paragraph 1",
    "cn_only_jp-0002`tJP`tcn_only_jp`t2`tPARAGRAPH`tCN-only JP paragraph 2",
    "cn_only_jp-0003`tJP`tcn_only_jp`t3`tPARAGRAPH`tCN-only JP paragraph 3",
    "cn_only_cn-0001`tCN`tcn_only_cn`t1`tPARAGRAPH`tCN-only CN paragraph 1",
    "cn_only_cn-0002`tCN`tcn_only_cn`t2`tPARAGRAPH`tCN-only CN omitted paragraph",
    "cn_only_cn-0003`tCN`tcn_only_cn`t3`tPARAGRAPH`tCN-only CN paragraph 3"
)
Write-Utf8NoBom -Path $cnOnlyOmissionBlocksPath -Text (($cnOnlyOmissionLines -join "`r`n") + "`r`n")
$cnOnlyOmissionConfigPath = Join-Path $root 'cn-only-body-omission-config.json'
$cnOnlyOmissionConfig = [ordered]@{
    schema_version = 1; jp_core_paragraphs = 3; jp_core_characters = 10000
    cn_candidate_paragraphs = 3; cn_candidate_characters = 10000; anchor_mappings = 1
    max_batch_jobs = 1; max_batch_jp_paragraphs = 100; max_batch_input_characters = 100000
    absolute_batch_input_characters = 120000; minimum_keep_confidence = 0.9
}
Write-JsonAtomic -Path $cnOnlyOmissionConfigPath -Value $cnOnlyOmissionConfig

$unapprovedCnOnlyAlignment = Join-Path $root 'unapproved-cn-only-body-omission'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $cnOnlyOmissionBlocksPath `
    -ConfigPath $cnOnlyOmissionConfigPath -AlignmentDir $unapprovedCnOnlyAlignment
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $unapprovedCnOnlyAlignment
$unapprovedCnOnlyJob = Read-JsonFile -Path (Join-Path $unapprovedCnOnlyAlignment 'current_job.json')
$unapprovedCnOnlyRecords = @(
    [ordered]@{ job_id=$unapprovedCnOnlyJob.job_id;seq=1;jp_start='cn_only_jp-0001';jp_end='cn_only_jp-0001';cn_start='cn_only_cn-0001';cn_end='cn_only_cn-0001';type='1:1';disposition='keep';confidence=0.99;note='kept before CN-only gap' },
    [ordered]@{ job_id=$unapprovedCnOnlyJob.job_id;seq=2;jp_start=$null;jp_end=$null;cn_start='cn_only_cn-0002';cn_end='cn_only_cn-0002';type='cn_only';disposition='omit_user_approved';confidence=1.0;note='attempt without CN-only approval' },
    [ordered]@{ job_id=$unapprovedCnOnlyJob.job_id;seq=3;jp_start='cn_only_jp-0002';jp_end='cn_only_jp-0003';cn_start='cn_only_cn-0003';cn_end='cn_only_cn-0003';type='N:1';disposition='keep';confidence=0.99;note='kept after CN-only gap' }
)
Write-Utf8NoBom -Path (Join-Path $unapprovedCnOnlyAlignment 'current_result.jsonl') `
    -Text ((@($unapprovedCnOnlyRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$unapprovedCnOnlyRejected = $false
try { & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $unapprovedCnOnlyAlignment }
catch { $unapprovedCnOnlyRejected = ($_.Exception.Message -match 'did not pass validation') }
Assert-True -Condition $unapprovedCnOnlyRejected `
    -Message 'CN-only body text omission without an exact user approval must be rejected.'
$unapprovedCnOnlyValidation = Read-JsonFile -Path (Join-Path $unapprovedCnOnlyAlignment 'results\batch-0001-job-000001.validation.json')
Assert-True -Condition ((@($unapprovedCnOnlyValidation.errors) -join ' ') -match 'active user-approved CN body-omission range') `
    -Message 'Unapproved CN-only omission rejection must identify the missing exact CN approval.'

$approvedCnOnlyAlignment = Join-Path $root 'approved-cn-only-body-omission'
$approvedCnOnlyOutput = Join-Path $root 'approved-cn-only-body-omission-output'
& (Join-Path $scriptDir 'init_alignment.ps1') -BlocksPath $cnOnlyOmissionBlocksPath `
    -ConfigPath $cnOnlyOmissionConfigPath -AlignmentDir $approvedCnOnlyAlignment
& (Join-Path $scriptDir 'approve_body_omission.ps1') -AlignmentDir $approvedCnOnlyAlignment `
    -CnStartId 'cn_only_cn-0002' -CnEndId 'cn_only_cn-0002' `
    -ApprovalReference 'User explicitly approved omitting this exact synthetic CN-only range.' `
    -Reason 'Synthetic frozen JP source omits one CN body paragraph.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $approvedCnOnlyAlignment 'approvals') -PathType Container)) `
    -Message 'CN-only body-omission approval dry run must not create the approvals directory.'
& (Join-Path $scriptDir 'approve_body_omission.ps1') -AlignmentDir $approvedCnOnlyAlignment `
    -CnStartId 'cn_only_cn-0002' -CnEndId 'cn_only_cn-0002' `
    -ApprovalReference 'User explicitly approved omitting this exact synthetic CN-only range.' `
    -Reason 'Synthetic frozen JP source omits one CN body paragraph.' -Apply
$cnOnlyApprovalFiles = @(Get-ChildItem -LiteralPath (Join-Path $approvedCnOnlyAlignment 'approvals') -File -Filter 'body-omission-*.json')
Assert-True -Condition ($cnOnlyApprovalFiles.Count -eq 1) `
    -Message 'CN-only body omission must create one exact approval file.'
$cnOnlyApproval = Read-JsonFile -Path $cnOnlyApprovalFiles[0].FullName
Assert-True -Condition ([string]$cnOnlyApproval.omission_side -eq 'CN' -and [int]$cnOnlyApproval.cn_paragraphs -eq 1 -and [int]$cnOnlyApproval.jp_paragraphs -eq 0) `
    -Message 'CN-only approval must record the CN side and omit JP range fields.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $approvedCnOnlyAlignment
$approvedCnOnlyJob = Read-JsonFile -Path (Join-Path $approvedCnOnlyAlignment 'current_job.json')
$approvedCnOnlyRecords = @(
    [ordered]@{ job_id=$approvedCnOnlyJob.job_id;seq=1;jp_start='cn_only_jp-0001';jp_end='cn_only_jp-0001';cn_start='cn_only_cn-0001';cn_end='cn_only_cn-0001';type='1:1';disposition='keep';confidence=0.99;note='kept before CN-only gap' },
    [ordered]@{ job_id=$approvedCnOnlyJob.job_id;seq=2;jp_start=$null;jp_end=$null;cn_start='cn_only_cn-0002';cn_end='cn_only_cn-0002';type='cn_only';disposition='omit_user_approved';confidence=1.0;note='exact user-approved CN-only source omission' },
    [ordered]@{ job_id=$approvedCnOnlyJob.job_id;seq=3;jp_start='cn_only_jp-0002';jp_end='cn_only_jp-0003';cn_start='cn_only_cn-0003';cn_end='cn_only_cn-0003';type='N:1';disposition='keep';confidence=0.99;note='kept after CN-only gap' }
)
Write-Utf8NoBom -Path (Join-Path $approvedCnOnlyAlignment 'current_result.jsonl') `
    -Text ((@($approvedCnOnlyRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $approvedCnOnlyAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $approvedCnOnlyAlignment
$approvedCnOnlyState = Read-JsonFile -Path (Join-Path $approvedCnOnlyAlignment 'state.json')
Assert-True -Condition ([bool]$approvedCnOnlyState.completed) `
    -Message 'An approved CN-only omission must still allow complete JP and CN cursor coverage.'
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $approvedCnOnlyAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $approvedCnOnlyAlignment -OutputDir $approvedCnOnlyOutput
$approvedCnOnlyReport = Read-JsonFile -Path (Join-Path $approvedCnOnlyOutput 'tmp\export\merge-report.json')
Assert-True -Condition ([bool]$approvedCnOnlyReport.valid -and [int]$approvedCnOnlyReport.review_mappings -eq 0) `
    -Message 'A user-approved CN-only omission must merge without being disguised as review.'
Assert-True -Condition ([int]$approvedCnOnlyReport.user_approved_omission_mappings -eq 1 -and `
    [int]$approvedCnOnlyReport.user_approved_omitted_jp_paragraphs -eq 0 -and `
    [int]$approvedCnOnlyReport.user_approved_omitted_cn_paragraphs -eq 1) `
    -Message 'Merge report must distinguish omitted CN paragraphs from omitted JP paragraphs.'
$approvedCnOnlyTsv = [IO.File]::ReadAllLines((Join-Path $approvedCnOnlyOutput 'tmp\export\aligned.tsv'), [Text.Encoding]::UTF8)
Assert-True -Condition ($approvedCnOnlyTsv.Count -eq 3) `
    -Message 'Export must omit the approved CN-only body range while retaining both aligned pairs.'
$approvedCnOnlyActivity = Get-JsonlRecords -Path (Join-Path $approvedCnOnlyAlignment 'activity.jsonl')
Assert-True -Condition (@($approvedCnOnlyActivity | Where-Object { $_.event -eq 'body_omission_approved' }).Count -eq 1) `
    -Message 'Approved CN-only omission must have one auditable approval event.'

$cnRecoverySourceDir = Join-Path $root 'cn-source-recovery-source'
$cnRecoveryJp = Join-Path $cnRecoverySourceDir 'cn-recovery-jp.txt'
$cnRecoveryCn = Join-Path $cnRecoverySourceDir 'cn-recovery-cn.txt'
New-Item -ItemType Directory -Force -Path $cnRecoverySourceDir | Out-Null
Write-Utf8NoBom -Path $cnRecoveryJp -Text "日本語段落一。`r`n日本語段落二。`r`n日本語段落三。`r`n"
Write-Utf8NoBom -Path $cnRecoveryCn -Text "中文段落一。`r`n中文段落二。`r`n中文段落三。`r`n"
$cnRecoveryBooks = Join-Path $root 'cn-source-recovery-books'
$cnRecoveryOutput = Join-Path $root 'cn-source-recovery-output'
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'cn-recovery-book' `
    -JpTxt $cnRecoveryJp -CnTxt $cnRecoveryCn -OutputDir $cnRecoveryBooks `
    -FinalOutputDir $cnRecoveryOutput
$cnRecoveryRoot = Join-Path $cnRecoveryBooks 'cn-recovery-book\tmp'
$cnRecoveryManifest = Read-JsonFile -Path (Join-Path $cnRecoveryRoot 'book.json')
$cnRecoveryAlignment = [string]$cnRecoveryManifest.alignment_dir
$cnRecoveryUpdatedCn = Join-Path $cnRecoverySourceDir 'cn-recovery-updated.txt'
Write-Utf8NoBom -Path $cnRecoveryUpdatedCn `
    -Text "中文段落一。`r`n回収された章題。`r`n中文段落二。`r`n中文段落三。`r`n"
$cnRecoveryStatePath = Join-Path $cnRecoveryAlignment 'state.json'
$cnRecoveryBlocksPath = [string]$cnRecoveryManifest.blocks_path
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $cnRecoveryAlignment
$cnRecoveryBeforeStateHash = Get-FileSha256 -Path $cnRecoveryStatePath
$cnRecoveryBeforeBlocksHash = Get-FileSha256 -Path $cnRecoveryBlocksPath
$cnRecoveryBeforeBlocks = Get-BlocksData -BlocksPath $cnRecoveryBlocksPath
$cnRecoveryBeforeJpRows = @($cnRecoveryBeforeBlocks.JP)
$cnRecoveryMultipleCn = Join-Path $cnRecoverySourceDir 'cn-recovery-multiple.txt'
Write-Utf8NoBom -Path $cnRecoveryMultipleCn `
    -Text "中文段落一。`r`n回収された章題一。`r`n中文段落二。`r`n回収された章題二。`r`n中文段落三。`r`n"
$cnRecoveryMultipleRejected = $false
try {
    & (Join-Path $scriptDir 'recover_cn_source_revision.ps1') -AlignmentDir $cnRecoveryAlignment `
        -RecoveredCnTxt $cnRecoveryMultipleCn -EvidenceReference 'Synthetic disjoint recovery attempt.' `
        -Reason 'Synthetic converted CN source omitted two disjoint headings.'
} catch {
    $cnRecoveryMultipleRejected = $_.Exception.Message -match 'exactly one contiguous'
}
Assert-True -Condition $cnRecoveryMultipleRejected `
    -Message 'CN source recovery must reject more than one disjoint inserted or deleted range.'
& (Join-Path $scriptDir 'recover_cn_source_revision.ps1') -AlignmentDir $cnRecoveryAlignment `
    -RecoveredCnTxt $cnRecoveryUpdatedCn -EvidenceReference 'Synthetic converter title recovery.' `
    -Reason 'Synthetic converted CN source omitted an image-backed heading.'
Assert-True -Condition ((Get-FileSha256 -Path $cnRecoveryStatePath) -eq $cnRecoveryBeforeStateHash -and
    (Get-FileSha256 -Path $cnRecoveryBlocksPath) -eq $cnRecoveryBeforeBlocksHash) `
    -Message 'CN source recovery dry run must not change formal state or blocks.'
& (Join-Path $scriptDir 'recover_cn_source_revision.ps1') -AlignmentDir $cnRecoveryAlignment `
    -RecoveredCnTxt $cnRecoveryUpdatedCn -EvidenceReference 'Synthetic converter title recovery.' `
    -Reason 'Synthetic converted CN source omitted an image-backed heading.' -Apply
$cnRecoveryAppliedState = Read-JsonFile -Path $cnRecoveryStatePath
$cnRecoveryAppliedManifest = Read-JsonFile -Path (Join-Path $cnRecoveryRoot 'book.json')
$cnRecoveryAfterBlocks = Get-BlocksData -BlocksPath $cnRecoveryBlocksPath
Assert-True -Condition ([int]$cnRecoveryAppliedState.cn_next_index -eq 1 -and
    [int]$cnRecoveryAppliedState.cn_end_index -eq 4 -and
    [string]::IsNullOrEmpty([string]$cnRecoveryAppliedState.current_job_id)) `
    -Message 'CN source recovery must preserve cursors, extend the CN range, and invalidate the current job.'
Assert-True -Condition ([int]$cnRecoveryAppliedManifest.cn_input.paragraphs -eq 4) `
    -Message 'CN source recovery must update the manifest paragraph count.'
Assert-True -Condition ([string]$cnRecoveryAfterBlocks.CN[1].Content -eq '回収された章題。') `
    -Message 'CN source recovery must insert the recovered paragraph at its unique boundary.'
for ($i = 0; $i -lt $cnRecoveryBeforeJpRows.Count; $i++) {
    Assert-True -Condition ([string]$cnRecoveryAfterBlocks.JP[$i].Content -eq [string]$cnRecoveryBeforeJpRows[$i].Content) `
        -Message 'CN source recovery must preserve every JP paragraph.'
}
$cnRecoveryActivity = Get-JsonlRecords -Path (Join-Path $cnRecoveryAlignment 'activity.jsonl')
Assert-True -Condition (@($cnRecoveryActivity | Where-Object { $_.event -eq 'cn_source_recovered' }).Count -eq 1) `
    -Message 'CN source recovery must append an auditable recovery event.'
$cnRecoveryRevision = @(Get-ChildItem -LiteralPath (Join-Path $cnRecoveryAlignment 'revisions') -Directory -Filter 'cn-source-recovery-*')[0]
$cnRecoveryRevisionManifest = Read-JsonFile -Path (Join-Path $cnRecoveryRevision.FullName 'cn-source-recovery.json')
Assert-True -Condition ([int]$cnRecoveryRevisionManifest.source_revision.inserted_cn_count -eq 1) `
    -Message 'CN source recovery manifest must record the inserted paragraph count.'

$jpRecoverySourceDir = Join-Path $root 'jp-source-recovery-source'
$jpRecoveryJp = Join-Path $jpRecoverySourceDir 'jp-recovery-jp.txt'
$jpRecoveryCn = Join-Path $jpRecoverySourceDir 'jp-recovery-cn.txt'
New-Item -ItemType Directory -Force -Path $jpRecoverySourceDir | Out-Null
Write-Utf8NoBom -Path $jpRecoveryJp -Text "旧日本語段落1。`r`n旧日本語段落2。`r`n旧日本語段落3。`r`n"
Write-Utf8NoBom -Path $jpRecoveryCn -Text "旧中文段落1。`r`n旧中文段落2。`r`n旧中文段落3。`r`n"
$jpRecoveryBooks = Join-Path $root 'jp-source-recovery-books'
$jpRecoveryOutput = Join-Path $root 'jp-source-recovery-output'
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'jp-recovery-book' `
    -JpTxt $jpRecoveryJp -CnTxt $jpRecoveryCn -OutputDir $jpRecoveryBooks `
    -FinalOutputDir $jpRecoveryOutput
$jpRecoveryRoot = Join-Path $jpRecoveryBooks 'jp-recovery-book\tmp'
$jpRecoveryManifest = Read-JsonFile -Path (Join-Path $jpRecoveryRoot 'book.json')
$jpRecoveryAlignment = [string]$jpRecoveryManifest.alignment_dir
$jpRecoveryUpdatedJp = Join-Path $jpRecoverySourceDir 'jp-recovery-updated.txt'
Write-Utf8NoBom -Path $jpRecoveryUpdatedJp `
    -Text "旧日本語段落1。`r`n回収された章題。`r`n旧日本語段落2。`r`n旧日本語段落3。`r`n"
$jpRecoveryStatePath = Join-Path $jpRecoveryAlignment 'state.json'
$jpRecoveryBlocksPath = [string]$jpRecoveryManifest.blocks_path
$jpRecoveryBeforeStateHash = Get-FileSha256 -Path $jpRecoveryStatePath
$jpRecoveryBeforeBlocksHash = Get-FileSha256 -Path $jpRecoveryBlocksPath
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpRecoveryAlignment `
    -RecoveredJpTxt $jpRecoveryUpdatedJp -Reason 'Synthetic recovered image heading.'
$jpRecoveryDryState = Read-JsonFile -Path $jpRecoveryStatePath
Assert-True -Condition ((Get-FileSha256 -Path $jpRecoveryStatePath) -eq $jpRecoveryBeforeStateHash) `
    -Message 'JP source recovery dry run must not change state.json.'
Assert-True -Condition ((Get-FileSha256 -Path $jpRecoveryBlocksPath) -eq $jpRecoveryBeforeBlocksHash) `
    -Message 'JP source recovery dry run must not change blocks.tsv.'
Assert-True -Condition ([int]$jpRecoveryDryState.jp_end_index -eq 3) `
    -Message 'JP source recovery dry run must preserve the original JP range.'
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpRecoveryAlignment `
    -RecoveredJpTxt $jpRecoveryUpdatedJp -Reason 'Synthetic recovered image heading.' -Apply
$jpRecoveryAppliedState = Read-JsonFile -Path $jpRecoveryStatePath
$jpRecoveryAppliedManifest = Read-JsonFile -Path (Join-Path $jpRecoveryRoot 'book.json')
$jpRecoveryAppliedBlocks = Import-Csv -Delimiter "`t" -LiteralPath $jpRecoveryBlocksPath
Assert-True -Condition ([int]$jpRecoveryAppliedState.jp_end_index -eq 4) `
    -Message 'JP source recovery must extend the JP range for the recovered paragraph.'
Assert-True -Condition ([int]$jpRecoveryAppliedManifest.jp_input.paragraphs -eq 4) `
    -Message 'JP source recovery must update the manifest paragraph count.'
Assert-True -Condition ((@($jpRecoveryAppliedBlocks | Where-Object { $_.Lang -eq 'JP' }).Count) -eq 4) `
    -Message 'JP source recovery must regenerate blocks with the inserted paragraph.'
Assert-True -Condition ((@($jpRecoveryAppliedBlocks | Where-Object { $_.Content -eq '回収された章題。' }).Count) -eq 1) `
    -Message 'JP source recovery must preserve the recovered paragraph content.'
$jpRecoveryActivity = Get-JsonlRecords -Path (Join-Path $jpRecoveryAlignment 'activity.jsonl')
Assert-True -Condition (@($jpRecoveryActivity | Where-Object { $_.event -eq 'jp_source_recovered' }).Count -eq 1) `
    -Message 'JP source recovery must have one auditable recovery event.'
Assert-True -Condition (Test-Path -LiteralPath (Join-Path $jpRecoveryAlignment 'revisions') -PathType Container) `
    -Message 'JP source recovery must create a revision archive.'

$jpReplaceSourceDir = Join-Path $root 'jp-source-replacement-source'
$jpReplaceJp = Join-Path $jpReplaceSourceDir 'jp-replacement-jp.txt'
$jpReplaceCn = Join-Path $jpReplaceSourceDir 'jp-replacement-cn.txt'
New-Item -ItemType Directory -Force -Path $jpReplaceSourceDir | Out-Null
Write-Utf8NoBom -Path $jpReplaceJp -Text "前の文。`r`n错误的冻结段落。`r`n後の文。`r`n"
Write-Utf8NoBom -Path $jpReplaceCn -Text "前文译文。`r`n原段译文。`r`n后文译文。`r`n"
$jpReplaceBooks = Join-Path $root 'jp-source-replacement-books'
$jpReplaceOutput = Join-Path $root 'jp-source-replacement-output\jp-replacement-book'
New-Item -ItemType Directory -Force -Path $jpReplaceOutput | Out-Null
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'jp-replacement-book' `
    -JpTxt $jpReplaceJp -CnTxt $jpReplaceCn -OutputDir $jpReplaceBooks `
    -FinalOutputDir $jpReplaceOutput
$jpReplaceRoot = Join-Path $jpReplaceBooks 'jp-replacement-book\tmp'
$jpReplaceBook = Read-JsonFile -Path (Join-Path $jpReplaceRoot 'book.json')
$jpReplaceAlignment = [string]$jpReplaceBook.alignment_dir
$jpReplaceEpub = Join-Path $jpReplaceOutput 'jp-replacement-book.epub'
Add-Type -AssemblyName System.IO.Compression
$replaceArchive = [IO.Compression.ZipFile]::Open($jpReplaceEpub, [IO.Compression.ZipArchiveMode]::Create)
try {
    $replaceEntry = $replaceArchive.CreateEntry('OEBPS/Text/chapter.xhtml')
    $replaceStream = $replaceEntry.Open()
    try {
        $replaceWriter = [IO.StreamWriter]::new($replaceStream, [Text.UTF8Encoding]::new($false))
        try { $replaceWriter.Write('<html xmlns="http://www.w3.org/1999/xhtml"><body><p>前の文。</p><p>「原文にある正しい日文。」</p><p>後の文。</p></body></html>') }
        finally { $replaceWriter.Dispose() }
    } finally { $replaceStream.Dispose() }
} finally { $replaceArchive.Dispose() }
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $jpReplaceAlignment
$jpReplaceStatePath = Join-Path $jpReplaceAlignment 'state.json'
$jpReplaceBlocksPath = [string]$jpReplaceBook.blocks_path
$jpReplaceBeforeStateHash = Get-FileSha256 -Path $jpReplaceStatePath
$jpReplaceBeforeBlocksHash = Get-FileSha256 -Path $jpReplaceBlocksPath
$jpReplaceBeforeCnHash = Get-FileSha256 -Path ([string]$jpReplaceBook.cn_input.copied_path)
$jpReplaceArgs = @{
    AlignmentDir = $jpReplaceAlignment
    SourceEpubPath = $jpReplaceEpub
    SourceEpubEntryPath = 'OEBPS/Text/chapter.xhtml'
    ReplaceJpId = 'jp-replacement-book_jp-0002'
    ExpectedOldText = '错误的冻结段落。'
    ReplacementText = '「原文にある正しい日文。」'
    Reason = 'Synthetic test for exact single JP paragraph replacement from EPUB body evidence.'
}
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpReplaceArgs
Assert-True -Condition ((Get-FileSha256 -Path $jpReplaceStatePath) -eq $jpReplaceBeforeStateHash -and
    (Get-FileSha256 -Path $jpReplaceBlocksPath) -eq $jpReplaceBeforeBlocksHash -and
    (Get-FileSha256 -Path ([string]$jpReplaceBook.cn_input.copied_path)) -eq $jpReplaceBeforeCnHash) `
    -Message 'JP paragraph replacement dry run must preserve formal state, blocks, and CN source.'
$jpReplaceRejected = $false
try {
    & (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpReplaceArgs -ReplacementText '文中不存在的替换段落。'
} catch { $jpReplaceRejected = $true }
Assert-True -Condition ($jpReplaceRejected -and (Get-FileSha256 -Path $jpReplaceStatePath) -eq $jpReplaceBeforeStateHash) `
    -Message 'JP paragraph replacement must reject text without unique matching EPUB paragraph evidence.'
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpReplaceArgs -Apply
$jpReplaceAppliedState = Read-JsonFile -Path $jpReplaceStatePath
$jpReplaceAppliedBook = Read-JsonFile -Path (Join-Path $jpReplaceRoot 'book.json')
$jpReplaceAppliedBlocks = @(Import-Csv -Delimiter "`t" -LiteralPath $jpReplaceBlocksPath | Where-Object { $_.Lang -eq 'JP' })
Assert-True -Condition ([int]$jpReplaceAppliedState.jp_end_index -eq 3 -and
    [int]$jpReplaceAppliedBook.jp_input.paragraphs -eq 3 -and $null -eq $jpReplaceAppliedState.current_job_id) `
    -Message 'JP paragraph replacement must preserve count and invalidate only the current job.'
Assert-True -Condition ($jpReplaceAppliedBlocks.Count -eq 3 -and
    [string]$jpReplaceAppliedBlocks[1].Content -eq '「原文にある正しい日文。」' -and
    (Get-FileSha256 -Path ([string]$jpReplaceAppliedBook.cn_input.copied_path)) -eq $jpReplaceBeforeCnHash) `
    -Message 'JP paragraph replacement must change only the targeted JP text and preserve CN source.'
$jpReplaceRevision = @(Get-ChildItem -LiteralPath (Join-Path $jpReplaceAlignment 'revisions') -Directory -Filter 'jp-source-recovery-*')[0]
$jpReplaceRevisionManifest = Read-JsonFile -Path (Join-Path $jpReplaceRevision.FullName 'jp-source-recovery.json')
$jpReplaceEvidence = Read-JsonFile -Path (Join-Path $jpReplaceRevision.FullName 'replacement-evidence.json')
Assert-True -Condition ([string]$jpReplaceRevisionManifest.source_revision.change_type -eq 'replacement' -and
    [int]$jpReplaceRevisionManifest.source_revision.replaced_jp_count -eq 1 -and
    [string]$jpReplaceEvidence.jp_id -eq 'jp-replacement-book_jp-0002' -and
    [string]$jpReplaceEvidence.source_epub_entry_path -eq 'OEBPS/Text/chapter.xhtml') `
    -Message 'JP paragraph replacement archive must record the precise EPUB paragraph evidence and source hashes.'
$jpReplaceActivity = Get-JsonlRecords -Path (Join-Path $jpReplaceAlignment 'activity.jsonl')
Assert-True -Condition (@($jpReplaceActivity | Where-Object { $_.event -eq 'jp_source_recovered' -and $_.change_type -eq 'replacement' }).Count -eq 1) `
    -Message 'JP paragraph replacement must append one auditable recovery event.'

$jpDeletionSourceDir = Join-Path $root 'jp-source-deletion-source'
$jpDeletionJp = Join-Path $jpDeletionSourceDir 'jp-deletion-jp.txt'
$jpDeletionCn = Join-Path $jpDeletionSourceDir 'jp-deletion-cn.txt'
New-Item -ItemType Directory -Force -Path $jpDeletionSourceDir | Out-Null
Write-Utf8NoBom -Path $jpDeletionJp -Text "保留日本語一。`r`n目录重复展开。`r`n保留日本語二。`r`n"
Write-Utf8NoBom -Path $jpDeletionCn -Text "保留中文一。`r`n保留中文二。`r`n保留中文三。`r`n"
$jpDeletionBooks = Join-Path $root 'jp-source-deletion-books'
$jpDeletionOutput = Join-Path $root 'jp-source-deletion-output'
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'jp-deletion-book' `
    -JpTxt $jpDeletionJp -CnTxt $jpDeletionCn -OutputDir $jpDeletionBooks `
    -FinalOutputDir $jpDeletionOutput
$jpDeletionRoot = Join-Path $jpDeletionBooks 'jp-deletion-book\tmp'
$jpDeletionManifestPath = Join-Path $jpDeletionRoot 'book.json'
$jpDeletionManifest = Read-JsonFile -Path $jpDeletionManifestPath
$jpDeletionAlignment = [string]$jpDeletionManifest.alignment_dir
$jpDeletionUpdatedJp = Join-Path $jpDeletionSourceDir 'jp-deletion-updated.txt'
Write-Utf8NoBom -Path $jpDeletionUpdatedJp -Text "保留日本語一。`r`n保留日本語二。`r`n"
$jpDeletionStatePath = Join-Path $jpDeletionAlignment 'state.json'
$jpDeletionBlocksPath = [string]$jpDeletionManifest.blocks_path
$jpDeletionBeforeStateHash = Get-FileSha256 -Path $jpDeletionStatePath
$jpDeletionBeforeBlocksHash = Get-FileSha256 -Path $jpDeletionBlocksPath
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpDeletionAlignment `
    -RecoveredJpTxt $jpDeletionUpdatedJp -Reason 'Synthetic converter removed a duplicated non-body expansion.'
Assert-True -Condition ((Get-FileSha256 -Path $jpDeletionStatePath) -eq $jpDeletionBeforeStateHash -and
    (Get-FileSha256 -Path $jpDeletionBlocksPath) -eq $jpDeletionBeforeBlocksHash) `
    -Message 'JP source deletion recovery dry run must not change formal state or blocks.'
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpDeletionAlignment `
    -RecoveredJpTxt $jpDeletionUpdatedJp -Reason 'Synthetic converter removed a duplicated non-body expansion.' -Apply
$jpDeletionAppliedState = Read-JsonFile -Path $jpDeletionStatePath
$jpDeletionAppliedManifest = Read-JsonFile -Path $jpDeletionManifestPath
$jpDeletionAppliedBlocks = Import-Csv -Delimiter "`t" -LiteralPath $jpDeletionBlocksPath
Assert-True -Condition ([int]$jpDeletionAppliedState.jp_end_index -eq 2 -and
    [int]$jpDeletionAppliedManifest.jp_input.paragraphs -eq 2) `
    -Message 'JP source deletion recovery must reduce the JP range and manifest paragraph count.'
Assert-True -Condition ((@($jpDeletionAppliedBlocks | Where-Object { $_.Lang -eq 'JP' }).Count) -eq 2 -and
    [string](@($jpDeletionAppliedBlocks | Where-Object { $_.Lang -eq 'JP' })[1].Content) -eq '保留日本語二。') `
    -Message 'JP source deletion recovery must preserve the surrounding Japanese paragraphs.'
$jpDeletionRevision = @(Get-ChildItem -LiteralPath (Join-Path $jpDeletionAlignment 'revisions') -Directory -Filter 'jp-source-recovery-*')[0]
$jpDeletionRevisionManifest = Read-JsonFile -Path (Join-Path $jpDeletionRevision.FullName 'jp-source-recovery.json')
Assert-True -Condition ([string]$jpDeletionRevisionManifest.source_revision.change_type -eq 'deletion' -and
    [int]$jpDeletionRevisionManifest.source_revision.deleted_jp_count -eq 1 -and
    [int]$jpDeletionRevisionManifest.source_revision.inserted_jp_count -eq 0) `
    -Message 'JP source deletion recovery must record an exact deletion-only revision.'
$jpDeletionActivity = Get-JsonlRecords -Path (Join-Path $jpDeletionAlignment 'activity.jsonl')
Assert-True -Condition (@($jpDeletionActivity | Where-Object { $_.event -eq 'jp_source_recovered' -and $_.change_type -eq 'deletion' }).Count -eq 1) `
    -Message 'JP source deletion recovery must record an auditable deletion event.'

$jpImageSourceDir = Join-Path $root 'jp-image-recovery-source'
$jpImageJp = Join-Path $jpImageSourceDir 'jp-image-jp.txt'
$jpImageCn = Join-Path $jpImageSourceDir 'jp-image-cn.txt'
$jpImageBooks = Join-Path $root 'jp-image-recovery-books'
$jpImageOutput = Join-Path $root 'jp-image-recovery-output\jp-image-book'
New-Item -ItemType Directory -Force -Path $jpImageSourceDir, $jpImageOutput | Out-Null
Write-Utf8NoBom -Path $jpImageJp -Text "旧画像前一。`r`n旧画像前二。`r`n旧画像后一。`r`n旧画像后二。`r`n"
Write-Utf8NoBom -Path $jpImageCn -Text "中文一。`r`n中文二。`r`n中文三。`r`n中文四。`r`n中文五。`r`n中文六。`r`n中文七。`r`n"
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'jp-image-book' `
    -JpTxt $jpImageJp -CnTxt $jpImageCn -OutputDir $jpImageBooks -FinalOutputDir $jpImageOutput
$jpImageBookRoot = Join-Path $jpImageBooks 'jp-image-book\tmp'
$jpImageManifestPath = Join-Path $jpImageBookRoot 'book.json'
$jpImageManifest = Read-JsonFile -Path $jpImageManifestPath
$jpImageAlignment = [string]$jpImageManifest.alignment_dir
$jpImageStatePath = Join-Path $jpImageAlignment 'state.json'
$jpImageBlocksPath = [string]$jpImageManifest.blocks_path
$jpImageEpub = Join-Path $jpImageOutput 'jp-image-source.epub'
Write-JpImageRecoveryFixture -Path $jpImageEpub
$jpImageEpubHash = Get-FileSha256 -Path $jpImageEpub
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $jpImageAlignment
$jpImageOldJob = Read-JsonFile -Path (Join-Path $jpImageAlignment 'current_job.json')
$jpImageOldJobId = [string]$jpImageOldJob.job_id
$jpImageInvalidCnEvidenceRejected = $false
try {
    & (Join-Path $scriptDir 'new_jp_image_transcription_draft.ps1') -AlignmentDir $jpImageAlignment `
        -EpubPath $jpImageEpub -ImageEntryPaths @('item/image/page-01.png', 'item/image/page-02.png') `
        -BeforeJpId 'jp-image-book_jp-0003' `
        -CnEvidenceStartId 'jp-image-book_jp-0001' -CnEvidenceEndId 'jp-image-book_cn-0005'
} catch { $jpImageInvalidCnEvidenceRejected = ($_.Exception.Message -match 'not a CN block') }
Assert-True -Condition $jpImageInvalidCnEvidenceRejected `
    -Message 'JP image draft creation must require a valid confirmed CN translation evidence range.'
& (Join-Path $scriptDir 'new_jp_image_transcription_draft.ps1') -AlignmentDir $jpImageAlignment `
    -EpubPath $jpImageEpub -ImageEntryPaths @('item/image/page-01.png', 'item/image/page-02.png') `
    -BeforeJpId 'jp-image-book_jp-0003' `
    -CnEvidenceStartId 'jp-image-book_cn-0003' -CnEvidenceEndId 'jp-image-book_cn-0005'
$jpImageDraftDir = @(Get-ChildItem -LiteralPath (Join-Path $jpImageOutput 'tmp\jp-image-recovery') -Directory)[0].FullName
$jpImageDraftPath = Join-Path $jpImageDraftDir 'transcription.jsonl'
$jpImageEvidenceManifestPath = Join-Path $jpImageDraftDir 'manifest.json'
$jpImageEvidenceManifest = Read-JsonFile -Path $jpImageEvidenceManifestPath
$jpImageDraftRecords = @(Get-JsonlRecords -Path $jpImageDraftPath)
Assert-True -Condition ($jpImageDraftRecords.Count -eq 2 -and @($jpImageEvidenceManifest.images).Count -eq 2) `
    -Message 'JP image transcription draft must contain one immutable record per requested image.'
Assert-True -Condition ((Get-FileSha256 -Path $jpImageEpub) -eq $jpImageEpubHash -and
    @(Get-ChildItem -LiteralPath (Join-Path $jpImageDraftDir 'images') -File).Count -eq 2) `
    -Message 'JP image draft creation must preserve the EPUB and extract both image evidence files.'
Assert-True -Condition ([string]$jpImageEvidenceManifest.before_jp_id -eq 'jp-image-book_jp-0003') `
    -Message 'JP image draft manifest must freeze the exact old JP insertion boundary.'
Assert-True -Condition ([string]$jpImageEvidenceManifest.cn_evidence_start_id -eq 'jp-image-book_cn-0003' -and
    [string]$jpImageEvidenceManifest.cn_evidence_end_id -eq 'jp-image-book_cn-0005' -and
    @($jpImageEvidenceManifest.cn_evidence).Count -eq 3) `
    -Message 'JP image draft manifest must freeze a non-empty consecutive CN translation evidence range.'
$jpImageDraftRecords[0].jp_paragraphs = @('画像本文一。', '画像本文二。')
$jpImageDraftRecords[1].jp_paragraphs = @('画像本文三。')
Write-Utf8NoBom -Path $jpImageDraftPath `
    -Text ((@($jpImageDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$jpImageDraftHash = Get-FileSha256 -Path $jpImageDraftPath

$jpImageWrongHashRejected = $false
try {
    & (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpImageAlignment `
        -ImageDraftPath $jpImageDraftPath -ReviewedDraftSha256 ('0' * 64) `
        -ReviewReference 'Synthetic visual double-check.' -Reason 'Synthetic image-body recovery.'
} catch { $jpImageWrongHashRejected = ($_.Exception.Message -match 'reviewed SHA256') }
Assert-True -Condition $jpImageWrongHashRejected `
    -Message 'JP image recovery must reject a draft that does not match the reviewed hash.'

$jpImageDraftRecords[0].image_sha256 = ('0' * 64)
Write-Utf8NoBom -Path $jpImageDraftPath `
    -Text ((@($jpImageDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$jpImageTamperedHash = Get-FileSha256 -Path $jpImageDraftPath
$jpImageMetadataRejected = $false
try {
    & (Join-Path $scriptDir 'recover_jp_source_revision.ps1') -AlignmentDir $jpImageAlignment `
        -ImageDraftPath $jpImageDraftPath -ReviewedDraftSha256 $jpImageTamperedHash `
        -ReviewReference 'Synthetic visual double-check.' -Reason 'Synthetic immutable metadata rejection.'
} catch { $jpImageMetadataRejected = ($_.Exception.Message -match 'Immutable image transcription metadata changed') }
Assert-True -Condition $jpImageMetadataRejected `
    -Message 'JP image recovery must reject modified immutable image metadata even when its draft hash is supplied.'
$jpImageDraftRecords[0].image_sha256 = [string]$jpImageEvidenceManifest.images[0].sha256
Write-Utf8NoBom -Path $jpImageDraftPath `
    -Text ((@($jpImageDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$jpImageDraftHash = Get-FileSha256 -Path $jpImageDraftPath

$jpImageBeforeStateHash = Get-FileSha256 -Path $jpImageStatePath
$jpImageBeforeBlocksHash = Get-FileSha256 -Path $jpImageBlocksPath
$jpImageBeforeJpHash = Get-FileSha256 -Path ([string]$jpImageManifest.jp_input.copied_path)
$jpImageRecoveryParameters = @{
    AlignmentDir = $jpImageAlignment
    ImageDraftPath = $jpImageDraftPath
    ReviewedDraftSha256 = $jpImageDraftHash
    ReviewReference = 'Synthetic visual transcription checked against both source images twice.'
    Reason = 'Synthetic EPUB contains image-only Japanese body text.'
}
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpImageRecoveryParameters
Assert-True -Condition ((Get-FileSha256 -Path $jpImageStatePath) -eq $jpImageBeforeStateHash -and
    (Get-FileSha256 -Path $jpImageBlocksPath) -eq $jpImageBeforeBlocksHash -and
    (Get-FileSha256 -Path ([string]$jpImageManifest.jp_input.copied_path)) -eq $jpImageBeforeJpHash -and
    (Read-JsonFile -Path $jpImageStatePath).current_job_id -eq $jpImageOldJobId) `
    -Message 'JP image recovery dry run must not change formal state, source, blocks, or current job.'

& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpImageRecoveryParameters -Apply
$jpImageAfterState = Read-JsonFile -Path $jpImageStatePath
$jpImageAfterManifest = Read-JsonFile -Path $jpImageManifestPath
$jpImageAfterBlocks = Get-BlocksData -BlocksPath $jpImageBlocksPath
Assert-True -Condition ([int]$jpImageAfterState.jp_end_index -eq 7 -and
    [int]$jpImageAfterState.jp_next_index -eq 1 -and [int]$jpImageAfterState.cn_next_index -eq 1 -and
    -not $jpImageAfterState.current_job_id) `
    -Message 'JP image recovery must add all transcribed paragraphs, preserve cursors, and clear the invalidated current job.'
Assert-True -Condition ([string]$jpImageAfterBlocks.JP[2].Content -eq '画像本文一。' -and
    [string]$jpImageAfterBlocks.JP[3].Content -eq '画像本文二。' -and
    [string]$jpImageAfterBlocks.JP[4].Content -eq '画像本文三。' -and
    [string]$jpImageAfterBlocks.JP[5].Content -eq '旧画像后一。') `
    -Message 'JP image recovery must insert multi-page transcription in page and paragraph order before the frozen boundary.'
Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $jpImageAlignment 'current_job.json') -PathType Leaf)) `
    -Message 'JP image recovery must remove the invalidated active current job after archiving it.'
$jpImageRevision = @(Get-ChildItem -LiteralPath (Join-Path $jpImageAlignment 'revisions') -Directory -Filter 'jp-source-recovery-*')[0]
$jpImageRevisionManifest = Read-JsonFile -Path (Join-Path $jpImageRevision.FullName 'jp-source-recovery.json')
Assert-True -Condition ([string]$jpImageRevisionManifest.source_revision.recovery_mode -eq 'image_transcription_draft' -and
    [string]$jpImageRevisionManifest.source_revision.reviewed_image_draft_sha256 -eq $jpImageDraftHash -and
    [string]$jpImageRevisionManifest.source_revision.cn_evidence_start_id -eq 'jp-image-book_cn-0003' -and
    [int]$jpImageRevisionManifest.source_revision.cn_evidence_paragraphs -eq 3 -and
    (Test-Path -LiteralPath (Join-Path $jpImageRevision.FullName 'image_evidence\reviewed-transcription.jsonl')) -and
    (Test-Path -LiteralPath (Join-Path $jpImageRevision.FullName 'invalidated_current_job\current_job.json'))) `
    -Message 'JP image recovery must archive reviewed image evidence and the invalidated current job.'
Assert-True -Condition ((Get-FileSha256 -Path (Join-Path $jpImageRevision.FullName 'image_evidence\reviewed-transcription.jsonl')) -eq $jpImageDraftHash -and
    (Get-FileSha256 -Path $jpImageEpub) -eq $jpImageEpubHash) `
    -Message 'JP image recovery archive must preserve the reviewed draft hash and leave the source EPUB unchanged.'

# A user-confirmed translation can safely accompany JP image recovery when the
# frozen CN source itself omitted that paragraph. Recovery and source patch are
# separate audited operations; the patch is applied before a replacement job.
$jpImagePatchSourceDir = Join-Path $root 'jp-image-cn-patch-source'
$jpImagePatchOutput = Join-Path $root 'jp-image-cn-patch-output\jp-image-cn-patch-book'
New-Item -ItemType Directory -Force -Path $jpImagePatchSourceDir, $jpImagePatchOutput | Out-Null
$jpImagePatchJp = Join-Path $jpImagePatchSourceDir 'jp-image-cn-patch-jp.txt'
$jpImagePatchCn = Join-Path $jpImagePatchSourceDir 'jp-image-cn-patch-cn.txt'
Write-Utf8NoBom -Path $jpImagePatchJp -Text "前文。`r`n旧画像後文。`r`n"
Write-Utf8NoBom -Path $jpImagePatchCn -Text "前文译文。`r`n后文译文。`r`n"
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'jp-image-cn-patch-book' `
    -JpTxt $jpImagePatchJp -CnTxt $jpImagePatchCn -OutputDir (Join-Path $root 'jp-image-cn-patch-books') `
    -FinalOutputDir $jpImagePatchOutput
$jpImagePatchBook = Read-JsonFile -Path (Join-Path (Join-Path $root 'jp-image-cn-patch-books\jp-image-cn-patch-book\tmp') 'book.json')
$jpImagePatchAlignment = [string]$jpImagePatchBook.alignment_dir
$jpImagePatchEpub = Join-Path $jpImagePatchOutput 'jp-image-cn-patch-source.epub'
Write-JpImageRecoveryFixture -Path $jpImagePatchEpub
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $jpImagePatchAlignment
$jpImagePatchOldJob = Read-JsonFile -Path (Join-Path $jpImagePatchAlignment 'current_job.json')
$jpImagePatchBoundaryJp = 'jp-image-cn-patch-book_jp-0002'
$jpImagePatchBoundaryCn = 'jp-image-cn-patch-book_cn-0002'
$jpImagePatchText = '敌前实弹演习耗尽弹药后，他们前往合州国弹药库劫掠。'
$jpImagePatchApproval = 'User confirmed the exact translation in this task.'
& (Join-Path $scriptDir 'new_jp_image_transcription_draft.ps1') -AlignmentDir $jpImagePatchAlignment `
    -EpubPath $jpImagePatchEpub -ImageEntryPaths @('item/image/page-01.png') `
    -BeforeJpId $jpImagePatchBoundaryJp -BeforeCnId $jpImagePatchBoundaryCn `
    -ConfirmedCnTranslation $jpImagePatchText -TranslationApprovalReference $jpImagePatchApproval
$jpImagePatchDraftDir = @(Get-ChildItem -LiteralPath (Join-Path $jpImagePatchOutput 'tmp\jp-image-recovery') -Directory)[0].FullName
$jpImagePatchDraft = Join-Path $jpImagePatchDraftDir 'transcription.jsonl'
$jpImagePatchDraftRows = @(Get-JsonlRecords -Path $jpImagePatchDraft)
$jpImagePatchDraftRows[0].jp_paragraphs = @('画像から転記した本文。')
Write-Utf8NoBom -Path $jpImagePatchDraft -Text ((@($jpImagePatchDraftRows | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$jpImagePatchDraftHash = Get-FileSha256 -Path $jpImagePatchDraft
$jpImagePatchRecoveryParameters = @{
    AlignmentDir = $jpImagePatchAlignment
    ImageDraftPath = $jpImagePatchDraft
    ReviewedDraftSha256 = $jpImagePatchDraftHash
    ReviewReference = 'Synthetic two-pass visual verification of the transcribed image paragraph.'
    Reason = 'Synthetic image paragraph with user-confirmed translation missing from frozen CN source.'
}
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpImagePatchRecoveryParameters
& (Join-Path $scriptDir 'recover_jp_source_revision.ps1') @jpImagePatchRecoveryParameters -Apply
$jpImagePatchStateAfter = Read-JsonFile -Path (Join-Path $jpImagePatchAlignment 'state.json')
$jpImagePatchBlocksAfter = Get-BlocksData -BlocksPath ([string]$jpImagePatchBook.blocks_path)
Assert-True -Condition (-not $jpImagePatchStateAfter.current_job_id -and
    [int]$jpImagePatchStateAfter.jp_next_index -eq 1 -and [int]$jpImagePatchStateAfter.cn_next_index -eq 1 -and
    [string]$jpImagePatchBlocksAfter.JP[1].Content -eq '画像から転記した本文。') `
    -Message 'JP image recovery with a confirmed missing-CN translation must preserve cursors and insert only transcribed JP.'
$jpImageCnPatchParameters = @{
    AlignmentDir = $jpImagePatchAlignment
    ForJpId = 'jp-image-cn-patch-book_jp-0002'
    BeforeCnId = $jpImagePatchBoundaryCn
    Translation = $jpImagePatchText
    ApprovalReference = $jpImagePatchApproval
    Reason = 'User-confirmed translation for body text recovered from a JP-only image.'
}
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') @jpImageCnPatchParameters
& (Join-Path $scriptDir 'apply_cn_source_patch.ps1') @jpImageCnPatchParameters -Apply
$jpImagePatchStateFinal = Read-JsonFile -Path (Join-Path $jpImagePatchAlignment 'state.json')
$jpImagePatchBlocksFinal = Get-BlocksData -BlocksPath ([string]$jpImagePatchBook.blocks_path)
$jpImagePatchRevision = @(Get-ChildItem -LiteralPath (Join-Path $jpImagePatchAlignment 'revisions') -Directory -Filter 'jp-source-recovery-*')[0]
$jpImagePatchRevisionRecord = Read-JsonFile -Path (Join-Path $jpImagePatchRevision.FullName 'jp-source-recovery.json')
Assert-True -Condition ([int]$jpImagePatchStateFinal.jp_next_index -eq 1 -and
    [int]$jpImagePatchStateFinal.cn_next_index -eq 1 -and -not $jpImagePatchStateFinal.current_job_id -and
    [string]$jpImagePatchBlocksFinal.JP[1].Content -eq '画像から転記した本文。' -and
    [string]$jpImagePatchBlocksFinal.CN[1].Content -eq $jpImagePatchText -and
    [string]$jpImagePatchRevisionRecord.source_revision.cn_source_patch.translation -eq $jpImagePatchText -and
    [string]$jpImagePatchRevisionRecord.source_revision.cn_source_patch.approval_reference -eq $jpImagePatchApproval -and
    (@(Get-Content -LiteralPath (Join-Path $jpImagePatchAlignment 'activity.jsonl') -Encoding UTF8 | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object { $_.event -eq 'cn_source_patched' }).Count -eq 1)) `
    -Message 'The explicit CN source patch must be audited, use the reviewed translation, and preserve both cursors before replacement-job creation.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $jpImagePatchAlignment
$jpImagePatchReplacementJob = Read-JsonFile -Path (Join-Path $jpImagePatchAlignment 'current_job.json')
Assert-True -Condition ([string]$jpImagePatchReplacementJob.job_id -eq [string]$jpImagePatchOldJob.job_id -and
    @($jpImagePatchReplacementJob.jp_required | Where-Object { [string]$_.id -eq 'jp-image-cn-patch-book_jp-0002' }).Count -eq 1) `
    -Message 'After JP image recovery and CN source patch, the same job ID must regenerate with the new JP row.'

& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $jpImageAlignment
$jpImageReplacementJob = Read-JsonFile -Path (Join-Path $jpImageAlignment 'current_job.json')
Assert-True -Condition ([string]$jpImageReplacementJob.job_id -eq $jpImageOldJobId) `
    -Message 'JP image recovery must regenerate the invalidated job number.'
$jpImageResultLines = New-Object System.Collections.Generic.List[string]
for ($i = 1; $i -le 7; $i++) {
    $jpImageResultLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $jpImageReplacementJob.job_id; seq = $i
        jp_start = 'jp-image-book_jp-{0:0000}' -f $i; jp_end = 'jp-image-book_jp-{0:0000}' -f $i
        cn_start = 'jp-image-book_cn-{0:0000}' -f $i; cn_end = 'jp-image-book_cn-{0:0000}' -f $i
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'image source recovery mapping'
    }))) | Out-Null
}
Write-Utf8NoBom -Path (Join-Path $jpImageAlignment 'current_result.jsonl') `
    -Text ((@($jpImageResultLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $jpImageAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $jpImageAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $jpImageAlignment
$jpImageMergeReport = Read-JsonFile -Path (Join-Path $jpImageAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$jpImageMergeReport.valid -and [int]$jpImageMergeReport.review_mappings -eq 0) `
    -Message 'A JP image-recovered run must complete and merge without reviews.'

& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $jpImageAlignment
$completedAction = (& (Join-Path $scriptDir 'show_alignment_next_action.ps1') -AlignmentDir $jpImageAlignment -Json) | ConvertFrom-Json
Assert-True -Condition ([string]$completedAction.code -eq 'done') `
    -Message 'Completion detection must recognize the renamed delivery and process exports.'
$deliveryText = [IO.File]::ReadAllText((Join-Path $jpImageOutput 'jp-image-book_aligned.txt'), [Text.Encoding]::UTF8)
Assert-True -Condition ($deliveryText.StartsWith("旧画像前一。`r`n中文一。`r`n`r`n")) `
    -Message 'The renamed delivery must still contain alternating Japanese and Chinese text.'
Assert-True -Condition (@(Get-ChildItem -LiteralPath $jpImageOutput -File).Count -eq 2 -and
    @(Get-ChildItem -LiteralPath $jpImageOutput -Directory).Count -eq 1) `
    -Message 'A default export must leave the original ebook and bilingual delivery at the root, with all process files in tmp.'
$legacyExportFixture = Join-Path $root 'legacy-export-names'
New-Item -ItemType Directory -Force -Path $legacyExportFixture | Out-Null
foreach ($name in @('aligned.tsv', 'aligned_pairs.txt', 'merge-report.json', 'aligned_cn.txt')) {
    Write-Utf8NoBom -Path (Join-Path $legacyExportFixture $name) -Text 'legacy fixture'
}
$legacyArtifactNames = @(Get-AlignmentFinalArtifactNames -Book $jpImageManifest -OutputDir $legacyExportFixture)
Assert-True -Condition ($legacyArtifactNames.Count -eq 4 -and $legacyArtifactNames -contains 'aligned_pairs.txt') `
    -Message 'Maintenance must still recognize all old export artifacts for archiving.'
$registeredFixture = Join-Path $root 'registered-conversion-layout'
$registeredSource = Join-Path $registeredFixture 'original.azw3'
$registeredEpub = Join-Path $registeredFixture 'tmp\source\original.epub'
Write-Utf8NoBom -Path $registeredSource -Text 'original AZW3 fixture'
Write-Utf8NoBom -Path $registeredEpub -Text 'converted EPUB fixture'
$unregisteredRejected = $false
try { Assert-BookEpubEvidencePath -EpubPath $registeredEpub -OutputDir $registeredFixture }
catch { $unregisteredRejected = $true }
Assert-True -Condition $unregisteredRejected -Message 'A process EPUB must have a verified AZW3 registration.'
Write-JsonAtomic -Path ($registeredEpub + '.azw3-conversion.json') -Value ([ordered]@{
    schema_version = 1; conversion = 'azw3_to_epub'
    source_path = $registeredSource; source_sha256 = Get-FileSha256 -Path $registeredSource
    output_path = $registeredEpub; output_sha256 = Get-FileSha256 -Path $registeredEpub
})
Assert-BookEpubEvidencePath -EpubPath $registeredEpub -OutputDir $registeredFixture
Write-Utf8NoBom -Path $registeredSource -Text 'changed source'
$changedSourceRejected = $false
try { Assert-BookEpubEvidencePath -EpubPath $registeredEpub -OutputDir $registeredFixture }
catch { $changedSourceRejected = $true }
Assert-True -Condition $changedSourceRejected -Message 'Moving converted EPUBs to tmp must preserve source hash validation.'
$completedReopenScript = Join-Path $scriptDir 'maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1'
$jpImageLegacyOutput = Join-Path $root 'jp-image-recovery-legacy-output'
Copy-Item -LiteralPath $jpImageOutput -Destination $jpImageLegacyOutput -Recurse
$completedReopenOutputHashes = @{}
foreach ($name in @('tmp\export\aligned.tsv', 'jp-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    $completedReopenOutputHashes[$name] = Get-FileSha256 -Path (Join-Path $jpImageLegacyOutput $name)
}
Remove-Item -LiteralPath $jpImageOutput -Recurse -Force
$jpImageCompletedState = Read-JsonFile -Path $jpImageStatePath
$jpImageCompletedState.toolchain[0].sha256 = ('0' * 64)
Write-JsonAtomic -Path $jpImageStatePath -Value $jpImageCompletedState
$completedReopenStateHash = Get-FileSha256 -Path $jpImageStatePath
$completedReopenParameters = @{
    AlignmentDir = $jpImageAlignment
    JobId = 'batch-0001-job-000001'
    ApprovalReference = 'Synthetic user approval for completed-run JP image recovery maintenance.'
    Reason = 'Synthetic completed run needs controlled JP image-body recovery.'
    RestoreOutputFrom = $jpImageLegacyOutput
}
& $completedReopenScript @completedReopenParameters
Assert-True -Condition ((Get-FileSha256 -Path $jpImageStatePath) -eq $completedReopenStateHash) `
    -Message 'Completed-run reopen dry-run must preserve formal state.'
foreach ($name in @('tmp\export\aligned.tsv', 'jp-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $jpImageOutput $name) -PathType Leaf) -and
        (Get-FileSha256 -Path (Join-Path $jpImageLegacyOutput $name)) -eq $completedReopenOutputHashes[$name]) `
        -Message "Completed-run reopen dry-run must preserve legacy final output $name and leave target absent."
}

& $completedReopenScript @completedReopenParameters -Apply
$completedReopenedState = Read-JsonFile -Path $jpImageStatePath
$currentToolchain = @(Get-AlignmentToolchainManifest -ScriptDir $scriptDir)
Assert-True -Condition (-not [bool]$completedReopenedState.completed -and
    -not $completedReopenedState.current_job_id -and
    [int]$completedReopenedState.jp_next_index -eq 1 -and
    [int]$completedReopenedState.cn_next_index -eq 1 -and
    [int]$completedReopenedState.job_number -eq 1) `
    -Message 'Completed-run reopen must restore the target job cursors without creating a replacement job.'
Assert-True -Condition (@($completedReopenedState.toolchain).Count -eq $currentToolchain.Count -and
    [string]$completedReopenedState.toolchain[0].sha256 -eq [string]$currentToolchain[0].sha256) `
    -Message 'Completed-run reopen must migrate the reopened state to the current formal toolchain.'
Assert-True -Condition ((Test-Path -LiteralPath $jpImageEpub -PathType Leaf) -and
    (Test-Path -LiteralPath (Join-Path $jpImageOutput 'tmp') -PathType Container)) `
    -Message 'Completed-run reopen must preserve source ebooks and book-level temporary evidence.'
foreach ($name in @('tmp\export\aligned.tsv', 'jp-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $jpImageOutput $name) -PathType Leaf)) `
        -Message "Completed-run reopen must retire stale final output $name after archiving it."
}
$completedReopenRevision = @(Get-ChildItem -LiteralPath (Join-Path $jpImageAlignment 'revisions') -Directory `
    -Filter 'completed-reopen-*-batch-0001-job-000001')[0]
$completedReopenManifest = Read-JsonFile -Path (Join-Path $completedReopenRevision.FullName 'completed-reopen.json')
Assert-True -Condition ([string]$completedReopenManifest.phase -eq 'reopened' -and
    [string]$completedReopenManifest.target_job_id -eq 'batch-0001-job-000001' -and
    -not [string]::IsNullOrWhiteSpace([string]$completedReopenManifest.maintenance_script_sha256)) `
    -Message 'Completed-run reopen must record the maintenance script, approval, and target job.'
foreach ($name in @('tmp\export\aligned.tsv', 'jp-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    $archivedOutput = Join-Path $completedReopenRevision.FullName (Join-Path 'final-output-before' $name)
    Assert-True -Condition ((Get-FileSha256 -Path $archivedOutput) -eq $completedReopenOutputHashes[$name]) `
        -Message "Completed-run reopen must preserve archived final output $name by hash."
}
$completedReopenActivity = Get-JsonlRecords -Path (Join-Path $jpImageAlignment 'activity.jsonl')
Assert-True -Condition (@($completedReopenActivity | Where-Object {
    $_.event -eq 'completed_alignment_reopened_for_jp_image_recovery'
}).Count -eq 1) `
    -Message 'Completed-run reopen must append a dedicated auditable completion event.'

$bilingualSourceDir = Join-Path $root 'bilingual-image-source'
$bilingualJpTxt = Join-Path $bilingualSourceDir 'bilingual-image-jp.txt'
$bilingualCnTxt = Join-Path $bilingualSourceDir 'bilingual-image-cn.txt'
$bilingualBooksDir = Join-Path $root 'bilingual-image-books'
$bilingualOutput = Join-Path $root 'bilingual-image-output\bilingual-image-book'
$bilingualLegacyOutput = Join-Path $root 'bilingual-image-legacy-output'
New-Item -ItemType Directory -Force -Path $bilingualSourceDir | Out-Null
Write-Utf8NoBom -Path $bilingualJpTxt -Text "日文前一。`r`n日文前二。`r`n日文后一。`r`n日文后二。`r`n"
Write-Utf8NoBom -Path $bilingualCnTxt -Text "中文前一。`r`n中文前二。`r`n中文后一。`r`n中文后二。`r`n"
& (Join-Path $scriptDir 'new_alignment_book.ps1') -BookId 'bilingual-image-book' `
    -JpTxt $bilingualJpTxt -CnTxt $bilingualCnTxt -OutputDir $bilingualBooksDir `
    -FinalOutputDir $bilingualOutput
$bilingualBookRoot = Join-Path $bilingualBooksDir 'bilingual-image-book\tmp'
$bilingualManifestPath = Join-Path $bilingualBookRoot 'book.json'
$bilingualManifest = Read-JsonFile -Path $bilingualManifestPath
$bilingualAlignment = [string]$bilingualManifest.alignment_dir
$bilingualStatePath = Join-Path $bilingualAlignment 'state.json'
$bilingualJpEpub = Join-Path $bilingualOutput 'bilingual-jp.epub'
$bilingualCnEpub = Join-Path $bilingualOutput 'bilingual-cn.epub'
Write-BilingualImageRecoveryFixture -JpPath $bilingualJpEpub -CnPath $bilingualCnEpub
while ($true) {
    $bilingualState = Read-JsonFile -Path $bilingualStatePath
    if ([bool]$bilingualState.completed) { break }
    & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $bilingualAlignment
    $bilingualJob = Read-JsonFile -Path (Join-Path $bilingualAlignment 'current_job.json')
    $bilingualLines = New-Object System.Collections.Generic.List[string]
    $bilingualSeq = 1
    foreach ($jp in @($bilingualJob.jp_required)) {
        $index = [int]$jp.index
        $bilingualLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
            job_id = $bilingualJob.job_id; seq = $bilingualSeq
            jp_start = [string]$jp.id; jp_end = [string]$jp.id
            cn_start = 'bilingual-image-book_cn-{0:0000}' -f $index
            cn_end = 'bilingual-image-book_cn-{0:0000}' -f $index
            type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'bilingual fixture mapping'
        }))) | Out-Null
        $bilingualSeq++
    }
    Write-Utf8NoBom -Path (Join-Path $bilingualAlignment 'current_result.jsonl') `
        -Text ((@($bilingualLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
    Approve-SyntheticSemanticReview -AlignmentDir $bilingualAlignment
    & (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $bilingualAlignment
}
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $bilingualAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $bilingualAlignment -OutputDir $bilingualOutput
Copy-Item -LiteralPath $bilingualOutput -Destination $bilingualLegacyOutput -Recurse
$bilingualOutputHashes = @{}
foreach ($name in @('tmp\export\aligned.tsv', 'bilingual-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    $bilingualOutputHashes[$name] = Get-FileSha256 -Path (Join-Path $bilingualLegacyOutput $name)
}
Remove-Item -LiteralPath $bilingualOutput -Recurse -Force
$bilingualReopenParameters = @{
    AlignmentDir = $bilingualAlignment
    JobId = 'batch-0001-job-000001'
    ApprovalReference = 'Synthetic user approval for bilingual JP/CN image recovery.'
    Reason = 'Synthetic completed run contains one Japanese and Chinese image-only body page.'
    RestoreOutputFrom = $bilingualLegacyOutput
}
& $completedReopenScript @bilingualReopenParameters
foreach ($name in @('tmp\export\aligned.tsv', 'bilingual-image-book_aligned.txt', 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')) {
    Assert-True -Condition (-not (Test-Path -LiteralPath (Join-Path $bilingualOutput $name) -PathType Leaf) -and
        (Get-FileSha256 -Path (Join-Path $bilingualLegacyOutput $name)) -eq $bilingualOutputHashes[$name]) `
        -Message "Bilingual completed-run dry-run must preserve legacy output $name."
}
& $completedReopenScript @bilingualReopenParameters -Apply
$bilingualReopenedState = Read-JsonFile -Path $bilingualStatePath
Assert-True -Condition (-not [bool]$bilingualReopenedState.completed -and -not $bilingualReopenedState.current_job_id -and
    (Test-Path -LiteralPath $bilingualJpEpub -PathType Leaf) -and (Test-Path -LiteralPath $bilingualCnEpub -PathType Leaf)) `
    -Message 'Bilingual completed-run reopen must restore both source EPUBs and clear the current job.'
& (Join-Path $scriptDir 'maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1') `
    -AlignmentDir $bilingualAlignment -JpEpubPath $bilingualJpEpub -CnEpubPath $bilingualCnEpub `
    -JpImageEntryPaths @('OEBPS/images/00007.jpeg') -CnImageEntryPaths @('OEBPS/Images/add1.png') `
    -BeforeJpId 'bilingual-image-book_jp-0003' -BeforeCnId 'bilingual-image-book_cn-0003'
$bilingualDraftDir = @(Get-ChildItem -LiteralPath (Join-Path $bilingualOutput 'tmp\jp-cn-image-recovery') -Directory)[0].FullName
$bilingualDraftPath = Join-Path $bilingualDraftDir 'transcription.jsonl'
$bilingualDraftRecords = @(Get-JsonlRecords -Path $bilingualDraftPath)
Assert-True -Condition ($bilingualDraftRecords.Count -eq 1 -and
    [string]$bilingualDraftRecords[0].jp_entry_path -eq 'OEBPS/images/00007.jpeg' -and
    [string]$bilingualDraftRecords[0].cn_entry_path -eq 'OEBPS/Images/add1.png') `
    -Message 'Bilingual draft must freeze the paired JP/CN image entries.'
$bilingualDraftRecords[0].jp_paragraphs = @('图片日文正文。')
$bilingualDraftRecords[0].cn_paragraphs = @('图片中文正文。')
Write-Utf8NoBom -Path $bilingualDraftPath `
    -Text ((@($bilingualDraftRecords | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n") + "`r`n")
$bilingualDraftHash = Get-FileSha256 -Path $bilingualDraftPath
$bilingualRecoveryParameters = @{
    AlignmentDir = $bilingualAlignment
    ImageDraftPath = $bilingualDraftPath
    ReviewedDraftSha256 = $bilingualDraftHash
    ReviewReference = 'Synthetic first-pass and independent second-pass visual checks completed for both JP and CN images.'
    Reason = 'Synthetic paired image-only body text was absent from both frozen TXT sources.'
}
$bilingualBeforeStateHash = Get-FileSha256 -Path $bilingualStatePath
& (Join-Path $scriptDir 'maintenance\completed-jp-image-recovery\recover_bilingual_image_source_revision.ps1') @bilingualRecoveryParameters
Assert-True -Condition ((Get-FileSha256 -Path $bilingualStatePath) -eq $bilingualBeforeStateHash) `
    -Message 'Bilingual source recovery dry-run must not change formal state.'
& (Join-Path $scriptDir 'maintenance\completed-jp-image-recovery\recover_bilingual_image_source_revision.ps1') @bilingualRecoveryParameters -Apply
$bilingualRecoveredState = Read-JsonFile -Path $bilingualStatePath
$bilingualRecoveredBlocks = Get-BlocksData -BlocksPath ([string]$bilingualRecoveredState.blocks_path)
Assert-True -Condition ([int]$bilingualRecoveredState.jp_end_index -eq 5 -and [int]$bilingualRecoveredState.cn_end_index -eq 5 -and
    [string]$bilingualRecoveredBlocks.JP[2].Content -eq '图片日文正文。' -and
    [string]$bilingualRecoveredBlocks.CN[2].Content -eq '图片中文正文。') `
    -Message 'Bilingual source recovery must insert both language paragraphs at the same boundary.'
Assert-True -Condition (@(Get-JsonlRecords -Path (Join-Path $bilingualAlignment 'activity.jsonl') |
    Where-Object { $_.event -eq 'bilingual_image_source_recovered' }).Count -eq 1) `
    -Message 'Bilingual source recovery must append an auditable event.'
& (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir $bilingualAlignment
$bilingualReplacementJob = Read-JsonFile -Path (Join-Path $bilingualAlignment 'current_job.json')
$bilingualLines = New-Object System.Collections.Generic.List[string]
$bilingualSeq = 1
foreach ($jp in @($bilingualReplacementJob.jp_required)) {
    $index = [int]$jp.index
    $bilingualLines.Add((Convert-RecordToJsonLine -Record ([ordered]@{
        job_id = $bilingualReplacementJob.job_id; seq = $bilingualSeq
        jp_start = [string]$jp.id; jp_end = [string]$jp.id
        cn_start = 'bilingual-image-book_cn-{0:0000}' -f $index
        cn_end = 'bilingual-image-book_cn-{0:0000}' -f $index
        type = '1:1'; disposition = 'keep'; confidence = 0.99; note = 'bilingual recovery replacement mapping'
    }))) | Out-Null
    $bilingualSeq++
}
Write-Utf8NoBom -Path (Join-Path $bilingualAlignment 'current_result.jsonl') `
    -Text ((@($bilingualLines | ForEach-Object { $_ }) -join "`r`n") + "`r`n")
Approve-SyntheticSemanticReview -AlignmentDir $bilingualAlignment
& (Join-Path $scriptDir 'commit_alignment_job.ps1') -AlignmentDir $bilingualAlignment
& (Join-Path $scriptDir 'merge_alignment_batches.ps1') -AlignmentDir $bilingualAlignment
& (Join-Path $scriptDir 'export_aligned_txt.ps1') -AlignmentDir $bilingualAlignment -OutputDir $bilingualOutput
$bilingualMergeReport = Read-JsonFile -Path (Join-Path $bilingualAlignment 'merged\merge-report.json')
Assert-True -Condition ([bool]$bilingualMergeReport.valid -and [int]$bilingualMergeReport.review_mappings -eq 0 -and
    [int]$bilingualMergeReport.jp_ids -eq 5 -and [int]$bilingualMergeReport.cn_ids -eq 5) `
    -Message 'Bilingual recovered run must merge and export all JP/CN paragraphs without reviews.'

$toolchainStatePath = Join-Path ([string]$testBookManifest.alignment_dir) 'state.json'
$toolchainState = Read-JsonFile -Path $toolchainStatePath
$toolchainState.toolchain[0].sha256 = ('0' * 64)
Write-JsonAtomic -Path $toolchainStatePath -Value $toolchainState
$toolchainRejected = $false
try { & (Join-Path $scriptDir 'make_alignment_job.ps1') -AlignmentDir ([string]$testBookManifest.alignment_dir) }
catch { $toolchainRejected = ($_.Exception.Message -match 'toolchain changed') }
Assert-True -Condition $toolchainRejected -Message 'A changed formal-run toolchain must be rejected.'

Write-Host ""
Write-Host "Core alignment pipeline self-tests passed."
Write-Host ("Self-test artifacts: {0}" -f $root)

# Delivery flow failure and completed-export upgrade regressions.
& {
    param($fixtureRoot, $project)
    $pipeline = Join-Path $project 'TXT对照生成'
    . (Join-Path $pipeline 'alignment_common.ps1')
    $fixture = Join-Path $fixtureRoot 'bilingual-image-books\bilingual-image-book\tmp'
$root = Join-Path (Join-Path $project '_tmp') ('flow-fix-regressions-' + (Get-Date).ToString('yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $root | Out-Null
$passed = New-Object System.Collections.Generic.List[string]
function Assert-Case { param([bool]$Value,[string]$Name); if (-not $Value) { throw "Regression failed: $Name" }; $passed.Add($Name); Write-Host "PASS: $Name" }
function New-Case {
    param([string]$Name)
    $dir = Join-Path $root $Name
    $tmp = Join-Path $dir 'tmp'
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null
    foreach ($name in @('alignment','input','working')) { Copy-Item -LiteralPath (Join-Path $fixture $name) -Destination (Join-Path $tmp $name) -Recurse }
    $book = Read-JsonFile -Path (Join-Path $fixture 'book.json')
    $book.alignment_dir = Join-Path $tmp 'alignment'; $book.final_output_dir = $dir; $book.book_root=$dir
    $book.input_dir=Join-Path $tmp 'input'; $book.working_dir=Join-Path $tmp 'working'; $book.blocks_path=Join-Path $book.working_dir 'blocks.tsv'
    foreach ($side in @('jp_input','cn_input')) {
        $oldSource = [string]$book.$side.source_path
        $book.$side.copied_path = Join-Path $book.input_dir ([IO.Path]::GetFileName([string]$book.$side.copied_path))
        $source = Join-Path $tmp ('source\' + [IO.Path]::GetFileName($oldSource))
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $source) | Out-Null
        Copy-Item -LiteralPath $book.$side.copied_path -Destination $source
        $book.$side.source_path=$source
    }
    Write-JsonAtomic -Path (Join-Path $tmp 'book.json') -Value $book
    $state = Read-JsonFile -Path (Join-Path $book.alignment_dir 'state.json')
    $state.blocks_path=$book.blocks_path; $state.toolchain=@(Get-AlignmentToolchainManifest -ScriptDir $pipeline)
    Write-JsonAtomic -Path (Join-Path $book.alignment_dir 'state.json') -Value $state
    return [pscustomobject]@{ Root=$dir; Alignment=$book.alignment_dir; Book=$book; State=$state }
}
$case=New-Case 'invalid-export'
& (Join-Path $pipeline 'export_aligned_txt.ps1') -AlignmentDir $case.Alignment
$pairs=Join-Path $case.Root 'bilingual-image-book_aligned.txt'; $oldHash=Get-FileSha256 -Path $pairs
$reportPath=Join-Path $case.Alignment 'merged\merge-report.json'; $report=Read-JsonFile -Path $reportPath; $report.valid=$false
Write-JsonAtomic -Path $reportPath -Value $report
$rejected=$false; try { & (Join-Path $pipeline 'export_aligned_txt.ps1') -AlignmentDir $case.Alignment } catch { $rejected=$true }
$action=(& (Join-Path $pipeline 'show_alignment_next_action.ps1') -AlignmentDir $case.Alignment -Json) | ConvertFrom-Json
Assert-Case ($rejected -and $action.code -eq 'merge' -and (Get-FileSha256 -Path $pairs) -eq $oldHash) 'invalid report rejected without modifying delivery; completion does not return done'
& (Join-Path $pipeline 'merge_alignment_batches.ps1') -AlignmentDir $case.Alignment
$merged=Join-Path $case.Alignment 'merged\alignment.jsonl'; $records=@(Get-JsonlRecords -Path $merged)
Write-Utf8NoBom -Path $merged -Text ((@($records[0..($records.Count-2)] | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n")+"`r`n")
$rejected=$false; try { & (Join-Path $pipeline 'export_aligned_txt.ps1') -AlignmentDir $case.Alignment } catch { $rejected=$true }
Assert-Case ($rejected -and (Get-FileSha256 -Path $pairs) -eq $oldHash) 'truncated merged mapping rejected and previous delivery preserved'

$case=New-Case 'publication-rollback'
$one=Join-Path $case.Root 'first.txt'; $two=Join-Path $case.Root 'second.txt'; $staged=Join-Path $case.Root 'tmp\first.new'
Write-Utf8NoBom -Path $one -Text 'old first'; Write-Utf8NoBom -Path $two -Text 'old second'; Write-Utf8NoBom -Path $staged -Text 'new first'
$hashOne=Get-FileSha256 -Path $one; $hashTwo=Get-FileSha256 -Path $two
$files=@([pscustomobject]@{source=$staged;target=$one;sha256=Get-FileSha256 -Path $staged}, [pscustomobject]@{source=Join-Path $case.Root 'missing-stage';target=$two;sha256=('0'*64)})
$rejected=$false; try { Publish-AlignmentExportFiles -OutputDir $case.Root -Files $files | Out-Null } catch { $rejected=$true }
Assert-Case ($rejected -and (Get-FileSha256 -Path $one) -eq $hashOne -and (Get-FileSha256 -Path $two) -eq $hashTwo) 'publication failure after first replacement restores every old file'

$case=New-Case 'rewind'
& (Join-Path $pipeline 'export_aligned_txt.ps1') -AlignmentDir $case.Alignment
$hash=Get-FileSha256 -Path (Join-Path $case.Root 'bilingual-image-book_aligned.txt')
& (Join-Path $pipeline 'reopen_alignment_from_job.ps1') -AlignmentDir $case.Alignment -JobId 'batch-0001-job-000001' -Reason 'Isolated regression of stale delivery retirement.' -Apply
$revision=@(Get-ChildItem -LiteralPath (Join-Path $case.Alignment 'revisions') -Directory -Filter 'rewind-*' | Sort-Object Name)[-1].FullName
Assert-Case (-not (Test-Path -LiteralPath (Join-Path $case.Root 'bilingual-image-book_aligned.txt')) -and
    -not (Test-Path -LiteralPath (Join-Path $case.Root 'tmp\export\merge-report.json')) -and
    (Get-FileSha256 -Path (Join-Path $revision 'final-output-before\bilingual-image-book_aligned.txt')) -eq $hash) 'rewind retires new-layout delivery and preserves its archive hash'

$case=New-Case 'legacy-upgrade'
& (Join-Path $pipeline 'export_aligned_txt.ps1') -AlignmentDir $case.Alignment
$layout=Get-AlignmentExportLayout -AlignmentDir $case.Alignment
foreach ($item in @(@($layout.PairsPath,'aligned_pairs.txt'), @($layout.TsvPath,'aligned.tsv'), @($layout.CnPath,'aligned_cn.txt'), @($layout.ReportPath,'merge-report.json'))) {
    Copy-Item -LiteralPath $item[0] -Destination (Join-Path $case.Root $item[1])
}
$pairsBefore=Get-FileSha256 -Path $layout.PairsPath
$statePath=Join-Path $case.Alignment 'state.json'; $state=Read-JsonFile -Path $statePath; $state.toolchain[0].sha256=('0'*64); Write-JsonAtomic -Path $statePath -Value $state
$stateBefore=Get-FileSha256 -Path $statePath
$upgrade=Join-Path $pipeline 'maintenance\completed-export-upgrade\upgrade_completed_export.ps1'
$args=@{AlignmentDir=$case.Alignment;ApprovalReference='Synthetic user approval of completed export layout maintenance.';Reason='Regression of completed export upgrade with unchanged batches.'}
& $upgrade @args
Assert-Case ((Get-FileSha256 -Path $statePath) -eq $stateBefore -and (Test-Path -LiteralPath (Join-Path $case.Root 'aligned_pairs.txt'))) 'completed upgrade dry-run leaves formal state and old output unchanged'
& $upgrade @args -Apply
$after=Read-JsonFile -Path $statePath
$action=(& (Join-Path $pipeline 'show_alignment_next_action.ps1') -AlignmentDir $case.Alignment -Json) | ConvertFrom-Json
Assert-Case ($after.completed -and $after.jp_next_index -eq $state.jp_next_index -and $after.cn_next_index -eq $state.cn_next_index -and
    (Get-FileSha256 -Path $layout.PairsPath) -eq $pairsBefore -and $action.code -eq 'done' -and
    @(Get-ChildItem -LiteralPath $case.Root -File).Count -eq 1) 'completed upgrade preserves mappings, cursors and delivery content; retires all old root exports'
$history=@(Get-ChildItem -LiteralPath (Join-Path $case.Root 'tmp\export\history') -File -Filter 'aligned_pairs.txt' -Recurse)
Assert-Case ($history.Count -gt 0 -and (Get-FileSha256 -Path $history[-1].FullName) -eq $pairsBefore) 'legacy delivery archive is retained with matching hash'
Write-Utf8NoBom -Path $layout.PairsPath -Text 'changed output'
$action=(& (Join-Path $pipeline 'show_alignment_next_action.ps1') -AlignmentDir $case.Alignment -Json) | ConvertFrom-Json
Assert-Case ($action.code -eq 'export') 'completion detects a changed delivery hash'

$case=New-Case 'inline-path'
& (Join-Path $pipeline 'reopen_alignment_from_job.ps1') -AlignmentDir $case.Alignment -JobId 'batch-0001-job-000001' -Reason 'Isolated unfinished inline path regression.' -Apply
$epub=Join-Path $case.Root 'original-jp.epub'
Copy-Item -LiteralPath (Join-Path $fixtureRoot 'bilingual-image-output\bilingual-image-book\bilingual-jp.epub') -Destination $epub
& (Join-Path $pipeline 'new_jp_inline_image_replacement_draft.ps1') -AlignmentDir $case.Alignment -EpubPath $epub `
    -TargetJpIds @('bilingual-image-book_jp-0001') -TargetImageEntryPaths @('OEBPS/images/00007.jpeg') `
    -CnEvidenceIds @('bilingual-image-book_cn-0001') -EvidenceReference 'Synthetic EPUB image entry for path validation.'
$draft=@(Get-ChildItem -LiteralPath (Join-Path $case.Root 'tmp\jp-inline-image-recovery') -File -Filter 'replacement.jsonl' -Recurse)[0].FullName
Assert-Case (Test-Path -LiteralPath $draft) 'unfinished inline draft uses the configured output root under tmp'
$rows=@(Get-JsonlRecords -Path $draft); $rows[0].new_text=([string]$rows[0].old_text).Insert(1,'仮')
Write-Utf8NoBom -Path $draft -Text ((@($rows | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n")+"`r`n")
$args=@{AlignmentDir=$case.Alignment;DraftPath=$draft;ReviewedDraftSha256=Get-FileSha256 -Path $draft;ReviewReference='Synthetic fixture insertion, no real book transcription.';ApprovalReference='Synthetic user approval of fixture repair.';Reason='Regression of configured inline recovery paths.'}
$stateHash=Get-FileSha256 -Path (Join-Path $case.Alignment 'state.json')
& (Join-Path $pipeline 'recover_jp_inline_source_revision.ps1') @args
Assert-Case ((Get-FileSha256 -Path (Join-Path $case.Alignment 'state.json')) -eq $stateHash) 'inline recovery dry-run leaves the isolated state unchanged'
& (Join-Path $pipeline 'recover_jp_inline_source_revision.ps1') @args -Apply
$after=Read-JsonFile -Path (Join-Path $case.Alignment 'state.json')
Assert-Case (-not $after.completed -and $after.jp_next_index -eq 1 -and $after.cn_next_index -eq 1) 'inline recovery applies in the configured book and preserves cursors'

& (Join-Path $pipeline 'new_jp_inline_image_replacement_draft.ps1') -AlignmentDir $case.Alignment -EpubPath $epub `
    -TargetJpIds @('bilingual-image-book_jp-0001') -TargetImageEntryPaths @('OEBPS/images/00007.jpeg') `
    -CnEvidenceIds @('bilingual-image-book_cn-0001') -EvidenceReference 'Synthetic EPUB image entry for one-character substitution validation.'
$draft=@(Get-ChildItem -LiteralPath (Join-Path $case.Root 'tmp\jp-inline-image-recovery') -File -Filter 'replacement.jsonl' -Recurse | Sort-Object FullName)[-1].FullName
$rows=@(Get-JsonlRecords -Path $draft); $oldText=[string]$rows[0].old_text
$replacementChar=if ($oldText[1] -ceq '新') { '旧' } else { '新' }
$rows[0].new_text=$oldText.Substring(0,1)+$replacementChar+$oldText.Substring(2)
Write-Utf8NoBom -Path $draft -Text ((@($rows | ForEach-Object { Convert-RecordToJsonLine -Record $_ }) -join "`r`n")+"`r`n")
$args=@{AlignmentDir=$case.Alignment;DraftPath=$draft;ReviewedDraftSha256=Get-FileSha256 -Path $draft;ReviewReference='Synthetic fixture double visual check of one existing image character.';ApprovalReference='Synthetic user approval of fixture correction.';Reason='Regression of one-character image transcription correction.'}
$statePath=Join-Path $case.Alignment 'state.json'; $stateHash=Get-FileSha256 -Path $statePath
& (Join-Path $pipeline 'recover_jp_inline_source_revision.ps1') @args
Assert-Case ((Get-FileSha256 -Path $statePath) -eq $stateHash) 'inline substitution dry-run leaves the isolated state unchanged'
& (Join-Path $pipeline 'recover_jp_inline_source_revision.ps1') @args -Apply
$after=Read-JsonFile -Path $statePath; $afterBlocks=Get-BlocksData -BlocksPath ([string]$after.blocks_path)
$latestRevision=@(Get-ChildItem -LiteralPath (Join-Path $case.Alignment 'revisions') -Directory -Filter 'jp-inline-image-recovery-*' | Sort-Object Name)[-1]
$latestManifest=Read-JsonFile -Path (Join-Path $latestRevision.FullName 'jp-inline-image-recovery.json')
Assert-Case (-not $after.completed -and $after.jp_next_index -eq 1 -and $after.cn_next_index -eq 1 -and
    [string]$afterBlocks.ById['bilingual-image-book_jp-0001'].Content -ceq [string]$rows[0].new_text -and
    [string]$latestManifest.revision.replacements[0].change_type -ceq 'substitution' -and
    [int]$after.jp_end_index -eq 5) 'inline image correction replaces exactly one character and preserves IDs, counts and cursors'

$batRoot=Join-Path $root 'bat-fixture'
Copy-Item -LiteralPath (Join-Path $fixtureRoot 'prepare-new-book-fixture') -Destination $batRoot -Recurse
Copy-Item -LiteralPath (Join-Path $project 'prepare_new_book.bat') -Destination (Join-Path $batRoot 'prepare_new_book.bat')
New-Item -ItemType Junction -Path (Join-Path $batRoot 'tools') -Value (Join-Path $project 'tools') | Out-Null
$oldNoPause=$env:ALIGNMENT_NO_PAUSE
try {
    $env:ALIGNMENT_NO_PAUSE='1'
    & (Join-Path $batRoot 'prepare_new_book.bat') -BookId 'bat-中文' -JpEbook (Join-Path $batRoot 'input\original-jp.azw3') -CnEbook (Join-Path $batRoot 'input\original-cn.epub')
    $batCode=$LASTEXITCODE
} finally { if ($null -eq $oldNoPause) { Remove-Item Env:ALIGNMENT_NO_PAUSE -ErrorAction SilentlyContinue } else { $env:ALIGNMENT_NO_PAUSE=$oldNoPause } }
Assert-Case ($batCode -eq 0 -and (Test-Path -LiteralPath (Join-Path $batRoot 'output\bat-中文\tmp\book.json'))) 'BAT uses portable PowerShell 7 and successfully resolves Chinese script paths'

$result=[ordered]@{root=$root;fixture=$fixtureRoot;passed=@($passed.ToArray())}
Write-JsonAtomic -Path (Join-Path $root 'results.json') -Value $result
Write-Host "All flow repair regressions passed: $($passed.Count). Artifacts: $root"

} $root $projectRoot
Write-Host "All alignment pipeline and delivery-flow self-tests passed."
