[CmdletBinding(DefaultParameterSetName = 'RecoveredTxt')]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true, ParameterSetName = 'RecoveredTxt')]
    [ValidateNotNullOrEmpty()][string]$RecoveredJpTxt,
    [Parameter(Mandatory = $true, ParameterSetName = 'ImageDraft')]
    [ValidateNotNullOrEmpty()][string]$ImageDraftPath,
    [Parameter(Mandatory = $true, ParameterSetName = 'ImageDraft')]
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ReviewedDraftSha256,
    [Parameter(Mandatory = $true, ParameterSetName = 'ImageDraft')]
    [ValidateNotNullOrEmpty()][string]$ReviewReference,
    [Parameter(Mandatory = $true, ParameterSetName = 'Replacement')]
    [ValidateNotNullOrEmpty()][string]$SourceEpubPath,
    [Parameter(Mandatory = $true, ParameterSetName = 'Replacement')]
    [ValidateNotNullOrEmpty()][string]$SourceEpubEntryPath,
    [Parameter(Mandatory = $true, ParameterSetName = 'Replacement')]
    [ValidateNotNullOrEmpty()][string]$ReplaceJpId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Replacement')]
    [ValidateNotNullOrEmpty()][string]$ExpectedOldText,
    [Parameter(Mandatory = $true, ParameterSetName = 'Replacement')]
    [ValidateNotNullOrEmpty()][string]$ReplacementText,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-StreamSha256 {
    param([Parameter(Mandatory = $true)][IO.Stream]$Stream)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return ([BitConverter]::ToString($sha.ComputeHash($Stream)) -replace '-', '').ToLowerInvariant()
    } finally {
        $sha.Dispose()
    }
}

function Get-ParagraphUnits {
    param([Parameter(Mandatory = $true)][string]$Text)
    $units = New-Object System.Collections.Generic.List[string]
    $normalized = $Text -replace "\r\n", "`n" -replace "\r", "`n"
    foreach ($rawLine in $normalized.Split("`n")) {
        $line = ($rawLine.Trim() -replace "`t", ' ')
        if (-not [string]::IsNullOrWhiteSpace($line)) { $units.Add($line) | Out-Null }
    }
    return @($units | ForEach-Object { $_ })
}

function Normalize-EpubParagraphText {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    return ([regex]::Replace($Text, '\s+', ' ')).Trim()
}

function Get-UniqueEpubParagraphEvidence {
    param(
        [Parameter(Mandatory = $true)][string]$EpubPath,
        [Parameter(Mandatory = $true)][string]$EntryPath,
        [Parameter(Mandatory = $true)][string]$ExpectedText
    )

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($EpubPath)
    try {
        $entries = @($archive.Entries | Where-Object { [string]$_.FullName -ceq $EntryPath })
        if ($entries.Count -ne 1) { throw "EPUB entry path must identify exactly one entry: $EntryPath" }
        $stream = $entries[0].Open()
        try {
            $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
            try { $xhtml = $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
        $xml = New-Object System.Xml.XmlDocument
        $xml.XmlResolver = $null
        try { $xml.LoadXml($xhtml) } catch { throw "EPUB evidence entry is not well-formed XHTML: $EntryPath" }
        $normalizedExpected = Normalize-EpubParagraphText -Text $ExpectedText
        $matches = New-Object System.Collections.Generic.List[object]
        foreach ($paragraph in @($xml.GetElementsByTagName('p'))) {
            $copy = [System.Xml.XmlDocument]::new()
            $copy.LoadXml($paragraph.OuterXml)
            foreach ($ruby in @($copy.SelectNodes('//*[local-name()="rt" or local-name()="rp"]'))) {
                [void]$ruby.ParentNode.RemoveChild($ruby)
            }
            $text = Normalize-EpubParagraphText -Text ([string]$copy.DocumentElement.InnerText)
            if ($text -ceq $normalizedExpected) {
                $matches.Add([pscustomobject]@{ Text = $text }) | Out-Null
            }
        }
        if ($matches.Count -ne 1) {
            throw "Replacement text must match exactly one XHTML paragraph in $EntryPath; matches=$($matches.Count)."
        }
        return [pscustomobject]@{
            Text = [string]$matches[0].Text
            EpubSha256 = Get-FileSha256 -Path $EpubPath
            EntryPath = $EntryPath
        }
    } finally { $archive.Dispose() }
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$bookRoot = Split-Path -Parent $resolvedAlignment
$bookPath = Join-Path $bookRoot 'book.json'
$state = Read-JsonFile -Path $statePath
$book = Read-JsonFile -Path $bookPath

Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'Completed alignments do not need source recovery.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) { throw 'blocks.tsv changed after initialization.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$book.blocks_sha256) { throw 'book.json blocks hash does not match blocks.tsv.' }
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) { throw 'alignment_config.json changed after initialization.' }
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne $resolvedAlignment) {
    throw 'book.json does not describe the requested alignment directory.'
}

$currentJobId = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'
$currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$currentJob = $null
$currentJobFiles = New-Object System.Collections.Generic.List[string]
$currentJobFileHashes = @{}
if ($currentJobId) {
    if (-not (Test-Path -LiteralPath $currentJobPath -PathType Leaf)) {
        throw 'state.json registers a current job, but current_job.json is missing.'
    }
    $currentJob = Read-JsonFile -Path $currentJobPath
    if ([string]$currentJob.job_id -ne $currentJobId -or [string]$currentJob.blocks_sha256 -ne [string]$state.blocks_sha256) {
        throw 'The registered current job does not match state.json or the frozen blocks.'
    }
    $currentJobFiles.Add($currentJobPath) | Out-Null
    if (Test-Path -LiteralPath $currentResultPath -PathType Leaf) { $currentJobFiles.Add($currentResultPath) | Out-Null }
    foreach ($artifactName in @((Get-CurrentAlignmentArtifactNames) | Where-Object { $_ -notin @('current_job.json', 'current_result.jsonl') })) {
        $artifactPath = Join-Path $resolvedAlignment $artifactName
        if ((Test-Path -LiteralPath $artifactPath -PathType Leaf) -and -not $currentJobFiles.Contains($artifactPath)) { $currentJobFiles.Add($artifactPath) | Out-Null }
    }
    foreach ($directoryName in @('jobs', 'results', 'validated')) {
        $directory = Join-Path $resolvedAlignment $directoryName
        foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) {
            if (-not $currentJobFiles.Contains($file.FullName)) { $currentJobFiles.Add($file.FullName) | Out-Null }
        }
    }
    foreach ($path in $currentJobFiles) { $currentJobFileHashes[$path] = Get-FileSha256 -Path $path }
}

$oldBlocksPath = [string]$state.blocks_path
$oldBlocks = Get-BlocksData -BlocksPath $oldBlocksPath
$oldJpPath = [string]$book.jp_input.copied_path
$oldSourcePath = [string]$book.jp_input.source_path
if (-not (Test-Path -LiteralPath $oldJpPath -PathType Leaf)) { throw "Frozen JP input is missing: $oldJpPath" }
if (-not (Test-Path -LiteralPath $oldSourcePath -PathType Leaf)) { throw "Converted JP source is missing: $oldSourcePath" }
if ((Get-FileSha256 -Path $oldJpPath) -ne [string]$book.jp_input.sha256) { throw 'Frozen JP input hash does not match book.json.' }
if ((Get-FileSha256 -Path $oldJpPath) -ne (Get-FileSha256 -Path $oldSourcePath)) { throw 'Frozen JP input and converted JP source differ.' }
if ([int]$book.jp_input.paragraphs -ne $oldBlocks.JP.Count) { throw 'book.json JP paragraph count differs from blocks.tsv.' }

