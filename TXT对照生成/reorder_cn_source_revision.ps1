[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$CnStartId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$CnEndId,
    [Parameter(Mandatory = $true)][ValidateCount(2, 20)][string[]]$NewOrderIds,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$SourceEpubPath,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$SourceEpubEntryPath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[0-9a-fA-F]{64}$')][string]$SourceEpubSha256,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$EvidenceReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Read-Utf8TextWithBom {
    param([Parameter(Mandatory = $true)][string]$Path)
    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    $offset = if ($hasBom) { 3 } else { 0 }
    $encoding = [System.Text.UTF8Encoding]::new($false, $true)
    $text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset)
    return [pscustomobject]@{ Text = $text; HasBom = $hasBom }
}

function Get-TextLineTokens {
    param([Parameter(Mandatory = $true)][string]$Text)
    $tokens = New-Object System.Collections.Generic.List[object]
    $position = 0
    while ($position -lt $Text.Length) {
        $newline = $Text.IndexOfAny([char[]]@("`r", "`n"), $position)
        if ($newline -lt 0) {
            $tokens.Add([pscustomobject]@{ Text = $Text.Substring($position); Ending = '' }) | Out-Null
            break
        }
        $endingLength = if ($Text[$newline] -eq "`r" -and $newline + 1 -lt $Text.Length -and $Text[$newline + 1] -eq "`n") { 2 } else { 1 }
        $tokens.Add([pscustomobject]@{
            Text = $Text.Substring($position, $newline - $position)
            Ending = $Text.Substring($newline, $endingLength)
        }) | Out-Null
        $position = $newline + $endingLength
    }
    return @($tokens.ToArray())
}

function Normalize-BlockLine {
    param([Parameter(Mandatory = $true)][string]$Text)
    return ($Text.Trim() -replace "`t", ' ')
}

function Get-TextSha256 {
    param([Parameter(Mandatory = $true)][string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}

function Assert-BlocksPreservedExceptPermutation {
    param(
        [Parameter(Mandatory = $true)]$OldBlocks,
        [Parameter(Mandatory = $true)]$NewBlocks,
        [Parameter(Mandatory = $true)][string[]]$RangeIds,
        [Parameter(Mandatory = $true)][string[]]$NewOrderIds
    )
    if ($OldBlocks.JP.Count -ne $NewBlocks.JP.Count -or $OldBlocks.CN.Count -ne $NewBlocks.CN.Count) {
        throw 'CN source reorder changed a JP or CN paragraph count.'
    }
    foreach ($language in @('JP', 'CN')) {
        $oldRows = if ($language -eq 'JP') { @($OldBlocks.JP) } else { @($OldBlocks.CN) }
        $newRows = if ($language -eq 'JP') { @($NewBlocks.JP) } else { @($NewBlocks.CN) }
        for ($i = 0; $i -lt $oldRows.Count; $i++) {
            foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind')) {
                if ([string]$oldRows[$i].$property -cne [string]$newRows[$i].$property) {
                    throw "CN source reorder changed $language block $($i + 1) property $property."
                }
            }
            $expectedContent = [string]$oldRows[$i].Content
            if ($language -eq 'CN' -and $RangeIds -contains [string]$oldRows[$i].ID) {
                $position = [Array]::IndexOf($RangeIds, [string]$oldRows[$i].ID)
                $sourceId = $NewOrderIds[$position]
                $expectedContent = [string]$OldBlocks.ById[$sourceId].Content
            }
            if ([string]$expectedContent -cne [string]$newRows[$i].Content) {
                throw "CN source reorder produced unexpected $language text at block $($i + 1)."
            }
        }
    }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookRoot = Split-Path -Parent $resolvedAlignment
$bookPath = Join-Path $bookRoot 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments cannot receive a CN source reorder.' }
if ($state.current_job_id) { throw "CN source reorder requires current_job_id to be empty: $($state.current_job_id)" }
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'current_job.json') -PathType Leaf) {
    throw 'A current_job.json exists although state.json has no current_job_id; preserve the run and resolve the inconsistent job state.'
}
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) { throw 'book.json does not describe the requested alignment directory.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'state.json blocks hash does not match blocks.tsv.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$book.blocks_sha256) { throw 'book.json blocks hash does not match blocks.tsv.' }
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) { throw 'alignment_config.json changed after initialization.' }

$oldBlocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
$oldCnPath = [IO.Path]::GetFullPath([string]$book.cn_input.copied_path)
$oldSourcePath = [IO.Path]::GetFullPath([string]$book.cn_input.source_path)
if (-not (Test-Path -LiteralPath $oldCnPath -PathType Leaf) -or -not (Test-Path -LiteralPath $oldSourcePath -PathType Leaf)) {
    throw 'Frozen CN input or converted CN source is missing.'
}
if ((Get-FileSha256 -Path $oldCnPath) -ne [string]$book.cn_input.sha256) { throw 'Frozen CN input hash does not match book.json.' }
if ([int]$book.cn_input.paragraphs -ne $oldBlocks.CN.Count -or [int]$state.cn_end_index -ne $oldBlocks.CN.Count) {
    throw 'CN paragraph count does not match book.json, state.json, and blocks.tsv.'
}

if (-not $oldBlocks.ById.ContainsKey($CnStartId) -or -not $oldBlocks.ById.ContainsKey($CnEndId)) { throw 'The requested CN ID range is not present in blocks.tsv.' }
$startIndex = [int]$oldBlocks.ById[$CnStartId].Index
$endIndex = [int]$oldBlocks.ById[$CnEndId].Index
if ($endIndex -lt $startIndex -or ($endIndex - $startIndex + 1) -ne $NewOrderIds.Count) {
    throw 'CN start/end range must be in ascending order and match NewOrderIds count.'
}
if ($startIndex -lt [int]$state.cn_next_index) { throw "CN source reorder touches committed CN prefix at index $startIndex; next uncommitted index is $($state.cn_next_index)." }
$rangeRows = @($oldBlocks.CN | Where-Object { [int]$_.Index -ge $startIndex -and [int]$_.Index -le $endIndex })
if ($rangeRows.Count -ne $NewOrderIds.Count) { throw 'Requested CN IDs do not form a complete contiguous paragraph range.' }
$rangeIds = @($rangeRows | ForEach-Object { [string]$_.ID })
$originalSorted = @($rangeIds | Sort-Object)
$newSorted = @($NewOrderIds | Sort-Object)
if (($originalSorted -join "`n") -cne ($newSorted -join "`n")) { throw 'NewOrderIds must be an exact permutation of the requested CN range, with no missing or duplicate IDs.' }
if (($rangeIds -join "`n") -ceq ($NewOrderIds -join "`n")) { throw 'NewOrderIds is identical to the existing source order; no reorder is needed.' }
if ($NewOrderIds | Group-Object | Where-Object Count -gt 1) { throw 'NewOrderIds contains duplicate IDs.' }

