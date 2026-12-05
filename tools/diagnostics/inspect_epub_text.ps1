param(
    [Parameter(Mandatory = $true)][string]$EpubPath,
    [Parameter(Mandatory = $true)][string]$Pattern
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead([IO.Path]::GetFullPath($EpubPath))
try {
    foreach ($entry in $zip.Entries | Where-Object { $_.FullName -match '\.(xhtml|html?)$' }) {
        $reader = [IO.StreamReader]::new($entry.Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($text -match $Pattern) {
            $plain = [regex]::Replace($text, '<[^>]+>', ' ')
            $plain = [regex]::Replace($plain, '\s+', ' ')
            $match = [regex]::Match($plain, $Pattern)
            Write-Output ('ENTRY=' + $entry.FullName)
            if ($match.Success) {
                $start = [Math]::Max(0, $match.Index - 300)
                $length = [Math]::Min(1000, $plain.Length - $start)
                Write-Output $plain.Substring($start, $length)
            }
        }
    }
} finally {
    $zip.Dispose()
}