$projectRoot = Split-Path -Parent $scriptDir
$stageRoot = Join-Path (Join-Path $projectRoot '_tmp') ('jp-source-recovery-' + [guid]::NewGuid().ToString('N'))
$stageInput = Join-Path $stageRoot 'input'
$stageWorking = Join-Path $stageRoot 'working'
New-Item -ItemType Directory -Force -Path $stageInput | Out-Null
$imageEvidence = $null
$replacementEvidence = $null
$reviewedDraftHash = $null
if ($PSCmdlet.ParameterSetName -eq 'ImageDraft') {
    $resolvedImageDraft = [IO.Path]::GetFullPath($ImageDraftPath)
    $imageDraftRoot = [IO.Path]::GetFullPath((Join-Path ([string]$book.final_output_dir) 'tmp\jp-image-recovery'))
    $imageDraftPrefix = $imageDraftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedImageDraft.StartsWith($imageDraftPrefix, [StringComparison]::OrdinalIgnoreCase) -or
        [IO.Path]::GetFileName($resolvedImageDraft) -ine 'transcription.jsonl' -or
        -not (Test-Path -LiteralPath $resolvedImageDraft -PathType Leaf)) {
        throw "ImageDraftPath must be an existing transcription.jsonl under: $imageDraftRoot"
    }
    $reviewedDraftHash = $ReviewedDraftSha256.ToLowerInvariant()
    $actualDraftHash = Get-FileSha256 -Path $resolvedImageDraft
    if ($actualDraftHash -ne $reviewedDraftHash) {
        throw "The image transcription draft does not match the reviewed SHA256; expected=$reviewedDraftHash actual=$actualDraftHash."
    }
    if ([string]::IsNullOrWhiteSpace($ReviewReference.Trim())) { throw 'ReviewReference cannot be empty.' }
    $draftDir = Split-Path -Parent $resolvedImageDraft
    $imageManifestPath = Join-Path $draftDir 'manifest.json'
    $imageManifest = Read-JsonFile -Path $imageManifestPath
    $imageManifestHash = Get-FileSha256 -Path $imageManifestPath
    if ([int]$imageManifest.schema_version -ne 2 -or [string]$imageManifest.draft_type -cne 'jp_image_transcription' -or
        [string]$imageManifest.book_id -cne [string]$book.book_id -or
        [string]$imageManifest.run_id -cne [string]$state.run_id -or
        [string]$imageManifest.blocks_sha256 -cne [string]$state.blocks_sha256 -or
        [IO.Path]::GetFullPath([string]$imageManifest.alignment_dir) -ne $resolvedAlignment -or
        [IO.Path]::GetFullPath([string]$imageManifest.draft_path) -ne $resolvedImageDraft -or
        [string]$imageManifest.transcription_origin -cne 'AGENT_VISUAL_DRAFT') {
        throw 'The image transcription manifest does not match the active book and alignment run.'
    }
    $sourceEpubPath = [IO.Path]::GetFullPath([string]$imageManifest.source_epub_path)
    Assert-BookEpubEvidencePath -EpubPath $sourceEpubPath -OutputDir ([string]$book.final_output_dir)
    if (-not (Test-Path -LiteralPath $sourceEpubPath -PathType Leaf) -or
        (Get-FileSha256 -Path $sourceEpubPath) -ne [string]$imageManifest.source_epub_sha256) {
        throw 'The source EPUB no longer matches the image transcription manifest.'
    }
    if ($null -ne $imageManifest.source_conversion) {
        $conversion = $imageManifest.source_conversion
        $registrationPath = [IO.Path]::GetFullPath([string]$conversion.path)
        $registeredSource = [IO.Path]::GetFullPath([string]$conversion.source_path)
        if (-not (Test-Path -LiteralPath $registrationPath -PathType Leaf) -or
            (Get-FileSha256 -Path $registrationPath) -ne [string]$conversion.sha256 -or
            -not (Test-Path -LiteralPath $registeredSource -PathType Leaf) -or
            (Get-FileSha256 -Path $registeredSource) -ne [string]$conversion.source_sha256 -or
            [string]$conversion.output_sha256 -cne [string]$imageManifest.source_epub_sha256) {
            throw 'The AZW3 conversion registration or original AZW3 no longer matches the image transcription manifest.'
        }
    }
    $beforeJpId = [string]$imageManifest.before_jp_id
    if (-not $oldBlocks.ById.ContainsKey($beforeJpId) -or [string]$oldBlocks.ById[$beforeJpId].Lang -ne 'JP') {
        throw 'The image transcription insertion boundary is not present in the frozen JP blocks.'
    }
    $beforeJpRow = $oldBlocks.ById[$beforeJpId]
    $beforeJpIndex = [int]$beforeJpRow.Index
    if ($beforeJpIndex -ne [int]$imageManifest.before_jp_index -or
        (Get-StringSha256 -Text ([string]$beforeJpRow.Content)) -ne [string]$imageManifest.before_jp_sha256 -or
        $beforeJpIndex -lt [int]$state.jp_next_index) {
        throw 'The image transcription insertion boundary changed or is already committed.'
    }
    if ($currentJobId -and @($currentJob.jp_required | Where-Object { [string]$_.id -eq $beforeJpId }).Count -ne 1) {
        throw 'The image transcription insertion boundary is outside the current job.'
    }

    $cnPatch = $null
    $cnEvidenceStartId = $null
    $cnEvidenceEndId = $null
    $cnEvidenceStartIndex = $null
    $cnEvidenceEndIndex = $null
    $cnEvidence = @()
    if ($null -ne $imageManifest.cn_patch) {
        $cnPatch = $imageManifest.cn_patch
        $expectedPatchProperties = @('before_cn_id', 'before_cn_index', 'before_cn_sha256', 'translation', 'approval_reference', 'purpose')
        $patchPropertyDifference = @(Compare-Object -ReferenceObject ($expectedPatchProperties | Sort-Object) `
            -DifferenceObject (@($cnPatch.PSObject.Properties.Name) | Sort-Object))
        $patchBoundaryId = [string]$cnPatch.before_cn_id
        if ($patchPropertyDifference.Count -ne 0 -or
            [string]$cnPatch.purpose -cne 'USER_CONFIRMED_TRANSLATION_FOR_MISSING_CN_SOURCE' -or
            [string]::IsNullOrWhiteSpace([string]$cnPatch.approval_reference) -or
            [string]::IsNullOrWhiteSpace([string]$cnPatch.translation) -or
            [string]$cnPatch.translation -cne ([string]$cnPatch.translation).Trim() -or
            [string]$cnPatch.translation -match "[`r`n`t]" -or
            -not $oldBlocks.ById.ContainsKey($patchBoundaryId) -or
            [string]$oldBlocks.ById[$patchBoundaryId].Lang -cne 'CN') {
            throw 'The user-confirmed CN source patch in the image manifest is invalid.'
        }
        $patchBoundaryRow = $oldBlocks.ById[$patchBoundaryId]
        $patchBoundaryIndex = [int]$patchBoundaryRow.Index
        if ($patchBoundaryIndex -ne [int]$cnPatch.before_cn_index -or
            (Get-StringSha256 -Text ([string]$patchBoundaryRow.Content)) -ne [string]$cnPatch.before_cn_sha256 -or
            $patchBoundaryIndex -lt [int]$state.cn_next_index -or $patchBoundaryIndex -gt [int]$state.cn_end_index) {
            throw 'The user-confirmed CN source patch boundary changed, is committed, or is outside the active CN range.'
        }
        if ($currentJobId -and @($currentJob.cn_candidates | Where-Object { [string]$_.id -ceq $patchBoundaryId }).Count -ne 1) {
            throw 'The user-confirmed CN source patch boundary is outside the current job candidate window.'
        }
    } else {
        $cnEvidenceStartId = [string]$imageManifest.cn_evidence_start_id
        $cnEvidenceEndId = [string]$imageManifest.cn_evidence_end_id
        foreach ($boundary in @($cnEvidenceStartId, $cnEvidenceEndId)) {
            if (-not $oldBlocks.ById.ContainsKey($boundary) -or [string]$oldBlocks.ById[$boundary].Lang -ne 'CN') {
                throw "The confirmed CN translation evidence boundary is missing: $boundary"
            }
        }
        $cnEvidenceStartIndex = [int]$oldBlocks.ById[$cnEvidenceStartId].Index
        $cnEvidenceEndIndex = [int]$oldBlocks.ById[$cnEvidenceEndId].Index
        if ($cnEvidenceStartIndex -gt $cnEvidenceEndIndex -or
            $cnEvidenceStartIndex -ne [int]$imageManifest.cn_evidence_start_index -or
            $cnEvidenceEndIndex -ne [int]$imageManifest.cn_evidence_end_index -or
            $cnEvidenceStartIndex -lt [int]$state.cn_next_index -or
            $cnEvidenceEndIndex -gt [int]$state.cn_end_index -or
            [string]$imageManifest.cn_evidence_purpose -cne 'CONFIRMED_CHINESE_TRANSLATION_COVERAGE_AND_ORDER_ONLY') {
            throw 'The confirmed CN translation evidence range changed, is already committed, or is invalid.'
        }
        $cnEvidence = @($imageManifest.cn_evidence)
        if ($cnEvidence.Count -lt 1 -or $cnEvidence.Count -ne ($cnEvidenceEndIndex - $cnEvidenceStartIndex + 1) -or $cnEvidence.Count -gt 300) {
            throw 'The image transcription manifest must contain 1 to 300 consecutive CN evidence paragraphs.'
        }
        for ($i = 0; $i -lt $cnEvidence.Count; $i++) {
            $expectedRow = $oldBlocks.CN[$cnEvidenceStartIndex + $i - 1]
            $evidenceRow = $cnEvidence[$i]
            $expectedProperties = @('id', 'index', 'sha256', 'text')
            $propertyDifference = @(Compare-Object -ReferenceObject ($expectedProperties | Sort-Object) `
                -DifferenceObject (@($evidenceRow.PSObject.Properties.Name) | Sort-Object))
            if ($propertyDifference.Count -ne 0 -or
                [string]$evidenceRow.id -cne [string]$expectedRow.ID -or
                [int]$evidenceRow.index -ne [int]$expectedRow.Index -or
                [string]$evidenceRow.text -cne [string]$expectedRow.Content -or
                [string]$evidenceRow.sha256 -cne (Get-StringSha256 -Text ([string]$expectedRow.Content))) {
                throw "Confirmed CN translation evidence changed at paragraph $($cnEvidenceStartIndex + $i)."
            }
        }
        if ($currentJobId) {
            $candidateIds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::Ordinal)
            foreach ($candidate in @($currentJob.cn_candidates)) { $candidateIds.Add([string]$candidate.id) | Out-Null }
            foreach ($evidenceRow in $cnEvidence) {
                if (-not $candidateIds.Contains([string]$evidenceRow.id)) {
                    throw "Confirmed CN translation evidence is outside the current job candidate window: $($evidenceRow.id)"
                }
            }
        }
    }

    $manifestImages = @($imageManifest.images)
    $draftRecords = @(Get-JsonlRecords -Path $resolvedImageDraft)
    if ($manifestImages.Count -lt 1 -or $manifestImages.Count -ne $draftRecords.Count) {
        throw 'The image transcription draft must contain exactly one record per manifest image.'
    }
    $expectedDraftProperties = @(
        'schema_version', 'book_id', 'run_id', 'blocks_sha256', 'manifest_sha256',
        'before_jp_id', 'before_jp_index', 'page_order', 'image_entry_path',
        'image_sha256', 'image_path', 'transcription_origin', 'jp_paragraphs'
    )
    $transcribedParagraphs = New-Object System.Collections.Generic.List[string]
    $validatedImages = New-Object System.Collections.Generic.List[object]
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $epubHashBefore = Get-FileSha256 -Path $sourceEpubPath
    $archive = [IO.Compression.ZipFile]::OpenRead($sourceEpubPath)
    try {
        for ($i = 0; $i -lt $manifestImages.Count; $i++) {
            $image = $manifestImages[$i]
            $record = $draftRecords[$i]
            $propertyDifference = @(Compare-Object -ReferenceObject ($expectedDraftProperties | Sort-Object) `
                -DifferenceObject (@($record.PSObject.Properties.Name) | Sort-Object))
            if ($propertyDifference.Count -ne 0) { throw "Image transcription draft line $($i + 1) has changed fields." }
            $extractedPath = [IO.Path]::GetFullPath([string]$image.extracted_path)
            $imagesRoot = [IO.Path]::GetFullPath((Join-Path $draftDir 'images'))
            $imagesPrefix = $imagesRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
            if (-not $extractedPath.StartsWith($imagesPrefix, [StringComparison]::OrdinalIgnoreCase) -or
                -not (Test-Path -LiteralPath $extractedPath -PathType Leaf) -or
                (Get-FileSha256 -Path $extractedPath) -ne [string]$image.sha256) {
                throw "Extracted image evidence changed for page $($i + 1)."
            }
            $entry = $archive.GetEntry([string]$image.epub_entry_path)
            if ($null -eq $entry) { throw "The source EPUB no longer contains image entry: $($image.epub_entry_path)" }
            $entryStream = $entry.Open()
            try { $entryHash = Get-StreamSha256 -Stream $entryStream } finally { $entryStream.Dispose() }
            if ($entryHash -ne [string]$image.sha256) { throw "The EPUB image hash changed for page $($i + 1)." }
            if ([int]$record.schema_version -ne 2 -or
                [string]$record.book_id -cne [string]$book.book_id -or
                [string]$record.run_id -cne [string]$state.run_id -or
                [string]$record.blocks_sha256 -cne [string]$state.blocks_sha256 -or
                [string]$record.manifest_sha256 -cne $imageManifestHash -or
                [string]$record.before_jp_id -cne $beforeJpId -or
                [int]$record.before_jp_index -ne $beforeJpIndex -or
                [int]$record.page_order -ne [int]$image.page_order -or
                [int]$record.page_order -ne ($i + 1) -or
                [string]$record.image_entry_path -cne [string]$image.epub_entry_path -or
                [string]$record.image_sha256 -cne [string]$image.sha256 -or
                [IO.Path]::GetFullPath([string]$record.image_path) -ne $extractedPath -or
                [string]$record.transcription_origin -cne 'AGENT_VISUAL_DRAFT') {
                throw "Immutable image transcription metadata changed on line $($i + 1)."
            }
            $pageParagraphs = @($record.jp_paragraphs)
            if ($pageParagraphs.Count -lt 1) { throw "Image transcription page $($i + 1) has no Japanese paragraphs." }
            foreach ($paragraphValue in $pageParagraphs) {
                $paragraph = [string]$paragraphValue
                if ([string]::IsNullOrWhiteSpace($paragraph) -or $paragraph -cne $paragraph.Trim() -or $paragraph -match "[`r`n`t]") {
                    throw "Image transcription page $($i + 1) contains an invalid physical paragraph."
                }
                $transcribedParagraphs.Add($paragraph) | Out-Null
            }
            $validatedImages.Add([ordered]@{
                page_order = [int]$image.page_order
                epub_entry_path = [string]$image.epub_entry_path
                sha256 = [string]$image.sha256
                archived_name = [IO.Path]::GetFileName($extractedPath)
                extracted_path = $extractedPath
                paragraph_count = $pageParagraphs.Count
            }) | Out-Null
        }
    } finally {
        $archive.Dispose()
    }
    if ((Get-FileSha256 -Path $sourceEpubPath) -ne $epubHashBefore) { throw 'The source EPUB changed during image transcription validation.' }
    if ($transcribedParagraphs.Count -lt 1 -or $transcribedParagraphs.Count -gt 300) {
        throw 'A reviewed image transcription must contain between 1 and 300 Japanese paragraphs.'
    }

    $oldJpText = [IO.File]::ReadAllText($oldJpPath, [Text.Encoding]::UTF8)
    $oldJpUnits = @(Get-ParagraphUnits -Text $oldJpText)
    if ($oldJpUnits.Count -ne $oldBlocks.JP.Count) { throw 'Frozen JP input paragraph count differs from blocks.tsv.' }
    for ($i = 0; $i -lt $oldJpUnits.Count; $i++) {
        if ([string]$oldJpUnits[$i] -cne [string]$oldBlocks.JP[$i].Content) {
            throw "Frozen JP input differs from blocks.tsv at paragraph $($i + 1)."
        }
    }
    $normalizedJp = $oldJpText -replace "\r\n", "`n" -replace "\r", "`n"
    $rawJpLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $normalizedJp.Split("`n")) { $rawJpLines.Add($line) | Out-Null }
    $rawInsertIndex = -1
    $paragraphNumber = 0
    for ($i = 0; $i -lt $rawJpLines.Count; $i++) {
        if (-not [string]::IsNullOrWhiteSpace($rawJpLines[$i])) {
            $paragraphNumber++
            if ($paragraphNumber -eq $beforeJpIndex) { $rawInsertIndex = $i; break }
        }
    }
    if ($rawInsertIndex -lt 0) { throw "Could not locate frozen JP paragraph $beforeJpIndex." }
    for ($i = 0; $i -lt $transcribedParagraphs.Count; $i++) {
        $rawJpLines.Insert($rawInsertIndex + $i, $transcribedParagraphs[$i])
    }
    $newline = if ($oldJpText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $resolvedRecovered = Join-Path $stageRoot 'recovered-image-jp.txt'
    Write-Utf8NoBom -Path $resolvedRecovered -Text (@($rawJpLines | ForEach-Object { $_ }) -join $newline)
    $imageEvidence = [ordered]@{
        manifest_path = $imageManifestPath
        manifest_sha256 = $imageManifestHash
        draft_path = $resolvedImageDraft
        reviewed_draft_sha256 = $reviewedDraftHash
        review_reference = $ReviewReference.Trim()
        source_epub_path = $sourceEpubPath
        source_epub_sha256 = $epubHashBefore
        before_jp_id = $beforeJpId
        before_jp_index = $beforeJpIndex
        cn_evidence_start_id = $cnEvidenceStartId
        cn_evidence_end_id = $cnEvidenceEndId
        cn_evidence_start_index = $cnEvidenceStartIndex
        cn_evidence_end_index = $cnEvidenceEndIndex
        cn_evidence_paragraphs = $cnEvidence.Count
        cn_patch = $cnPatch
        transcribed_jp_count = $transcribedParagraphs.Count
        images = @($validatedImages | ForEach-Object { $_ })
    }
} elseif ($PSCmdlet.ParameterSetName -eq 'Replacement') {
    $resolvedEpub = [IO.Path]::GetFullPath($SourceEpubPath)
    Assert-BookEpubEvidencePath -EpubPath $resolvedEpub -OutputDir ([string]$book.final_output_dir)
    if ([IO.Path]::GetExtension($resolvedEpub) -ine '.epub') { throw 'Replacement evidence must be an EPUB.' }
    $entrySegments = @($SourceEpubEntryPath.Replace('\', '/').Split('/'))
    if ([string]::IsNullOrWhiteSpace($SourceEpubEntryPath.Trim()) -or $SourceEpubEntryPath.StartsWith('/') -or
        $SourceEpubEntryPath -match '^[A-Za-z]:' -or @($entrySegments | Where-Object { $_ -eq '..' }).Count -gt 0) {
        throw 'SourceEpubEntryPath must be a relative EPUB entry path without traversal segments.'
    }
    if (-not $oldBlocks.ById.ContainsKey($ReplaceJpId) -or [string]$oldBlocks.ById[$ReplaceJpId].Lang -ne 'JP') {
        throw "ReplaceJpId is not a JP block in the frozen source: $ReplaceJpId"
    }
    $replaceRow = $oldBlocks.ById[$ReplaceJpId]
    $replaceIndex = [int]$replaceRow.Index
    if ($replaceIndex -lt [int]$state.jp_next_index) {
        throw "ReplaceJpId is in the committed prefix: $ReplaceJpId (index=$replaceIndex; next=$($state.jp_next_index))."
    }
    if ([string]$replaceRow.Content -cne $ExpectedOldText) {
        throw "ExpectedOldText does not exactly match frozen JP paragraph $ReplaceJpId."
    }
    if ([string]::IsNullOrWhiteSpace($ReplacementText) -or $ReplacementText -match '[\r\n]') {
        throw 'ReplacementText must be one non-empty physical paragraph.'
    }
    if ($ExpectedOldText -ceq $ReplacementText) { throw 'ReplacementText is identical to ExpectedOldText.' }
    $replacementEvidence = Get-UniqueEpubParagraphEvidence -EpubPath $resolvedEpub `
        -EntryPath $SourceEpubEntryPath -ExpectedText $ReplacementText
    if ([string]$replacementEvidence.Text -cne $ReplacementText) {
        throw 'ReplacementText must exactly match the source EPUB paragraph after XML decoding and ruby annotation removal.'
    }
    $replacementEvidence | Add-Member -NotePropertyName EpubPath -NotePropertyValue $resolvedEpub
    $replacementEvidence | Add-Member -NotePropertyName JpId -NotePropertyValue $ReplaceJpId
    $replacementEvidence | Add-Member -NotePropertyName JpIndex -NotePropertyValue $replaceIndex
    $replacementEvidence | Add-Member -NotePropertyName OldText -NotePropertyValue $ExpectedOldText
    $replacementEvidence | Add-Member -NotePropertyName NewText -NotePropertyValue $ReplacementText

    $oldJpText = [IO.File]::ReadAllText($oldJpPath, [Text.Encoding]::UTF8)
    $oldUnits = @(Get-ParagraphUnits -Text $oldJpText)
    if ($oldUnits.Count -ne $oldBlocks.JP.Count) { throw 'Frozen JP input paragraph count differs from blocks.tsv.' }
    $normalizedJp = $oldJpText -replace "\r\n", "`n" -replace "\r", "`n"
    $rawLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in $normalizedJp.Split("`n")) { $rawLines.Add($line) | Out-Null }
    $paragraphIndex = 0
    $replacementLineIndex = -1
    for ($i = 0; $i -lt $rawLines.Count; $i++) {
        if (-not [string]::IsNullOrWhiteSpace($rawLines[$i])) {
            $paragraphIndex++
            if ($paragraphIndex -eq $replaceIndex) { $replacementLineIndex = $i; break }
        }
    }
    if ($replacementLineIndex -lt 0 -or [string]$rawLines[$replacementLineIndex] -cne $ExpectedOldText) {
        throw "Could not locate the exact frozen JP paragraph for replacement: $ReplaceJpId"
    }
    $rawLines[$replacementLineIndex] = $ReplacementText
    $newline = if ($oldJpText.Contains("`r`n")) { "`r`n" } else { "`n" }
    $resolvedRecovered = Join-Path $stageRoot 'recovered-replacement-jp.txt'
    Write-Utf8NoBom -Path $resolvedRecovered -Text (@($rawLines | ForEach-Object { $_ }) -join $newline)
} else {
    $resolvedRecovered = if ([IO.Path]::IsPathRooted($RecoveredJpTxt)) {
        [IO.Path]::GetFullPath($RecoveredJpTxt)
    } else {
        [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $scriptDir) $RecoveredJpTxt))
    }
    if (-not (Test-Path -LiteralPath $resolvedRecovered -PathType Leaf)) { throw "Recovered JP TXT is missing: $resolvedRecovered" }
    if ([IO.Path]::GetExtension($resolvedRecovered) -ine '.txt') { throw 'Recovered JP source must be a TXT file.' }
}

