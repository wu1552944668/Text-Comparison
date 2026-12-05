[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string[]]$Path,
    [string]$Filter = '',
    [int]$PreviewChars = 240,
    [switch]$Json
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-EpubSummary {
    param([Parameter(Mandatory = $true)][string]$FilePath, [int]$MaxChars)
    $resolved = [IO.Path]::GetFullPath($FilePath)
    $ext = [IO.Path]::GetExtension($resolved).ToLowerInvariant()
    if ($ext -ne '.epub') {
        return [pscustomobject]@{
            file = [IO.Path]::GetFileName($resolved)
            path = $resolved
            format = $ext.TrimStart('.')
            title = ''
            language = ''
            detected_lang = 'UNKNOWN_NON_EPUB'
            preview = '(non-EPUB; inspect via convert or filename)'
        }
    }

    $zip = [IO.Compression.ZipFile]::OpenRead($resolved)
    try {
        $title = ''
        $language = ''
        $opfEntry = $zip.Entries | Where-Object { $_.FullName -match '(?i)\.opf$' } | Select-Object -First 1
        if ($null -ne $opfEntry) {
            $reader = [IO.StreamReader]::new($opfEntry.Open(), [Text.Encoding]::UTF8)
            try { $opfText = $reader.ReadToEnd() } finally { $reader.Dispose() }
            if ($opfText -match '<(?:[a-zA-Z0-9_-]+:)?title\b[^>]*>([^<]+)</(?:[a-zA-Z0-9_-]+:)?title>') {
                $title = [Net.WebUtility]::HtmlDecode($Matches[1]).Trim()
            }
            if ($opfText -match '<(?:[a-zA-Z0-9_-]+:)?language\b[^>]*>([^<]+)</(?:[a-zA-Z0-9_-]+:)?language>') {
                $language = [Net.WebUtility]::HtmlDecode($Matches[1]).Trim()
            }
        }

        $samples = New-Object System.Collections.Generic.List[string]
        $totalLen = 0
        $htmlEntries = @($zip.Entries | Where-Object { $_.FullName -match '(?i)\.(xhtml|html?)$' -and $_.FullName -notmatch '(?i)(nav|toc|cover|colophon)' } | Sort-Object FullName)
        foreach ($entry in $htmlEntries) {
            if ($totalLen -ge ($MaxChars * 2)) { break }
            $reader = [IO.StreamReader]::new($entry.Open(), [Text.Encoding]::UTF8)
            try { $raw = $reader.ReadToEnd() } finally { $reader.Dispose() }
            $body = if ($raw -match '(?is)<body[^>]*>(.*)</body>') { $Matches[1] } else { $raw }
            $body = [regex]::Replace($body, '(?is)<(rt|rp|style|script)\b[^>]*>.*?</\1>', '')
            $plain = [Net.WebUtility]::HtmlDecode([regex]::Replace($body, '<[^>]+>', ' '))
            $plain = ([regex]::Replace($plain, '\s+', ' ')).Trim()
            if ($plain.Length -ge 20) {
                $samples.Add($plain) | Out-Null
                $totalLen += $plain.Length
            }
        }
        $joined = ($samples -join ' ')
        if ($joined.Length -gt $MaxChars) { $joined = $joined.Substring(0, $MaxChars) }

        $kanaCount = ([regex]::Matches(($title + ' ' + $joined), '[\p{IsHiragana}\p{IsKatakana}]')).Count
        $hanCount = ([regex]::Matches(($title + ' ' + $joined), '[\p{IsCJKUnifiedIdeographs}]')).Count
        $detected = if ($kanaCount -gt 0 -and ($hanCount -eq 0 -or ($kanaCount / [Math]::Max(1, $hanCount)) -ge 0.05)) {
            'JP'
        } elseif ($hanCount -gt 0) {
            'CN'
        } else {
            'UNK'
        }

        return [pscustomobject]@{
            file = [IO.Path]::GetFileName($resolved)
            path = $resolved
            format = 'epub'
            title = $title
            language = $language
            detected_lang = $detected
            preview = $joined
        }
    } finally {
        $zip.Dispose()
    }
}

$items = New-Object System.Collections.Generic.List[string]
foreach ($p in $Path) {
    $resolved = [IO.Path]::GetFullPath($p)
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        foreach ($f in @(Get-ChildItem -LiteralPath $resolved -File | Where-Object { $_.Extension.ToLowerInvariant() -in @('.epub', '.azw3') } | Sort-Object Name)) {
            $items.Add($f.FullName) | Out-Null
        }
    } elseif (Test-Path -LiteralPath $resolved -PathType Leaf) {
        $items.Add($resolved) | Out-Null
    } else {
        throw "Path not found: $p"
    }
}

$results = New-Object System.Collections.Generic.List[object]
foreach ($item in $items) {
    $name = [IO.Path]::GetFileName($item)
    if (-not [string]::IsNullOrWhiteSpace($Filter) -and $name -notmatch $Filter) { continue }
    $results.Add((Get-EpubSummary -FilePath $item -MaxChars $PreviewChars)) | Out-Null
}
if ($Json) {
    $results | ConvertTo-Json -Depth 4
} else {
    $results | Format-List file, title, language, detected_lang, preview
}
