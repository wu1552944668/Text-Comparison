param(
    [Parameter(Position = 0, ValueFromRemainingArguments = $true)]
    [string[]]$InputPath,
    [string]$OutputDir,
    [string]$OutputFile,
    [string]$MergedFileName = "_all_merged.txt",
    [string]$CalibreConfigDir,
    [string]$TitleRecoveryMapPath,
    [switch]$NoMerge
)

$ErrorActionPreference = "Stop"
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$supportedExtensions = @('.epub', '.azw3')

function Resolve-PathFromScriptDir {
    param([string]$Path)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $scriptDir $Path))
}

function Resolve-CalibreCommand {
    $cmd = Get-Command ebook-convert -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    $knownPaths = @(
        "C:\Program Files\Calibre2\ebook-convert.exe",
        "C:\Program Files (x86)\Calibre2\ebook-convert.exe"
    )
    foreach ($path in $knownPaths) {
        if (Test-Path -LiteralPath $path) { return $path }
    }

    throw "Cannot find ebook-convert. Please install Calibre or add Calibre to PATH."
}

function Get-NaturalSortKey {
    param([string]$Text)
    $normalized = $Text.Normalize([System.Text.NormalizationForm]::FormKC)
    return ([regex]'\d+').Replace($normalized, { param($m) $m.Value.PadLeft(12, '0') })
}

function Get-CleanTitle {
    param([System.IO.FileInfo]$File)
    $title = [System.IO.Path]::GetFileNameWithoutExtension($File.Name)
    $title = $title -replace "(?i)(?:[_\s-]*nodrm)$", ""
    $title = $title.Trim()
    if ([string]::IsNullOrWhiteSpace($title)) { $title = $File.BaseName }
    foreach ($char in [System.IO.Path]::GetInvalidFileNameChars()) {
        $title = $title.Replace($char, "_")
    }
    return $title
}

function Get-UniqueOutputPath {
    param(
        [string]$Directory,
        [string]$BaseName,
        [System.Collections.Generic.HashSet[string]]$UsedPaths
    )

    $index = 1
    while ($true) {
        $suffix = if ($index -eq 1) { "" } else { " ({0})" -f $index }
        $candidate = Join-Path $Directory ($BaseName + $suffix + ".txt")
        if ($UsedPaths.Add($candidate)) { return $candidate }
        $index++
    }
}

function Get-NormalizedEpubText {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return '' }
    $decoded = [System.Net.WebUtility]::HtmlDecode($Text).Normalize([System.Text.NormalizationForm]::FormKC)
    return ([regex]::Replace($decoded, '\s+', '')).Trim()
}

function Get-EpubVisibleTextFromMarkup {
    param([string]$Markup)
    $withoutTags = [regex]::Replace($Markup, '(?is)<[^>]+>', '')
    return [System.Net.WebUtility]::HtmlDecode($withoutTags).Trim()
}

function Read-EpubTitleRecoveryMap {
    param([Parameter(Mandatory = $true)][string]$Path)

    $resolvedPath = Resolve-PathFromScriptDir $Path
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "Title recovery map was not found: $resolvedPath"
    }

    try {
        $document = Get-Content -LiteralPath $resolvedPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "Title recovery map is not valid JSON: $resolvedPath"
    }

    if ([int]$document.schema_version -ne 1) {
        throw 'Title recovery map must declare schema_version 1.'
    }
    $sourceHash = [string]$document.epub_sha256
    if ($sourceHash -notmatch '^[0-9a-fA-F]{64}$') {
        throw 'Title recovery map must declare the source EPUB SHA256.'
    }

    $entries = New-Object System.Collections.Generic.List[object]
    $seenTargets = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)
    foreach ($entry in @($document.titles)) {
        $entryPath = ([string]$entry.entry_path).Replace('\', '/').TrimStart('/')
        $imageEntryPath = ([string]$entry.image_entry_path).Replace('\', '/').TrimStart('/')
        $title = [string]$entry.title
        if (
            [string]::IsNullOrWhiteSpace($entryPath) -or
            [string]::IsNullOrWhiteSpace($imageEntryPath) -or
            [string]::IsNullOrWhiteSpace($title)
        ) {
            throw 'Each title recovery map entry must declare entry_path, image_entry_path, and title.'
        }
        if (
            $entryPath -match '(^|/)\.\.(/|$)' -or
            $imageEntryPath -match '(^|/)\.\.(/|$)'
        ) {
            throw "Title recovery map paths must stay inside the EPUB: $entryPath / $imageEntryPath"
        }

        $targetKey = $entryPath + "`n" + $imageEntryPath
        if (-not $seenTargets.Add($targetKey)) {
            throw "Title recovery map contains a duplicate target: $entryPath / $imageEntryPath"
        }
        $entries.Add([pscustomobject]@{
            EntryPath = $entryPath
            ImageEntryPath = $imageEntryPath
            Title = $title.Trim()
        }) | Out-Null
    }

    if ($entries.Count -eq 0) {
        throw 'Title recovery map must contain at least one titles entry.'
    }

    return [pscustomobject]@{
        EpubSha256 = $sourceHash.ToLowerInvariant()
        Entries = @($entries | ForEach-Object { $_ })
    }
}

function Read-ZipEntryText {
    param([Parameter(Mandatory = $true)][System.IO.Compression.ZipArchiveEntry]$Entry)
    $stream = $Entry.Open()
    $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8, $true)
    try {
        return $reader.ReadToEnd()
    } finally {
        $reader.Dispose()
        $stream.Dispose()
    }
}