$stageJpPath = Join-Path $stageInput (([IO.Path]::GetFileNameWithoutExtension($oldJpPath)) + '.txt')
$stageCnPath = Join-Path $stageInput ([IO.Path]::GetFileName($book.cn_input.copied_path))
Copy-Item -LiteralPath $resolvedRecovered -Destination $stageJpPath
Copy-Item -LiteralPath ([string]$book.cn_input.copied_path) -Destination $stageCnPath
$makeBlocks = Join-Path $scriptDir 'make_blocks.ps1'
& $makeBlocks -InputDir $stageInput -WorkingDir $stageWorking
$newBlocksPath = Join-Path $stageWorking 'blocks.tsv'
$newBlocks = Get-BlocksData -BlocksPath $newBlocksPath

if ($newBlocks.CN.Count -ne $oldBlocks.CN.Count) { throw 'Source recovery changed the CN block count.' }
for ($i = 0; $i -lt $oldBlocks.CN.Count; $i++) {
    foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind', 'Content')) {
        if ([string]$oldBlocks.CN[$i].$property -cne [string]$newBlocks.CN[$i].$property) {
            throw "Source recovery changed CN block $($i + 1) property $property."
        }
    }
}

$insertions = New-Object System.Collections.Generic.List[object]
$deletions = New-Object System.Collections.Generic.List[object]
$replacements = New-Object System.Collections.Generic.List[object]
$changeType = $null