$sourceEpub = [IO.Path]::GetFullPath($SourceEpubPath)
$outputBookRoot = [IO.Path]::GetFullPath([string]$book.book_root)
$bookRootPrefix = $outputBookRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $sourceEpub.StartsWith($bookRootPrefix, [StringComparison]::OrdinalIgnoreCase)) { throw 'SourceEpubPath must point to the preserved original EPUB inside this book root.' }
if (-not (Test-Path -LiteralPath $sourceEpub -PathType Leaf)) { throw "Source EPUB is missing: $sourceEpub" }
$sourceEpubHash = Get-FileSha256 -Path $sourceEpub
if ($sourceEpubHash -ne $SourceEpubSha256.ToLowerInvariant()) { throw 'Source EPUB SHA256 does not match the supplied evidence hash.' }
if ([string]::IsNullOrWhiteSpace($ApprovalReference) -or $ApprovalReference -match '^(?i)(self|agent|ai)[ -]?approved') {
    throw 'ApprovalReference must identify the user approval; the AI cannot approve CN source reordering.'
}
if ([string]::IsNullOrWhiteSpace($EvidenceReference) -or $EvidenceReference -notmatch [regex]::Escape($SourceEpubHash)) {
    throw 'EvidenceReference must cite the verified Source EPUB SHA256.'
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [IO.Compression.ZipFile]::OpenRead($sourceEpub)
try {
    $matchingEntries = @($archive.Entries | Where-Object { [string]$_.FullName -ceq $SourceEpubEntryPath })
    if ($matchingEntries.Count -ne 1) { throw "Source EPUB entry must be unique: $SourceEpubEntryPath" }
    $entryStream = $matchingEntries[0].Open()
    try {
        $settings = [System.Xml.XmlReaderSettings]::new()
        $settings.DtdProcessing = [System.Xml.DtdProcessing]::Ignore
        $settings.XmlResolver = $null
        $xmlReader = [System.Xml.XmlReader]::Create($entryStream, $settings)
        try {
            $xml = [System.Xml.XmlDocument]::new()
            $xml.XmlResolver = $null
            $xml.Load($xmlReader)
        } finally { $xmlReader.Dispose() }
    } finally { $entryStream.Dispose() }
} finally { $archive.Dispose() }

$sourceParagraphs = @($xml.SelectNodes('//*[local-name()="p"]') | ForEach-Object { [string]$_.InnerText.Trim() })
foreach ($row in $rangeRows) {
    $occurrences = @($sourceParagraphs | Where-Object { $_ -ceq [string]$row.Content }).Count
    if ($occurrences -ne 1) { throw "CN $($row.ID) must appear exactly once as an EPUB paragraph; found $occurrences." }
}
$oldTextInfo = Read-Utf8TextWithBom -Path $oldCnPath
$lineTokens = @(Get-TextLineTokens -Text $oldTextInfo.Text)
$paragraphTokenIndexes = New-Object System.Collections.Generic.List[int]
for ($i = 0; $i -lt $lineTokens.Count; $i++) {
    if (-not [string]::IsNullOrWhiteSpace([string]$lineTokens[$i].Text)) { $paragraphTokenIndexes.Add($i) | Out-Null }
}
if ($paragraphTokenIndexes.Count -ne $oldBlocks.CN.Count) { throw 'CN source paragraph lines do not map one-to-one to frozen CN blocks; no reorder was applied.' }
for ($i = 0; $i -lt $oldBlocks.CN.Count; $i++) {
    if ((Normalize-BlockLine -Text ([string]$lineTokens[$paragraphTokenIndexes[$i]].Text)) -cne [string]$oldBlocks.CN[$i].Content) {
        throw "CN source line $($i + 1) does not match blocks.tsv; no reorder was applied."
    }
}

$replacementLines = @($lineTokens | ForEach-Object { [string]$_.Text })
for ($i = 0; $i -lt $NewOrderIds.Count; $i++) {
    $targetLineIndex = $paragraphTokenIndexes[$startIndex - 1 + $i]
    $sourcePosition = [Array]::IndexOf($rangeIds, [string]$NewOrderIds[$i])
    $sourceLineIndex = $paragraphTokenIndexes[$startIndex - 1 + $sourcePosition]
    $replacementLines[$targetLineIndex] = [string]$lineTokens[$sourceLineIndex].Text
}
$newTextBuilder = [System.Text.StringBuilder]::new()
for ($i = 0; $i -lt $lineTokens.Count; $i++) {
    [void]$newTextBuilder.Append($replacementLines[$i])
    [void]$newTextBuilder.Append([string]$lineTokens[$i].Ending)
}
$newText = $newTextBuilder.ToString()
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$newBytes = $utf8NoBom.GetBytes($newText)
if ($oldTextInfo.HasBom) {
    $bom = [byte[]]@(0xEF, 0xBB, 0xBF)
    $withBom = New-Object byte[] ($bom.Length + $newBytes.Length)
    [Array]::Copy($bom, 0, $withBom, 0, $bom.Length)
    [Array]::Copy($newBytes, 0, $withBom, $bom.Length, $newBytes.Length)
    $newBytes = $withBom
}

$projectRoot = Split-Path -Parent $scriptDir
$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('cn-source-reorder-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'
$stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null
$stageCnPath = Join-Path $stageInput ([IO.Path]::GetFileName($oldCnPath))
$stageJpPath = Join-Path $stageInput ([IO.Path]::GetFileName([string]$book.jp_input.copied_path))
[IO.File]::WriteAllBytes($stageCnPath, $newBytes)
Copy-Item -LiteralPath ([string]$book.jp_input.copied_path) -Destination $stageJpPath
try {
    & (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $stageInput -WorkingDir $stageWorking
    $newBlocksPath = Join-Path $stageWorking 'blocks.tsv'
    $newBlocks = Get-BlocksData -BlocksPath $newBlocksPath
    Assert-BlocksPreservedExceptPermutation -OldBlocks $oldBlocks -NewBlocks $newBlocks -RangeIds $rangeIds -NewOrderIds $NewOrderIds
    $newBlocksHash = Get-FileSha256 -Path $newBlocksPath
    $newCnHash = (Get-FileHash -LiteralPath $stageCnPath -Algorithm SHA256).Hash.ToLowerInvariant()
    $sourcePath = [IO.Path]::GetFullPath([string]$book.cn_input.source_path)
    $stateHashBefore = Get-FileSha256 -Path $statePath
    $bookHashBefore = Get-FileSha256 -Path $bookPath
    $blocksHashBefore = Get-FileSha256 -Path ([string]$state.blocks_path)
    $cnHashBefore = Get-FileSha256 -Path $oldCnPath
    $sourceHashBefore = Get-FileSha256 -Path $sourcePath
    $epochBefore = [ordered]@{
        jp_next_index = [int]$state.jp_next_index
        cn_next_index = [int]$state.cn_next_index
        job_number = [int]$state.job_number
        batch_number = [int]$state.batch_number
        batch_jobs = [int]$state.batch_jobs
        batch_jp_paragraphs = [int]$state.batch_jp_paragraphs
        batch_input_characters = [int]$state.batch_input_characters
        cn_paragraphs = $oldBlocks.CN.Count
    }
    $contentAudit = @($rangeIds | ForEach-Object {
        [ordered]@{ id = $_; content_sha256 = Get-TextSha256 -Text ([string]$oldBlocks.ById[$_].Content) }
    })
    $revision = [ordered]@{
        action = 'cn_source_reordered'
        recovery_mode = 'controlled_paragraph_permutation'
        change_type = 'reorder'
        cn_start_id = $CnStartId
        cn_end_id = $CnEndId
        cn_start_index = $startIndex
        cn_end_index = $endIndex
        previous_order = $rangeIds
        current_order = @($NewOrderIds)
        paragraph_count_before = $oldBlocks.CN.Count
        paragraph_count_after = $newBlocks.CN.Count
        previous_cn_input_sha256 = $cnHashBefore
        current_cn_input_sha256 = $newCnHash
        previous_source_sha256 = $sourceHashBefore
        current_source_sha256 = $sourceHashBefore
        previous_blocks_sha256 = $blocksHashBefore
        current_blocks_sha256 = $newBlocksHash
        source_epub_path = $sourceEpub
        source_epub_sha256 = $sourceEpubHash
        source_epub_entry_path = $SourceEpubEntryPath
        evidence_reference = $EvidenceReference.Trim()
        approval_reference = $ApprovalReference.Trim()
        content_sha256 = $contentAudit
        cursors_before = $epochBefore
        reason = $Reason.Trim()
    }

    Write-Host ("Validated CN reorder {0}..{1}: {2}." -f $CnStartId, $CnEndId, ($NewOrderIds -join ' -> '))
    Write-Host ("CN paragraph count remains {0}; JP/CN cursors remain {1}/{2}; job number remains {3}." -f $newBlocks.CN.Count, $state.jp_next_index, $state.cn_next_index, $state.job_number)
    Write-Host ("Verified each reordered paragraph occurs uniquely in the original EPUB: {0} [{1}] SHA256 {2}." -f $sourceEpub, $SourceEpubEntryPath, $sourceEpubHash)
    if (-not $Apply) {
        Write-Host 'Dry-run only: no formal files were changed. Re-run with the same parameters and -Apply after reviewing the exact permutation.'
        return
    }

    if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or
        (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore -or
        (Get-FileSha256 -Path ([string]$state.blocks_path)) -ne $blocksHashBefore -or
        (Get-FileSha256 -Path $oldCnPath) -ne $cnHashBefore -or
        (Get-FileSha256 -Path $sourcePath) -ne $sourceHashBefore -or
        (Get-FileSha256 -Path $sourceEpub) -ne $sourceEpubHash) {
        throw 'A source, state, or EPUB evidence file changed during reorder preparation; no files were updated.'
    }

    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("cn-source-reorder-$stamp")
    New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
    $archivedFiles = New-Object System.Collections.Generic.List[object]
    $archiveTargets = @(
        @{ Path = $oldCnPath; Name = 'cn_input.before.txt' },
        @{ Path = $sourcePath; Name = 'cn_source.before.txt' },
        @{ Path = [string]$state.blocks_path; Name = 'blocks.before.tsv' },
        @{ Path = $statePath; Name = 'state.before.json' },
        @{ Path = $bookPath; Name = 'book.before.json' }
    )
    foreach ($item in $archiveTargets) {
        $destination = Join-Path $revisionDir $item.Name
        Copy-Item -LiteralPath $item.Path -Destination $destination
        $hash = Get-FileSha256 -Path $item.Path
        if ((Get-FileSha256 -Path $destination) -ne $hash) { throw "Archive hash mismatch for $($item.Name)." }
        $archivedFiles.Add([ordered]@{ name = $item.Name; sha256 = $hash }) | Out-Null
    }

    $stateBefore = Read-JsonFile -Path $statePath
    $bookBefore = Read-JsonFile -Path $bookPath
    $stateAfter = $stateBefore | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $bookAfter = $bookBefore | ConvertTo-Json -Depth 30 | ConvertFrom-Json
    $sourceRevision = [ordered]@{
        applied_at = (Get-Date).ToString('o')
        run_id = [string]$stateBefore.run_id
        action = $revision.action
        recovery_mode = $revision.recovery_mode
        change_type = $revision.change_type
        cn_start_id = $revision.cn_start_id
        cn_end_id = $revision.cn_end_id
        cn_start_index = $revision.cn_start_index
        cn_end_index = $revision.cn_end_index
        previous_order = $revision.previous_order
        current_order = $revision.current_order
        paragraph_count_before = $revision.paragraph_count_before
        paragraph_count_after = $revision.paragraph_count_after
        previous_cn_input_sha256 = $revision.previous_cn_input_sha256
        current_cn_input_sha256 = $revision.current_cn_input_sha256
        previous_source_sha256 = $revision.previous_source_sha256
        current_source_sha256 = $revision.current_source_sha256
        previous_blocks_sha256 = $revision.previous_blocks_sha256
        current_blocks_sha256 = $revision.current_blocks_sha256
        source_epub_path = $revision.source_epub_path
        source_epub_sha256 = $revision.source_epub_sha256
        source_epub_entry_path = $revision.source_epub_entry_path
        evidence_reference = $revision.evidence_reference
        approval_reference = $revision.approval_reference
        content_sha256 = $revision.content_sha256
        cursors_before = $revision.cursors_before
        reason = $revision.reason
        revision_dir = $revisionDir
    }
    $stateAfter.cn_end_index = [int]$stateBefore.cn_end_index
    $stateAfter.blocks_sha256 = $newBlocksHash
    $stateAfter.updated_at = (Get-Date).ToString('o')
    $stateRevisions = if (@($stateBefore.PSObject.Properties.Name) -contains 'source_revisions') { @($stateBefore.source_revisions) } else { @() }
    $bookRevisions = if (@($bookBefore.PSObject.Properties.Name) -contains 'source_revisions') { @($bookBefore.source_revisions) } else { @() }
    $stateRevisionList = @($stateRevisions + $sourceRevision)
    if (@($stateAfter.PSObject.Properties.Name) -contains 'source_revisions') {
        $stateAfter.source_revisions = $stateRevisionList
    } else {
        $stateAfter | Add-Member -MemberType NoteProperty -Name source_revisions -Value $stateRevisionList
    }
    $bookAfter.blocks_sha256 = $newBlocksHash
    $bookAfter.cn_input.sha256 = $newCnHash
    $bookAfter.cn_input.paragraphs = $newBlocks.CN.Count
    $bookRevisionList = @($bookRevisions + $sourceRevision)
    if (@($bookAfter.PSObject.Properties.Name) -contains 'source_revisions') {
        $bookAfter.source_revisions = $bookRevisionList
    } else {
        $bookAfter | Add-Member -MemberType NoteProperty -Name source_revisions -Value $bookRevisionList
    }

    $revisionManifest = [ordered]@{
        schema_version = 1
        run_id = [string]$stateBefore.run_id
        created_at = (Get-Date).ToString('o')
        action = $revision.action
        reason = $Reason.Trim()
        source_revision = $sourceRevision
        archived_files = @($archivedFiles.ToArray())
    }
    $manifestPath = Join-Path $revisionDir 'cn-source-reorder.json'
    Write-JsonAtomic -Path $manifestPath -Value $revisionManifest

    $tempTargets = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($target in @(@{ Path = $oldCnPath; Bytes = $newBytes }, @{ Path = [string]$state.blocks_path; Bytes = [IO.File]::ReadAllBytes($newBlocksPath) })) {
            $temp = Join-Path (Split-Path -Parent $target.Path) ('.{0}.{1}.reorder.tmp' -f [IO.Path]::GetFileName($target.Path), $PID)
            [IO.File]::WriteAllBytes($temp, [byte[]]$target.Bytes)
            $tempTargets.Add([pscustomobject]@{ Temp = $temp; Destination = $target.Path }) | Out-Null
        }
        foreach ($target in $tempTargets) { Move-Item -LiteralPath $target.Temp -Destination $target.Destination -Force }
        Write-JsonAtomic -Path $bookPath -Value $bookAfter
        Write-JsonAtomic -Path $statePath -Value $stateAfter

        if ((Get-FileSha256 -Path $oldCnPath) -ne $newCnHash -or
            (Get-FileSha256 -Path $sourcePath) -ne $sourceHashBefore -or
            (Get-FileSha256 -Path ([string]$state.blocks_path)) -ne $newBlocksHash) {
            throw 'Post-apply CN input/source/blocks hash verification failed.'
        }
        $stateVerified = Read-JsonFile -Path $statePath
        $bookVerified = Read-JsonFile -Path $bookPath
        if ([int]$stateVerified.jp_next_index -ne $epochBefore.jp_next_index -or
            [int]$stateVerified.cn_next_index -ne $epochBefore.cn_next_index -or
            [int]$stateVerified.job_number -ne $epochBefore.job_number -or
            [int]$stateVerified.cn_end_index -ne $epochBefore.cn_paragraphs -or
            [string]$stateVerified.blocks_sha256 -ne $newBlocksHash -or
            [string]$bookVerified.cn_input.sha256 -ne $newCnHash) {
            throw 'Post-apply state/book verification failed; cursors or paragraph counts changed.'
        }
    } catch {
        foreach ($item in $archiveTargets) {
            $archivedPath = Join-Path $revisionDir $item.Name
            if (Test-Path -LiteralPath $archivedPath -PathType Leaf) { Copy-Item -LiteralPath $archivedPath -Destination $item.Path -Force }
        }
        foreach ($target in $tempTargets) { if (Test-Path -LiteralPath $target.Temp -PathType Leaf) { Remove-Item -LiteralPath $target.Temp -Force } }
        throw
    }

    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'cn_source_reordered' -Data ([ordered]@{
        run_id = [string]$stateAfter.run_id
        revision_dir = $revisionDir
        revision_manifest_sha256 = Get-FileSha256 -Path $manifestPath
        cn_start_id = $CnStartId
        cn_end_id = $CnEndId
        previous_order = $rangeIds
        current_order = @($NewOrderIds)
        paragraph_count = $newBlocks.CN.Count
        jp_cursor = [int]$stateAfter.jp_next_index
        cn_cursor = [int]$stateAfter.cn_next_index
        job_number = [int]$stateAfter.job_number
        source_epub_sha256 = $sourceEpubHash
        source_epub_entry_path = $SourceEpubEntryPath
        approval_reference = $ApprovalReference.Trim()
    })
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'cn_source_reordered' -Message 'A user-approved CN paragraph reorder was applied without changing paragraph count or cursors.'
    Write-Host "Applied CN source reorder: $revisionDir"
    Write-Host ("Preserved {0} paragraphs and cursors JP {1}; CN {2}; job number {3}." -f $newBlocks.CN.Count, $stateAfter.jp_next_index, $stateAfter.cn_next_index, $stateAfter.job_number)
    Write-Host 'Create the same-number replacement job and review the corrected source boundary.'
} finally {
    if (Test-Path -LiteralPath $stageRoot -PathType Container) { Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue }
}