function Resolve-EpubTarget {
    param(
        [Parameter(Mandatory = $true)][string]$NavigationPath,
        [Parameter(Mandatory = $true)][string]$Href
    )
    if ([string]::IsNullOrWhiteSpace($Href) -or $Href -match '^[a-zA-Z][a-zA-Z0-9+.-]*:') { return $null }
    $normalizedNavigationPath = $NavigationPath.Replace('\', '/')
    $slashIndex = $normalizedNavigationPath.LastIndexOf('/')
    $directory = if ($slashIndex -ge 0) { $normalizedNavigationPath.Substring(0, $slashIndex + 1) } else { '' }
    $baseUri = New-Object System.Uri(('https://epub.invalid/' + $directory))
    $resolvedUri = New-Object System.Uri($baseUri, $Href)
    $targetPath = [System.Uri]::UnescapeDataString($resolvedUri.AbsolutePath.TrimStart('/')).Replace('\', '/')
    $fragment = if ([string]::IsNullOrWhiteSpace($resolvedUri.Fragment)) {
        ''
    } else {
        [System.Uri]::UnescapeDataString($resolvedUri.Fragment.TrimStart('#'))
    }
    return [pscustomobject]@{
        Path = $targetPath
        Fragment = $fragment
    }
}

function Test-IsEpubTocLabel {
    param([string]$Text)
    $normalized = (Get-NormalizedEpubText -Text $Text).ToLowerInvariant()
    return $normalized -in @(
        '目次',
        '目录',
        'contents',
        'tableofcontents',
        'sommaire',
        'inhalt',
        'indice',
        'índice'
    )
}

function Add-EpubTocTitle {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Map,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [string]$TargetFragment = '',
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Title
    )
    $normalizedTitle = Get-NormalizedEpubText -Text $Title
    if ([string]::IsNullOrWhiteSpace($normalizedTitle)) { return }
    $targetKey = if ([string]::IsNullOrWhiteSpace($TargetFragment)) { $TargetPath } else { "$TargetPath#$TargetFragment" }
    if (-not $Map.ContainsKey($targetKey)) {
        $Map[$targetKey] = New-Object System.Collections.Generic.List[string]
    }
    if (-not $Map[$targetKey].Contains($Title.Trim())) {
        $Map[$targetKey].Add($Title.Trim()) | Out-Null
    }
}

function Get-EpubTocTitleMap {
    param([Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive)
    $titleMap = @{}

    foreach ($entry in @($Archive.Entries | Where-Object { $_.FullName -match '(?i)\.ncx$' })) {
        try {
            $document = [xml](Read-ZipEntryText -Entry $entry)
        } catch {
            continue
        }
        foreach ($navPoint in @($document.SelectNodes("//*[local-name()='navPoint']"))) {
            $labelNode = $navPoint.SelectSingleNode("./*[local-name()='navLabel']/*[local-name()='text']")
            $contentNode = $navPoint.SelectSingleNode("./*[local-name()='content']")
            if (-not $labelNode -or -not $contentNode) { continue }
            $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href ([string]$contentNode.GetAttribute('src'))
            if ($target) {
                Add-EpubTocTitle -Map $titleMap -TargetPath $target.Path -TargetFragment $target.Fragment `
                    -Title ([string]$labelNode.InnerText)
            }
        }
    }

    foreach ($entry in @($Archive.Entries | Where-Object { $_.FullName -match '(?i)\.(xhtml|html|htm)$' })) {
        try {
            $document = [xml](Read-ZipEntryText -Entry $entry)
        } catch {
            continue
        }
        foreach ($nav in @($document.SelectNodes("//*[local-name()='nav']"))) {
            $isToc = $false
            foreach ($attribute in @($nav.Attributes)) {
                if (
                    ($attribute.LocalName -eq 'type' -and [string]$attribute.Value -eq 'toc') -or
                    ($attribute.LocalName -eq 'role' -and [string]$attribute.Value -eq 'doc-toc')
                ) {
                    $isToc = $true
                    break
                }
            }
            if (-not $isToc) { continue }
            foreach ($anchor in @($nav.SelectNodes(".//*[local-name()='a' and @href]"))) {
                $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href ([string]$anchor.GetAttribute('href'))
                if ($target) {
                    Add-EpubTocTitle -Map $titleMap -TargetPath $target.Path -TargetFragment $target.Fragment `
                        -Title ([string]$anchor.InnerText)
                }
            }
        }
    }
    return $titleMap
}

function Get-EpubTocNavigationPaths {
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchive]$Archive
    )
    $navigationPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::Ordinal)

    foreach ($entry in @($Archive.Entries | Where-Object { $_.FullName -match '(?i)\.ncx$' })) {
        try {
            $document = [xml](Read-ZipEntryText -Entry $entry)
        } catch {
            continue
        }
        foreach ($navPoint in @($document.SelectNodes("//*[local-name()='navPoint']"))) {
            $labelNode = $navPoint.SelectSingleNode("./*[local-name()='navLabel']/*[local-name()='text']")
            $contentNode = $navPoint.SelectSingleNode("./*[local-name()='content']")
            if (-not $labelNode -or -not $contentNode -or -not (Test-IsEpubTocLabel -Text ([string]$labelNode.InnerText))) {
                continue
            }
            $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href ([string]$contentNode.GetAttribute('src'))
            if ($target -and [string]::IsNullOrWhiteSpace($target.Fragment)) {
                $navigationPaths.Add($target.Path) | Out-Null
            }
        }
    }

    foreach ($entry in @($Archive.Entries | Where-Object { $_.FullName -match '(?i)\.(xhtml|html|htm)$' })) {
        try {
            $document = [xml](Read-ZipEntryText -Entry $entry)
        } catch {
            continue
        }
        foreach ($nav in @($document.SelectNodes("//*[local-name()='nav']"))) {
            foreach ($attribute in @($nav.Attributes)) {
                if (
                    ($attribute.LocalName -eq 'type' -and [string]$attribute.Value -eq 'toc') -or
                    ($attribute.LocalName -eq 'role' -and [string]$attribute.Value -eq 'doc-toc')
                ) {
                    $navigationPaths.Add($entry.FullName) | Out-Null
                    break
                }
            }
        }
    }

    return ,$navigationPaths
}