if ($newBlocks.JP.Count -eq $oldBlocks.JP.Count) {
    if (-not $replacementEvidence) {
        throw 'Recovered JP source contains no paragraph count change; same-count edits require a verified EPUB paragraph replacement.'
    }
    for ($i = 0; $i -lt $oldBlocks.JP.Count; $i++) {
        $oldRow = $oldBlocks.JP[$i]
        $newRow = $newBlocks.JP[$i]
        if ([string]$oldRow.Content -ceq [string]$newRow.Content) { continue }
        if ([string]$oldRow.ID -cne [string]$replacementEvidence.JpId -or
            [string]$oldRow.Content -cne [string]$replacementEvidence.OldText -or
            [string]$newRow.Content -cne [string]$replacementEvidence.NewText) {
            throw "Replacement source changed an unexpected JP paragraph at index $($i + 1)."
        }
        $replacements.Add([pscustomobject]@{ Old = $oldRow; New = $newRow }) | Out-Null
    }
    if ($replacements.Count -ne 1) { throw "Replacement source must change exactly one JP paragraph; changes=$($replacements.Count)." }
    $changeType = 'replacement'
} elseif ($newBlocks.JP.Count -gt $oldBlocks.JP.Count) {
    $changeType = 'insertion'
    $oldIndex = 0
    $newIndex = 0
    while ($oldIndex -lt $oldBlocks.JP.Count) {
        if ($newIndex -ge $newBlocks.JP.Count) { throw "Recovered JP source ended before old JP paragraph $($oldIndex + 1)." }
        if ([string]$oldBlocks.JP[$oldIndex].Content -ceq [string]$newBlocks.JP[$newIndex].Content) {
            $oldIndex++
            $newIndex++
            continue
        }

        $extraStart = $newIndex
        $extraRows = New-Object System.Collections.Generic.List[object]
        while ($newIndex -lt $newBlocks.JP.Count -and [string]$oldBlocks.JP[$oldIndex].Content -cne [string]$newBlocks.JP[$newIndex].Content) {
            $extraRows.Add($newBlocks.JP[$newIndex]) | Out-Null
            $newIndex++
        }
        if ($newIndex -ge $newBlocks.JP.Count) {
            throw "Recovered JP source does not preserve old JP paragraph $($oldIndex + 1)."
        }
        $insertions.Add([pscustomobject]@{
            new_start_index = [int]$newBlocks.JP[$extraStart].Index
            new_end_index = [int]$newBlocks.JP[$newIndex - 1].Index
            before_old_id = [string]$oldBlocks.JP[$oldIndex].ID
            rows = @($extraRows | ForEach-Object { $_ })
        }) | Out-Null
    }
    if ($newIndex -lt $newBlocks.JP.Count) {
        $extraRows = @($newBlocks.JP[$newIndex..($newBlocks.JP.Count - 1)])
        $insertions.Add([pscustomobject]@{
            new_start_index = [int]$extraRows[0].Index
            new_end_index = [int]$extraRows[-1].Index
            before_old_id = $null
            rows = $extraRows
        }) | Out-Null
    }
} elseif ($newBlocks.JP.Count -lt $oldBlocks.JP.Count) {
    $changeType = 'deletion'
    $oldIndex = 0
    $newIndex = 0
    while ($newIndex -lt $newBlocks.JP.Count) {
        if ($oldIndex -ge $oldBlocks.JP.Count) { throw "Recovered JP source contains an unexpected paragraph after old JP paragraph $($oldBlocks.JP.Count)." }
        if ([string]$oldBlocks.JP[$oldIndex].Content -ceq [string]$newBlocks.JP[$newIndex].Content) {
            $oldIndex++
            $newIndex++
            continue
        }

        $deletedStart = $oldIndex
        $deletedRows = New-Object System.Collections.Generic.List[object]
        while ($oldIndex -lt $oldBlocks.JP.Count -and [string]$oldBlocks.JP[$oldIndex].Content -cne [string]$newBlocks.JP[$newIndex].Content) {
            $deletedRows.Add($oldBlocks.JP[$oldIndex]) | Out-Null
            $oldIndex++
        }
        if ($oldIndex -ge $oldBlocks.JP.Count) {
            throw "Recovered JP source does not preserve new JP paragraph $($newIndex + 1)."
        }
        $deletions.Add([pscustomobject]@{
            old_start_index = [int]$oldBlocks.JP[$deletedStart].Index
            old_end_index = [int]$oldBlocks.JP[$oldIndex - 1].Index
            rows = @($deletedRows | ForEach-Object { $_ })
        }) | Out-Null
    }
    if ($oldIndex -lt $oldBlocks.JP.Count) {
        $deletedRows = @($oldBlocks.JP[$oldIndex..($oldBlocks.JP.Count - 1)])
        $deletions.Add([pscustomobject]@{
            old_start_index = [int]$deletedRows[0].Index
            old_end_index = [int]$deletedRows[-1].Index
            rows = $deletedRows
        }) | Out-Null
    }
} else {
    throw 'Recovered JP source contains no paragraph count change; no recovery is needed.'
}