function New-EpubWithRecoveredTocTitles {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$TemporaryDirectory,
        [object[]]$TitleRecoveryEntries = @()
    )
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $sourceArchive = [System.IO.Compression.ZipFile]::OpenRead($SourcePath)
    $modifiedEntries = @{}
    $recoveredTitles = New-Object System.Collections.Generic.List[object]
    $tocPlaceholders = New-Object System.Collections.Generic.List[object]
    try {
        $tocTitles = Get-EpubTocTitleMap -Archive $sourceArchive
        $tocNavigationPaths = Get-EpubTocNavigationPaths -Archive $sourceArchive
        foreach ($recovery in @($TitleRecoveryEntries)) {
            if (-not $sourceArchive.GetEntry([string]$recovery.EntryPath)) {
                throw "Title recovery map entry does not exist in the EPUB: $($recovery.EntryPath)"
            }
            if (-not $sourceArchive.GetEntry([string]$recovery.ImageEntryPath)) {
                throw "Title recovery map image does not exist in the EPUB: $($recovery.ImageEntryPath)"
            }
        }
        foreach ($entry in @($sourceArchive.Entries | Where-Object { $_.FullName -match '(?i)\.(xhtml|html|htm)$' })) {
            $entryPrefix = $entry.FullName + '#'
            $entryTocKeys = @($tocTitles.Keys | Where-Object {
                [string]$_ -eq $entry.FullName -or ([string]$_).StartsWith($entryPrefix, [StringComparison]::Ordinal)
            })
            $entryRecoveryEntries = @($TitleRecoveryEntries | Where-Object {
                [string]$_.EntryPath -ceq $entry.FullName
            })
            if ($entryTocKeys.Count -eq 0 -and $entryRecoveryEntries.Count -eq 0) { continue }
            $text = Read-ZipEntryText -Entry $entry
            try {
                $document = [xml]$text
            } catch {
                continue
            }
            $titleNode = $document.SelectSingleNode("//*[local-name()='head']/*[local-name()='title']")
            $bodyNode = $document.SelectSingleNode("//*[local-name()='body']")
            if (-not $bodyNode) { continue }
            $injections = New-Object System.Collections.Generic.List[object]
            $headTitle = if ($titleNode) { ([string]$titleNode.InnerText).Trim() } else { '' }
            $normalizedHeadTitle = Get-NormalizedEpubText -Text $headTitle
            $normalizedBody = Get-NormalizedEpubText -Text ([string]$bodyNode.InnerText)

            $fragmentTocKeys = @($entryTocKeys | Where-Object {
                ([string]$_).StartsWith($entryPrefix, [StringComparison]::Ordinal)
            })
            if (
                [string]::IsNullOrWhiteSpace($normalizedBody) -and
                $fragmentTocKeys.Count -eq 0 -and
                $tocTitles.ContainsKey($entry.FullName)
            ) {
                $documentTitles = @($tocTitles[$entry.FullName] | ForEach-Object {
                    [string]$_
                } | Where-Object {
                    -not [string]::IsNullOrWhiteSpace((Get-NormalizedEpubText -Text $_))
                })
                $normalizedDocumentTitles = @($documentTitles | ForEach-Object {
                    Get-NormalizedEpubText -Text $_
                } | Select-Object -Unique)
                $mediaNodes = @($bodyNode.SelectNodes(".//*[local-name()='img' or local-name()='svg']"))
                if ($normalizedDocumentTitles.Count -eq 1 -and $mediaNodes.Count -gt 0) {
                    $bodyMatch = [regex]::Match($text, '(?is)<body\b[^>]*>')
                    if ($bodyMatch.Success) {
                        $injections.Add([pscustomobject]@{
                            Index = $bodyMatch.Index + $bodyMatch.Length
                            Title = [string]$documentTitles[0]
                            Target = $entry.FullName
                            Source = 'epub-toc-document'
                        }) | Out-Null
                    }
                }
            }

            if ($tocTitles.ContainsKey($entry.FullName) -and
                -not [string]::IsNullOrWhiteSpace($normalizedHeadTitle) -and
                -not [string]::IsNullOrWhiteSpace($normalizedBody)) {
                $matchingTocTitle = $null
                foreach ($tocTitle in @($tocTitles[$entry.FullName])) {
                    if ((Get-NormalizedEpubText -Text $tocTitle) -eq $normalizedHeadTitle) {
                        $matchingTocTitle = [string]$tocTitle
                        break
                    }
                }
                if ($matchingTocTitle) {
                    $normalizedTocTitle = Get-NormalizedEpubText -Text $matchingTocTitle
                    if (-not $normalizedBody.Contains($normalizedHeadTitle) -and -not $normalizedBody.Contains($normalizedTocTitle)) {
                        $bodyMatch = [regex]::Match($text, '(?is)<body\b[^>]*>')
                        if ($bodyMatch.Success) {
                            $injections.Add([pscustomobject]@{
                                Index = $bodyMatch.Index + $bodyMatch.Length
                                Title = $matchingTocTitle
                                Target = $entry.FullName
                                Source = 'epub-toc'
                            }) | Out-Null
                        }
                    }
                }
            }

            foreach ($targetKey in @($entryTocKeys | Where-Object { ([string]$_).StartsWith($entryPrefix, [StringComparison]::Ordinal) })) {
                $fragment = ([string]$targetKey).Substring($entryPrefix.Length)
                if ([string]::IsNullOrWhiteSpace($fragment)) { continue }
                $anchorNodes = @($document.SelectNodes("//*[@id]") | Where-Object { [string]$_.GetAttribute('id') -ceq $fragment })
                if ($anchorNodes.Count -ne 1) { continue }
                $anchorNode = $anchorNodes[0]
                if (-not [string]::IsNullOrWhiteSpace((Get-NormalizedEpubText -Text ([string]$anchorNode.InnerText)))) { continue }
                $mediaNodes = @($anchorNode.SelectNodes(".//*[local-name()='img' or local-name()='svg']"))
                if ($mediaNodes.Count -eq 0) { continue }
                $normalizedTitles = @($tocTitles[$targetKey] | ForEach-Object { Get-NormalizedEpubText -Text ([string]$_) } | Where-Object { $_ } | Select-Object -Unique)
                if ($normalizedTitles.Count -ne 1 -or $normalizedBody.Contains([string]$normalizedTitles[0])) { continue }
                $matchingTocTitle = [string]@($tocTitles[$targetKey])[0]
                $escapedFragment = [regex]::Escape($fragment)
                $anchorPattern = "(?is)<[a-zA-Z][\w:.-]*\b(?=[^>]*\bid\s*=\s*([`"'])$escapedFragment\1)[^>]*>"
                $anchorMatch = [regex]::Match($text, $anchorPattern)
                if (-not $anchorMatch.Success) { continue }
                $injections.Add([pscustomobject]@{
                    Index = $anchorMatch.Index
                    Title = $matchingTocTitle
                    Target = $targetKey
                    Source = 'epub-toc-anchor'
                }) | Out-Null
            }

            foreach ($recovery in $entryRecoveryEntries) {
                $normalizedRecoveryTitle = Get-NormalizedEpubText -Text ([string]$recovery.Title)
                if ([string]::IsNullOrWhiteSpace($normalizedRecoveryTitle) -or $normalizedBody.Contains($normalizedRecoveryTitle)) {
                    continue
                }

                $mediaMatches = New-Object System.Collections.Generic.List[object]
                foreach ($mediaMatch in @([regex]::Matches($text, '(?is)<(?<tag>img|image)\b(?<attributes>[^>]*)>'))) {
                    $referenceMatch = [regex]::Match(
                        $mediaMatch.Groups['attributes'].Value,
                        '(?is)\b(?:(?:xlink:)?href|src)\s*=\s*(?<quote>["''])(?<value>.*?)\k<quote>'
                    )
                    if (-not $referenceMatch.Success) { continue }
                    $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href $referenceMatch.Groups['value'].Value
                    if ($target -and [string]$target.Path -ceq [string]$recovery.ImageEntryPath) {
                        $mediaMatches.Add($mediaMatch) | Out-Null
                    }
                }
                if ($mediaMatches.Count -ne 1) {
                    throw "Title recovery map target must reference exactly one image in $($entry.FullName): $($recovery.ImageEntryPath); found $($mediaMatches.Count)."
                }

                $mediaMatch = $mediaMatches[0]
                $figureStart = $text.LastIndexOf('<figure', [int]$mediaMatch.Index, [StringComparison]::OrdinalIgnoreCase)
                $figureEnd = $text.IndexOf('</figure>', [int]$mediaMatch.Index, [StringComparison]::OrdinalIgnoreCase)
                $injectionIndex = if ($figureStart -ge 0 -and $figureEnd -ge [int]$mediaMatch.Index) {
                    $figureStart
                } else {
                    [int]$mediaMatch.Index
                }
                $injections.Add([pscustomobject]@{
                    Index = $injectionIndex
                    Title = [string]$recovery.Title
                    Target = $entry.FullName
                    Source = 'title-recovery-map'
                }) | Out-Null
            }

            $updatedText = $text
            foreach ($injection in @($injections | Sort-Object Index -Descending)) {
                $escapedTitle = [System.Security.SecurityElement]::Escape([string]$injection.Title)
                $injectedHeading = '<h1 data-recovered-from="{0}">{1}</h1>' -f $injection.Source, $escapedTitle
                $updatedText = $updatedText.Insert([int]$injection.Index, $injectedHeading)
                $recoveredTitles.Add([pscustomobject]@{
                    Entry = [string]$injection.Target
                    Title = [string]$injection.Title
                }) | Out-Null
            }

            if ($tocNavigationPaths.Contains($entry.FullName)) {
                $linkPattern = '(?is)<a\b[^>]*>(?<inner>.*?)</a\s*>'
                $hrefPattern = '(?is)\s+href\s*=\s*(?<quote>["''])(?<value>.*?)\k<quote>'
                $lastTocLinkIndex = -1
                $lastTocLinkText = ''
                $previousTocLinkText = ''
                foreach ($candidate in @([regex]::Matches($updatedText, $linkPattern))) {
                    $openingTag = [regex]::Match($candidate.Value, '(?is)^<a\b[^>]*>')
                    $hrefMatch = [regex]::Match($openingTag.Value, $hrefPattern)
                    if (-not $hrefMatch.Success) { continue }
                    $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href $hrefMatch.Groups['value'].Value
                    if (-not $target) { continue }
                    $targetKey = if ([string]::IsNullOrWhiteSpace($target.Fragment)) {
                        $target.Path
                    } else {
                        "$($target.Path)#$($target.Fragment)"
                    }
                    if ($tocTitles.ContainsKey($targetKey) -or $tocTitles.ContainsKey($target.Path)) {
                        $previousTocLinkText = $lastTocLinkText
                        $lastTocLinkIndex = $candidate.Index
                        $lastTocLinkText = Get-EpubVisibleTextFromMarkup -Markup $candidate.Groups['inner'].Value
                    }
                }
                if ($lastTocLinkIndex -ge 0) {
                    $anchorText = $previousTocLinkText
                    if ([string]::IsNullOrWhiteSpace($anchorText)) {
                        $beforeLastLink = $updatedText.Substring(0, $lastTocLinkIndex)
                        $anchorMatch = [regex]::Match($beforeLastLink, '(?is)<(?:p|h[1-6])\b[^>]*>(?<inner>.*?)</(?:p|h[1-6])\s*>')
                        if ($anchorMatch.Success) {
                            $anchorText = Get-EpubVisibleTextFromMarkup -Markup $anchorMatch.Groups['inner'].Value
                        }
                    }
                    if ([string]::IsNullOrWhiteSpace($anchorText) -or [string]::IsNullOrWhiteSpace($lastTocLinkText)) {
                        continue
                    }
                    $tocPlaceholders.Add([pscustomobject]@{
                        Text = $lastTocLinkText
                        AnchorText = $anchorText
                    }) | Out-Null
                    $matchEvaluator = [System.Text.RegularExpressions.MatchEvaluator]{
                        param([System.Text.RegularExpressions.Match]$match)
                        if ($match.Index -ne $lastTocLinkIndex) { return $match.Value }
                        $openingTag = [regex]::Match($match.Value, '(?is)^<a\b[^>]*>')
                        $hrefMatch = [regex]::Match($openingTag.Value, $hrefPattern)
                        if (-not $hrefMatch.Success) { return $match.Value }
                        $target = Resolve-EpubTarget -NavigationPath $entry.FullName -Href $hrefMatch.Groups['value'].Value
                        if (-not $target) { return $match.Value }
                        $targetKey = if ([string]::IsNullOrWhiteSpace($target.Fragment)) {
                            $target.Path
                        } else {
                            "$($target.Path)#$($target.Fragment)"
                        }
                        if (-not $tocTitles.ContainsKey($targetKey) -and -not $tocTitles.ContainsKey($target.Path)) {
                            return $match.Value
                        }
                        return ''
                    }
                    $updatedText = [regex]::Replace($updatedText, $linkPattern, $matchEvaluator)
                }
            }

            if ($injections.Count -eq 0 -and $updatedText -ceq $text) { continue }
            $modifiedEntries[$entry.FullName] = $updatedText
        }

        if ($modifiedEntries.Count -eq 0) {
            return [pscustomobject]@{
                Path = $SourcePath
                TemporaryPath = $null
                RecoveredTitles = @()
                TocPlaceholders = @()
            }
        }

        New-Item -ItemType Directory -Force -Path $TemporaryDirectory | Out-Null
        $temporaryPath = Join-Path $TemporaryDirectory ("preprocessed-{0}.epub" -f ([guid]::NewGuid().ToString('N')))
        $destinationArchive = [System.IO.Compression.ZipFile]::Open($temporaryPath, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $sourceEntries = @($sourceArchive.Entries)
            $orderedEntries = @($sourceEntries | Where-Object { $_.FullName -eq 'mimetype' }) + @($sourceEntries | Where-Object { $_.FullName -ne 'mimetype' })
            foreach ($entry in $orderedEntries) {
                $compression = if ($entry.FullName -eq 'mimetype') {
                    [System.IO.Compression.CompressionLevel]::NoCompression
                } else {
                    [System.IO.Compression.CompressionLevel]::Optimal
                }
                $newEntry = $destinationArchive.CreateEntry($entry.FullName, $compression)
                $destinationStream = $newEntry.Open()
                try {
                    if ($modifiedEntries.ContainsKey($entry.FullName)) {
                        $bytes = (New-Object System.Text.UTF8Encoding($false)).GetBytes([string]$modifiedEntries[$entry.FullName])
                        $destinationStream.Write($bytes, 0, $bytes.Length)
                    } else {
                        $sourceStream = $entry.Open()
                        try { $sourceStream.CopyTo($destinationStream) } finally { $sourceStream.Dispose() }
                    }
                } finally {
                    $destinationStream.Dispose()
                }
            }
        } finally {
            $destinationArchive.Dispose()
        }
        return [pscustomobject]@{
            Path = $temporaryPath
            TemporaryPath = $temporaryPath
            RecoveredTitles = @($recoveredTitles | ForEach-Object { $_ })
            TocPlaceholders = @($tocPlaceholders | ForEach-Object { $_ })
        }
    } finally {
        $sourceArchive.Dispose()
    }
}

if ($OutputDir -and $OutputFile) {
    throw "Use either -OutputDir or -OutputFile, not both."
}
if ($OutputFile -and [System.IO.Path]::GetExtension($OutputFile) -ne '.txt') {
    throw "-OutputFile must use the .txt extension."
}
if (
    [string]::IsNullOrWhiteSpace($MergedFileName) -or
    [System.IO.Path]::IsPathRooted($MergedFileName) -or
    $MergedFileName -ne [System.IO.Path]::GetFileName($MergedFileName) -or
    [System.IO.Path]::GetExtension($MergedFileName) -ne '.txt'
) {
    throw "-MergedFileName must be a plain .txt file name without a directory path."
}

$usingDefaultInput = -not $InputPath -or $InputPath.Count -eq 0
if ($usingDefaultInput) {
    $defaultInputDir = Join-Path $scriptDir "input"
    if (-not (Test-Path -LiteralPath $defaultInputDir)) {
        New-Item -ItemType Directory -Path $defaultInputDir | Out-Null
    }
    $InputPath = @($defaultInputDir)
}

$inputItems = New-Object System.Collections.Generic.List[System.IO.FileSystemInfo]
foreach ($rawPath in $InputPath) {
    if ([string]::IsNullOrWhiteSpace($rawPath)) { continue }
    $resolvedInput = Resolve-PathFromScriptDir $rawPath
    if (-not (Test-Path -LiteralPath $resolvedInput)) {
        throw "Input path not found: $resolvedInput"
    }
    $inputItems.Add((Get-Item -LiteralPath $resolvedInput)) | Out-Null
}