if ($insertions.Count -eq 0 -and $deletions.Count -eq 0) {
    if ($replacements.Count -eq 0) { throw 'Recovered JP source contains no paragraph change; no recovery is needed.' }
}
if ($insertions.Count -gt 0 -and $deletions.Count -gt 0) {
    throw 'Recovered JP source mixes inserted and deleted paragraphs; replacements or mixed changes are not allowed.'
}
foreach ($insertion in $insertions) {
    $oldBoundaryIndex = if ($insertion.before_old_id) {
        [int]$oldBlocks.ById[[string]$insertion.before_old_id].Index
    } else {
        $oldBlocks.JP.Count + 1
    }
    if ($oldBoundaryIndex -lt [int]$state.jp_next_index) {
        throw "Recovered JP source inserts content into the committed prefix before old JP index $oldBoundaryIndex."
    }
}
foreach ($deletion in $deletions) {
    if ([int]$deletion.old_start_index -lt [int]$state.jp_next_index) {
        throw "Recovered JP source deletes content from the committed prefix at old JP index $($deletion.old_start_index)."
    }
}
foreach ($replacement in $replacements) {
    if ([int]$replacement.Old.Index -lt [int]$state.jp_next_index) {
        throw "Recovered JP source replaces content in the committed prefix at old JP index $($replacement.Old.Index)."
    }
}