if ($inputItems.Count -eq 0) { throw "No input paths were provided." }

$hasDirectoryInput = $false
$seenBooks = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$books = New-Object System.Collections.Generic.List[System.IO.FileInfo]
foreach ($item in $inputItems) {
    if ($item.PSIsContainer) {
        $hasDirectoryInput = $true
        $directoryBooks = Get-ChildItem -LiteralPath $item.FullName -File |
            Where-Object { $supportedExtensions -contains $_.Extension.ToLowerInvariant() }
        foreach ($book in $directoryBooks) {
            if ($seenBooks.Add($book.FullName)) { $books.Add($book) | Out-Null }
        }
        continue
    }

    if ($supportedExtensions -notcontains $item.Extension.ToLowerInvariant()) {
        throw "Unsupported input format: $($item.FullName). Supported formats: EPUB, AZW3."
    }
    if ($seenBooks.Add($item.FullName)) { $books.Add([System.IO.FileInfo]$item) | Out-Null }
}

$books = @($books | Sort-Object @{ Expression = { Get-NaturalSortKey $_.BaseName } }, Name)
if ($books.Count -eq 0) {
    throw "No EPUB/AZW3 files found in the supplied input path(s)."
}
if ($OutputFile -and $books.Count -ne 1) {
    throw "-OutputFile can only be used with exactly one input book."
}

$singleFileBesideSource = $books.Count -eq 1 -and -not $hasDirectoryInput -and -not $OutputDir -and -not $OutputFile
if ($OutputFile) {
    $resolvedOutputFile = Resolve-PathFromScriptDir $OutputFile
    $outputDirectory = Split-Path -Parent $resolvedOutputFile
} elseif ($singleFileBesideSource) {
    $resolvedOutputFile = [System.IO.Path]::ChangeExtension($books[0].FullName, ".txt")
    $outputDirectory = Split-Path -Parent $resolvedOutputFile
} elseif ($OutputDir) {
    $outputDirectory = Resolve-PathFromScriptDir $OutputDir
} elseif ($usingDefaultInput) {
    $outputDirectory = Join-Path $scriptDir "output"
} elseif ($inputItems.Count -eq 1 -and $inputItems[0].PSIsContainer) {
    $outputDirectory = Join-Path $inputItems[0].FullName "output"
} else {
    $outputDirectory = Join-Path $scriptDir "output"
}

New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null
$outputDirectory = (Resolve-Path -LiteralPath $outputDirectory).Path

$resolvedCalibreConfigDir = if ([string]::IsNullOrWhiteSpace($CalibreConfigDir)) {
    Join-Path (Join-Path $scriptDir '_tmp') 'calibre-config'
} else {
    Resolve-PathFromScriptDir $CalibreConfigDir
}
New-Item -ItemType Directory -Force -Path $resolvedCalibreConfigDir | Out-Null
$env:CALIBRE_CONFIG_DIRECTORY = $resolvedCalibreConfigDir