$stateHashBefore = Get-FileSha256 -Path $statePath
$bookHashBefore = Get-FileSha256 -Path $bookPath
$blocksHashBefore = Get-FileSha256 -Path $oldBlocksPath
$oldJpHashBefore = Get-FileSha256 -Path $oldJpPath
$oldSourceHashBefore = Get-FileSha256 -Path $oldSourcePath
$newJpHash = Get-FileSha256 -Path $resolvedRecovered
$newBlocksHash = Get-FileSha256 -Path $newBlocksPath
$converterPath = Join-Path $projectRoot 'convert_ebook_to_txt.ps1'
$recoveryRecord = [ordered]@{
    action = 'jp_source_recovery'
    recovery_mode = $(if ($imageEvidence) { 'image_transcription_draft' } elseif ($replacementEvidence) { 'verified_epub_paragraph_replacement' } else { 'converted_source_replacement' })
    change_type = $changeType
    inserted_jp_count = [Math]::Max(0, $newBlocks.JP.Count - $oldBlocks.JP.Count)
    inserted_jp_ranges = @($insertions | ForEach-Object {
        [ordered]@{
            new_start_index = $_.new_start_index
            new_end_index = $_.new_end_index
            before_old_id = $_.before_old_id
            ids = @($_.rows | ForEach-Object { [string]$_.ID })
            content_sha256 = @($_.rows | ForEach-Object { [ordered]@{ id = [string]$_.ID; sha256 = (Get-StringSha256 -Text ([string]$_.Content)); characters = ([string]$_.Content).Length } })
        }
    })
    deleted_jp_count = [Math]::Max(0, $oldBlocks.JP.Count - $newBlocks.JP.Count)
    deleted_jp_ranges = @($deletions | ForEach-Object {
        [ordered]@{
            old_start_index = $_.old_start_index
            old_end_index = $_.old_end_index
            ids = @($_.rows | ForEach-Object { [string]$_.ID })
            content_sha256 = @($_.rows | ForEach-Object { [ordered]@{ id = [string]$_.ID; sha256 = (Get-StringSha256 -Text ([string]$_.Content)); characters = ([string]$_.Content).Length } })
        }
    })
    replaced_jp_count = $replacements.Count
    replaced_jp_ranges = @($replacements | ForEach-Object {
        [ordered]@{
            id = [string]$_.Old.ID
            index = [int]$_.Old.Index
            old_text_sha256 = Get-StringSha256 -Text ([string]$_.Old.Content)
            new_text_sha256 = Get-StringSha256 -Text ([string]$_.New.Content)
        }
    })
    previous_jp_paragraphs = $oldBlocks.JP.Count
    current_jp_paragraphs = $newBlocks.JP.Count
    previous_jp_input_sha256 = $oldJpHashBefore
    current_jp_input_sha256 = $newJpHash
    previous_source_sha256 = $oldSourceHashBefore
    current_source_sha256 = $newJpHash
    previous_blocks_sha256 = $blocksHashBefore
    current_blocks_sha256 = $newBlocksHash
    converter_path = [IO.Path]::GetFullPath($converterPath)
    converter_sha256 = Get-FileSha256 -Path $converterPath
    invalidated_current_job_id = $currentJobId
    reason = $Reason.Trim()
}
if ($imageEvidence) {
    $recoveryRecord['image_evidence_manifest_sha256'] = $imageEvidence.manifest_sha256
    $recoveryRecord['reviewed_image_draft_sha256'] = $imageEvidence.reviewed_draft_sha256
    $recoveryRecord['review_reference'] = $imageEvidence.review_reference
    $recoveryRecord['source_epub_sha256'] = $imageEvidence.source_epub_sha256
    $recoveryRecord['image_count'] = @($imageEvidence.images).Count
    $recoveryRecord['cn_evidence_start_id'] = $imageEvidence.cn_evidence_start_id
    $recoveryRecord['cn_evidence_end_id'] = $imageEvidence.cn_evidence_end_id
    $recoveryRecord['cn_evidence_paragraphs'] = $imageEvidence.cn_evidence_paragraphs
    if ($null -ne $imageEvidence.cn_patch) { $recoveryRecord['cn_source_patch'] = $imageEvidence.cn_patch }
}
if ($replacementEvidence) {
    $recoveryRecord['source_epub_path'] = $replacementEvidence.EpubPath
    $recoveryRecord['source_epub_sha256'] = $replacementEvidence.EpubSha256
    $recoveryRecord['source_epub_entry_path'] = $replacementEvidence.EntryPath
    $recoveryRecord['replaced_jp_id'] = $replacementEvidence.JpId
    $recoveryRecord['replaced_jp_index'] = $replacementEvidence.JpIndex
    $recoveryRecord['previous_text_sha256'] = Get-StringSha256 -Text ([string]$replacementEvidence.OldText)
    $recoveryRecord['recovered_text_sha256'] = Get-StringSha256 -Text ([string]$replacementEvidence.NewText)
}