$ebookConvert = Resolve-CalibreCommand
$titleRecoveryMap = if ([string]::IsNullOrWhiteSpace($TitleRecoveryMapPath)) {
    $null
} else {
    Read-EpubTitleRecoveryMap -Path $TitleRecoveryMapPath
}
$rtSearch = '(?is)<rt\b[^>]*>.*?</rt>'
$rpSearch = '(?is)<rp\b[^>]*>.*?</rp>'
$rubyTagSearch = '(?is)</?ruby\b[^>]*>|</?rb\b[^>]*>'
$usedOutputPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$converted = New-Object System.Collections.Generic.List[object]

foreach ($book in $books) {
    $title = Get-CleanTitle $book
    if ($resolvedOutputFile) {
        $txtPath = $resolvedOutputFile
        $usedOutputPaths.Add($txtPath) | Out-Null
    } else {
        $txtPath = Get-UniqueOutputPath -Directory $outputDirectory -BaseName $title -UsedPaths $usedOutputPaths
    }

    $preparedEpub = $null
    try {
        $conversionSource = $book.FullName
        $titleRecoveryEntries = @()
        if ($book.Extension.ToLowerInvariant() -eq '.epub') {
            if ($titleRecoveryMap) {
                $bookHash = (Get-FileHash -LiteralPath $book.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
                if ($bookHash -eq [string]$titleRecoveryMap.EpubSha256) {
                    $titleRecoveryEntries = @($titleRecoveryMap.Entries)
                } elseif ($books.Count -eq 1) {
                    throw "Title recovery map targets a different EPUB: $($book.FullName)"
                }
            }
            $preparedEpub = New-EpubWithRecoveredTocTitles `
                -SourcePath $book.FullName `
                -TemporaryDirectory $resolvedCalibreConfigDir `
                -TitleRecoveryEntries $titleRecoveryEntries
            $conversionSource = [string]$preparedEpub.Path
            foreach ($recovered in @($preparedEpub.RecoveredTitles)) {
                Write-Host ("Recovered EPUB TOC title: {0} ({1})" -f $recovered.Title, $recovered.Entry)
            }
        }

        Write-Host ("Converting: {0}" -f $book.Name)
        $arguments = @(
            $conversionSource,
            $txtPath,
            "--txt-output-encoding=utf-8",
            "--txt-output-formatting=plain",
            "--newline=windows",
            "--max-line-length=0",
            "--sr1-search=$rtSearch",
            "--sr1-replace=",
            "--sr2-search=$rpSearch",
            "--sr2-replace=",
            "--sr3-search=$rubyTagSearch",
            "--sr3-replace="
        )

        & $ebookConvert @arguments
        if ($LASTEXITCODE -ne 0) {
            throw "Calibre failed while converting: $($book.FullName)"
        }
        $tocPlaceholders = @($preparedEpub.TocPlaceholders)
        if ($tocPlaceholders.Count -gt 0) {
            $convertedText = [System.IO.File]::ReadAllText($txtPath, [System.Text.Encoding]::UTF8)
            $newline = if ($convertedText.Contains("`r`n")) { "`r`n" } else { "`n" }
            foreach ($placeholder in $tocPlaceholders) {
                $anchorIndex = $convertedText.IndexOf([string]$placeholder.AnchorText, [StringComparison]::Ordinal)
                if ($anchorIndex -lt 0) {
                    throw "Calibre dropped the temporary EPUB TOC insertion anchor: $($placeholder.AnchorText)"
                }
                $lineEnd = $convertedText.IndexOf("`n", $anchorIndex)
                $insertIndex = if ($lineEnd -ge 0) { $lineEnd + 1 } else { $convertedText.Length }
                $convertedText = $convertedText.Insert($insertIndex, ([string]$placeholder.Text + $newline))
            }
            [System.IO.File]::WriteAllText($txtPath, $convertedText, (New-Object System.Text.UTF8Encoding($false)))
        }
    } finally {
        if ($preparedEpub -and $preparedEpub.TemporaryPath -and (Test-Path -LiteralPath $preparedEpub.TemporaryPath -PathType Leaf)) {
            Remove-Item -LiteralPath $preparedEpub.TemporaryPath -Force
        }
    }

    $converted.Add([pscustomobject]@{
        Title = $title
        Source = $book.FullName
        Path = $txtPath
    }) | Out-Null
}

$shouldMerge = -not $NoMerge -and -not $OutputFile -and ($hasDirectoryInput -or $books.Count -gt 1)
$mergedPath = $null
if ($shouldMerge) {
    $mergedPath = Join-Path $outputDirectory $MergedFileName
    if ($usedOutputPaths.Contains($mergedPath)) {
        throw "Merged output conflicts with a converted TXT file: $mergedPath"
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    $writer = New-Object System.IO.StreamWriter($mergedPath, $false, $utf8NoBom)
    try {
        foreach ($item in $converted) {
            $writer.WriteLine('=' * 60)
            $writer.WriteLine($item.Title)
            $writer.WriteLine('=' * 60)
            $writer.WriteLine()
            $writer.Write([System.IO.File]::ReadAllText($item.Path, [System.Text.Encoding]::UTF8))
            $writer.WriteLine()
            $writer.WriteLine()
        }
    } finally {
        $writer.Dispose()
    }
}

Write-Host ""
Write-Host ("Done. Converted {0} file(s)." -f $converted.Count)
foreach ($item in $converted) {
    Write-Host ("TXT: {0}" -f $item.Path)
}
if ($mergedPath) { Write-Host ("Merged: {0}" -f $mergedPath) }