Write-Host ("Validated JP source recovery: {0} inserted, {1} deleted, {2} replaced paragraph(s), JP {3} -> {4}." -f $recoveryRecord.inserted_jp_count, $recoveryRecord.deleted_jp_count, $recoveryRecord.replaced_jp_count, $recoveryRecord.previous_jp_paragraphs, $recoveryRecord.current_jp_paragraphs)
foreach ($range in @($recoveryRecord.inserted_jp_ranges)) {
    Write-Host ("  New JP {0}..{1}; before old ID {2}" -f $range.new_start_index, $range.new_end_index, $range.before_old_id)
}
foreach ($range in @($recoveryRecord.deleted_jp_ranges)) {
    Write-Host ("  Deleted old JP {0}..{1}" -f $range.old_start_index, $range.old_end_index)
}
if (-not $Apply) {
    Write-Host 'No formal files were changed. Re-run with -Apply after reviewing the recovery ranges.'
    Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
    return
}

if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or
    (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore -or
    (Get-FileSha256 -Path $oldBlocksPath) -ne $blocksHashBefore -or
    (Get-FileSha256 -Path $oldJpPath) -ne $oldJpHashBefore -or
    (Get-FileSha256 -Path $oldSourcePath) -ne $oldSourceHashBefore) {
    throw 'Formal source files changed during recovery preparation; no files were updated.'
}
if ($imageEvidence -and ((Get-FileSha256 -Path $imageEvidence.draft_path) -ne $reviewedDraftHash -or
    (Get-FileSha256 -Path $imageEvidence.manifest_path) -ne [string]$imageEvidence.manifest_sha256 -or
    (Get-FileSha256 -Path $imageEvidence.source_epub_path) -ne [string]$imageEvidence.source_epub_sha256)) {
    throw 'The reviewed image transcription evidence changed during recovery preparation.'
}
if ($replacementEvidence -and ((Get-FileSha256 -Path $replacementEvidence.EpubPath) -ne [string]$replacementEvidence.EpubSha256)) {
    throw 'The original EPUB changed during JP paragraph replacement preparation.'
}
foreach ($path in $currentJobFiles) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        (Get-FileSha256 -Path $path) -ne [string]$currentJobFileHashes[$path]) {
        throw "The current job changed during source recovery preparation: $path"
    }
}

$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("jp-source-recovery-$stamp")
New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
$archived = New-Object System.Collections.Generic.List[object]
function Archive-File {
    param([Parameter(Mandatory = $true)][string]$Path, [Parameter(Mandatory = $true)][string]$Name)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $destination = Join-Path $revisionDir $Name
    Copy-Item -LiteralPath $Path -Destination $destination
    $archived.Add([ordered]@{ path = $Name; sha256 = Get-FileSha256 -Path $Path }) | Out-Null
}
Archive-File -Path $oldJpPath -Name 'jp_input.before.txt'
if ([IO.Path]::GetFullPath($oldSourcePath) -ne [IO.Path]::GetFullPath($oldJpPath)) { Archive-File -Path $oldSourcePath -Name 'jp_source.before.txt' }
Archive-File -Path $oldBlocksPath -Name 'blocks.before.tsv'
Archive-File -Path $statePath -Name 'state.before.json'
Archive-File -Path $bookPath -Name 'book.before.json'
Archive-File -Path (Join-Path $resolvedAlignment 'BLOCKED.md') -Name 'BLOCKED.before.md'
$invalidatedCurrentJobDir = $null
if ($currentJobFiles.Count -gt 0) {
    $invalidatedCurrentJobDir = Join-Path $revisionDir 'invalidated_current_job'
    New-Item -ItemType Directory -Force -Path $invalidatedCurrentJobDir | Out-Null
    foreach ($path in $currentJobFiles) {
        $destination = Join-Path $invalidatedCurrentJobDir ([IO.Path]::GetFileName($path))
        Copy-Item -LiteralPath $path -Destination $destination
        if ((Get-FileSha256 -Path $destination) -ne [string]$currentJobFileHashes[$path]) {
            throw "Archived current-job file hash mismatch: $path"
        }
    }
}
$imageEvidenceArchiveDir = $null
if ($imageEvidence) {
    $imageEvidenceArchiveDir = Join-Path $revisionDir 'image_evidence'
    $imageEvidenceImagesDir = Join-Path $imageEvidenceArchiveDir 'images'
    New-Item -ItemType Directory -Force -Path $imageEvidenceImagesDir | Out-Null
    Copy-Item -LiteralPath $imageEvidence.manifest_path -Destination (Join-Path $imageEvidenceArchiveDir 'manifest.json')
    Copy-Item -LiteralPath $imageEvidence.draft_path -Destination (Join-Path $imageEvidenceArchiveDir 'reviewed-transcription.jsonl')
    foreach ($image in @($imageEvidence.images)) {
        Copy-Item -LiteralPath $image.extracted_path -Destination (Join-Path $imageEvidenceImagesDir $image.archived_name)
    }
    if ((Get-FileSha256 -Path (Join-Path $imageEvidenceArchiveDir 'manifest.json')) -ne [string]$imageEvidence.manifest_sha256 -or
        (Get-FileSha256 -Path (Join-Path $imageEvidenceArchiveDir 'reviewed-transcription.jsonl')) -ne $reviewedDraftHash) {
        throw 'Archived image transcription evidence hash mismatch.'
    }
    foreach ($image in @($imageEvidence.images)) {
        if ((Get-FileSha256 -Path (Join-Path $imageEvidenceImagesDir $image.archived_name)) -ne [string]$image.sha256) {
            throw "Archived image evidence hash mismatch: $($image.epub_entry_path)"
        }
    }
}
if ($replacementEvidence) {
    $replacementEvidencePath = Join-Path $revisionDir 'replacement-evidence.json'
    Write-JsonAtomic -Path $replacementEvidencePath -Value ([ordered]@{
        source_epub_path = $replacementEvidence.EpubPath
        source_epub_sha256 = $replacementEvidence.EpubSha256
        source_epub_entry_path = $replacementEvidence.EntryPath
        jp_id = $replacementEvidence.JpId
        jp_index = $replacementEvidence.JpIndex
        old_text = $replacementEvidence.OldText
        old_text_sha256 = Get-StringSha256 -Text ([string]$replacementEvidence.OldText)
        replacement_text = $replacementEvidence.NewText
        replacement_text_sha256 = Get-StringSha256 -Text ([string]$replacementEvidence.NewText)
    })
    $archived.Add([ordered]@{ path = 'replacement-evidence.json'; sha256 = Get-FileSha256 -Path $replacementEvidencePath }) | Out-Null
}

Copy-Item -LiteralPath $resolvedRecovered -Destination $oldJpPath -Force
Copy-Item -LiteralPath $resolvedRecovered -Destination $oldSourcePath -Force
Copy-Item -LiteralPath $newBlocksPath -Destination $oldBlocksPath -Force

$currentJpHash = Get-FileSha256 -Path $oldJpPath
$currentBlocksHash = Get-FileSha256 -Path $oldBlocksPath
if ($currentJpHash -ne $newJpHash -or $currentBlocksHash -ne $newBlocksHash) { throw 'Recovered JP input or blocks hash mismatch after staging.' }

$book.jp_input.sha256 = $currentJpHash
$book.jp_input.paragraphs = $newBlocks.JP.Count
$book.blocks_sha256 = $currentBlocksHash
$state.jp_end_index = $newBlocks.JP.Count
$state.blocks_sha256 = $currentBlocksHash
$state.current_job_id = $null
$state.current_job_path = $null
$state.completed = $false
$state.updated_at = (Get-Date).ToString('o')
$revisionRecord = [ordered]@{
    applied_at = (Get-Date).ToString('o')
    run_id = [string]$state.run_id
    action = $recoveryRecord.action
    recovery_mode = $recoveryRecord.recovery_mode
    change_type = $recoveryRecord.change_type
    inserted_jp_count = $recoveryRecord.inserted_jp_count
    inserted_jp_ranges = $recoveryRecord.inserted_jp_ranges
    deleted_jp_count = $recoveryRecord.deleted_jp_count
    deleted_jp_ranges = $recoveryRecord.deleted_jp_ranges
    replaced_jp_count = $recoveryRecord.replaced_jp_count
    replaced_jp_ranges = $recoveryRecord.replaced_jp_ranges
    previous_jp_paragraphs = $recoveryRecord.previous_jp_paragraphs
    current_jp_paragraphs = $recoveryRecord.current_jp_paragraphs
    previous_jp_input_sha256 = $recoveryRecord.previous_jp_input_sha256
    current_jp_input_sha256 = $currentJpHash
    previous_source_sha256 = $recoveryRecord.previous_source_sha256
    current_source_sha256 = (Get-FileSha256 -Path $oldSourcePath)
    previous_blocks_sha256 = $recoveryRecord.previous_blocks_sha256
    current_blocks_sha256 = $currentBlocksHash
    converter_path = $recoveryRecord.converter_path
    converter_sha256 = $recoveryRecord.converter_sha256
    invalidated_current_job_id = $currentJobId
    invalidated_current_job_files = @($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    reason = $recoveryRecord.reason
    revision_dir = $revisionDir
}
if ($imageEvidence) {
    $revisionRecord['image_evidence_archive_dir'] = $imageEvidenceArchiveDir
    $revisionRecord['image_evidence_manifest_sha256'] = $imageEvidence.manifest_sha256
    $revisionRecord['reviewed_image_draft_sha256'] = $imageEvidence.reviewed_draft_sha256
    $revisionRecord['review_reference'] = $imageEvidence.review_reference
    $revisionRecord['source_epub_path'] = $imageEvidence.source_epub_path
    $revisionRecord['source_epub_sha256'] = $imageEvidence.source_epub_sha256
    $revisionRecord['cn_evidence_start_id'] = $imageEvidence.cn_evidence_start_id
    $revisionRecord['cn_evidence_end_id'] = $imageEvidence.cn_evidence_end_id
    $revisionRecord['cn_evidence_paragraphs'] = $imageEvidence.cn_evidence_paragraphs
    if ($null -ne $imageEvidence.cn_patch) { $revisionRecord['cn_source_patch'] = $imageEvidence.cn_patch }
    $revisionRecord['images'] = @($imageEvidence.images | ForEach-Object {
        [ordered]@{
            page_order = $_.page_order
            epub_entry_path = $_.epub_entry_path
            sha256 = $_.sha256
            paragraph_count = $_.paragraph_count
        }
    })
}
if ($replacementEvidence) {
    $revisionRecord['source_epub_path'] = $replacementEvidence.EpubPath
    $revisionRecord['source_epub_sha256'] = $replacementEvidence.EpubSha256
    $revisionRecord['source_epub_entry_path'] = $replacementEvidence.EntryPath
    $revisionRecord['replaced_jp_id'] = $replacementEvidence.JpId
    $revisionRecord['replaced_jp_index'] = $replacementEvidence.JpIndex
    $revisionRecord['replacement_evidence_path'] = $replacementEvidencePath
    $revisionRecord['previous_text_sha256'] = Get-StringSha256 -Text ([string]$replacementEvidence.OldText)
    $revisionRecord['recovered_text_sha256'] = Get-StringSha256 -Text ([string]$replacementEvidence.NewText)
}
if (@($state.PSObject.Properties.Name) -contains 'source_revisions') {
    $state.source_revisions = @(@($state.source_revisions) + $revisionRecord)
} else {
    $state | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
}
if (@($book.PSObject.Properties.Name) -contains 'source_revisions') {
    $book.source_revisions = @(@($book.source_revisions) + $revisionRecord)
} else {
    $book | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
}

$revisionManifest = [ordered]@{
    schema_version = 1
    run_id = [string]$state.run_id
    created_at = (Get-Date).ToString('o')
    action = 'jp_source_recovery'
    reason = $Reason.Trim()
    source_revision = $revisionRecord
    archived_files = @($archived | ForEach-Object { $_ })
}
$revisionManifestPath = Join-Path $revisionDir 'jp-source-recovery.json'
Write-JsonAtomic -Path $revisionManifestPath -Value $revisionManifest
Write-JsonAtomic -Path $bookPath -Value $book
Write-JsonAtomic -Path $statePath -Value $state
foreach ($path in $currentJobFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
if (Test-Path -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -PathType Leaf) {
    Remove-Item -LiteralPath (Join-Path $resolvedAlignment 'BLOCKED.md') -Force
}
Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'jp_source_recovered' -Data ([ordered]@{
    run_id = [string]$state.run_id
    revision_dir = $revisionDir
    revision_manifest_sha256 = Get-FileSha256 -Path $revisionManifestPath
    recovery_mode = $revisionRecord.recovery_mode
    change_type = $revisionRecord.change_type
    inserted_jp_count = $revisionRecord.inserted_jp_count
    deleted_jp_count = $revisionRecord.deleted_jp_count
    replaced_jp_count = $revisionRecord.replaced_jp_count
    previous_jp_paragraphs = $revisionRecord.previous_jp_paragraphs
    current_jp_paragraphs = $revisionRecord.current_jp_paragraphs
    jp_cursor = [int]$state.jp_next_index
    cn_cursor = [int]$state.cn_next_index
    current_blocks_sha256 = $currentBlocksHash
    invalidated_current_job_id = $currentJobId
    reviewed_image_draft_sha256 = $(if ($imageEvidence) { $imageEvidence.reviewed_draft_sha256 } else { $null })
})
Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'source_recovered' -Message 'JP source recovery applied; review the new blocks and create the replacement job.'
Write-Host ("Applied JP source recovery: {0}" -f $revisionDir)
Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $state.jp_next_index, $state.cn_next_index)
if ($currentJobId) { Write-Host ("Invalidated and archived current job: {0}" -f $currentJobId) }
Write-Host 'Run make_alignment_job.ps1 with the same AlignmentDir to create the replacement job.'
Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
