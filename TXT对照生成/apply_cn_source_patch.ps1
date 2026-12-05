[CmdletBinding()]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true, ParameterSetName = 'Single')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'TextCorrection')]
    [ValidateNotNullOrEmpty()][string]$ForJpId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Multiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [ValidateNotNullOrEmpty()][string[]]$ForJpIds,
    [Parameter(Mandatory = $true, ParameterSetName = 'Single')]
    [Parameter(Mandatory = $true, ParameterSetName = 'Multiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'BulkDraft')]
    [ValidateNotNullOrEmpty()][string]$BeforeCnId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Single')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'TextCorrection')]
    [ValidateNotNullOrEmpty()][string]$Translation,
    [Parameter(Mandatory = $true, ParameterSetName = 'TextCorrection')]
    [ValidateNotNullOrEmpty()][string]$CorrectionCnId,
    [Parameter(Mandatory = $true, ParameterSetName = 'TextCorrection')]
    [ValidateNotNullOrEmpty()][string]$ExpectedCnText,
    [Parameter(Mandatory = $true, ParameterSetName = 'Multiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [ValidateNotNullOrEmpty()][string[]]$Translations,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')]
    [ValidateNotNullOrEmpty()][string]$SplitCnId,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')]
    [ValidateNotNullOrEmpty()][string]$ExpectedCnPrefix,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')]
    [ValidateNotNullOrEmpty()][string]$ExpectedCnSuffix,
    [Parameter(Mandatory = $true, ParameterSetName = 'BulkDraft')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')][ValidateNotNullOrEmpty()][string]$DraftPath,
    [Parameter(Mandatory = $true, ParameterSetName = 'BulkDraft')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')]
    [ValidatePattern('^[0-9a-fA-F]{64}$')][string]$ApprovedDraftSha256,
    [Parameter(Mandatory = $true, ParameterSetName = 'MultiGap')]
    [ValidateNotNullOrEmpty()][string]$PatchGroupsJson,
    [Parameter(Mandatory = $true, ParameterSetName = 'Restore')][ValidateNotNullOrEmpty()][string]$RestoreRevisionDir,
    [Parameter(Mandatory = $true, ParameterSetName = 'Single')]
    [Parameter(Mandatory = $true, ParameterSetName = 'Multiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'BulkDraft')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulkDraft')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalSingle')]
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalMultiple')]
    [Parameter(Mandatory = $true, ParameterSetName = 'MultiGap')]
    [Parameter(Mandatory = $true, ParameterSetName = 'TextCorrection')]
    [ValidateNotNullOrEmpty()][string]$ApprovalReference,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$Reason,
    [Parameter(ParameterSetName = 'Single')]
    [Parameter(ParameterSetName = 'Multiple')]
    [Parameter(ParameterSetName = 'InternalSingle')]
    [Parameter(ParameterSetName = 'InternalMultiple')]
    [switch]$AutoSmallGap,
    [switch]$Apply
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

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

function Test-SourceUnitMatchesBlockContent {
    param(
        [Parameter(Mandatory = $true)][string]$SourceText,
        [Parameter(Mandatory = $true)][string]$BlockText
    )
    if ($SourceText -ceq $BlockText) { return $true }
    # Existing blocks were written as unescaped TSV. Import-Csv treats a CN
    # paragraph surrounded by ASCII quotes as a CSV wrapper and strips them.
    if ($SourceText.Length -ge 2 -and
        $SourceText[0] -eq [char]34 -and
        $SourceText[$SourceText.Length - 1] -eq [char]34 -and
        $SourceText.Substring(1, $SourceText.Length - 2) -ceq $BlockText) {
        return $true
    }
    if ($SourceText.Length -ge 2 -and $SourceText[0] -eq [char]34) {
        if ($SourceText -match '^"([^"]*)"(.*)$') {
            if (($matches[1] + $matches[2]) -ceq $BlockText) { return $true }
        }
    }
    return $false
}

function Assert-SameBlock {
    param(
        [Parameter(Mandatory = $true)]$Expected,
        [Parameter(Mandatory = $true)]$Actual,
        [Parameter(Mandatory = $true)][string]$Label
    )
    foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind', 'Content')) {
        if ([string]$Expected.$property -cne [string]$Actual.$property) {
            throw "$Label differs at property $property."
        }
    }
}

function Remove-PropertyIfPresent {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name
    )
    if (@($Object.PSObject.Properties.Name) -contains $Name) {
        $Object.PSObject.Properties.Remove($Name)
    }
}

function Invoke-SourcePatchRestore {
    param(
        [Parameter(Mandatory = $true)][string]$ResolvedAlignment,
        [Parameter(Mandatory = $true)][string]$RevisionDir,
        [Parameter(Mandatory = $true)][string]$RestoreReason,
        [switch]$Apply
    )

    $resolvedRevision = [IO.Path]::GetFullPath($RevisionDir)
    $revisionsRoot = [IO.Path]::GetFullPath((Join-Path $ResolvedAlignment 'revisions'))
    if (-not (Test-Path -LiteralPath $resolvedRevision -PathType Container)) {
        throw "Source-patch revision directory is missing: $resolvedRevision"
    }
    if ([IO.Path]::GetDirectoryName($resolvedRevision) -ne $revisionsRoot -or
        [IO.Path]::GetFileName($resolvedRevision) -notlike 'source-patch-*' -or
        [IO.Path]::GetFileName($resolvedRevision) -like 'source-patch-revert-*') {
        throw 'RestoreRevisionDir must be a direct source-patch-* directory under alignment\revisions.'
    }

    $manifestPath = Join-Path $resolvedRevision 'source-patch.json'
    $beforeStatePath = Join-Path $resolvedRevision 'state.before.json'
    $beforeBookPath = Join-Path $resolvedRevision 'book.before.json'
    $beforeBlocksPath = Join-Path $resolvedRevision 'blocks.before.tsv'
    $beforeCnInputPath = Join-Path $resolvedRevision 'cn_input.before.txt'
    foreach ($path in @($manifestPath, $beforeStatePath, $beforeBookPath, $beforeBlocksPath, $beforeCnInputPath)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Source-patch restore snapshot is missing: $path" }
    }

    $manifest = Read-JsonFile -Path $manifestPath
    if ([int]$manifest.schema_version -ne 1 -or $null -eq $manifest.source_revision) {
        throw 'The source-patch revision manifest has an unsupported schema.'
    }
    $sourceRevision = $manifest.source_revision
    if ([IO.Path]::GetFullPath([string]$sourceRevision.revision_dir) -ne $resolvedRevision) {
        throw 'The source-patch manifest does not point to the requested revision directory.'
    }

    $statePath = Join-Path $ResolvedAlignment 'state.json'
    $bookPath = Join-Path (Split-Path -Parent $ResolvedAlignment) 'book.json'
    $currentState = Read-JsonFile -Path $statePath
    Assert-AlignmentToolchainUnchanged -State $currentState
    if ([bool]$currentState.completed) { throw 'A completed alignment cannot restore a source patch.' }
    $currentBook = Read-JsonFile -Path $bookPath
    $beforeState = Read-JsonFile -Path $beforeStatePath
    $beforeBook = Read-JsonFile -Path $beforeBookPath

    $blocksPath = [IO.Path]::GetFullPath([string]$currentState.blocks_path)
    $beforeBlocksHash = Get-FileSha256 -Path $beforeBlocksPath
    $beforeCnInputHash = Get-FileSha256 -Path $beforeCnInputPath
    $currentBlocksHash = Get-FileSha256 -Path $blocksPath
    $currentCnInputPath = [IO.Path]::GetFullPath([string]$currentBook.cn_input.copied_path)
    $currentCnInputHash = Get-FileSha256 -Path $currentCnInputPath
    if ($beforeBlocksHash -ne [string]$beforeState.blocks_sha256 -or
        $beforeBlocksHash -ne [string]$beforeBook.blocks_sha256 -or
        $beforeCnInputHash -ne [string]$beforeBook.cn_input.sha256) {
        throw 'The source-patch before snapshot is internally inconsistent.'
    }
    if ($currentBlocksHash -ne [string]$currentState.blocks_sha256 -or
        $currentBlocksHash -ne [string]$currentBook.blocks_sha256 -or
        $currentCnInputHash -ne [string]$currentBook.cn_input.sha256) {
        throw 'The active source-patch state is internally inconsistent.'
    }
    if ($currentBlocksHash -ne [string]$sourceRevision.current_blocks_sha256 -or
        $currentCnInputHash -ne [string]$sourceRevision.current_cn_input_sha256 -or
        $beforeBlocksHash -ne [string]$sourceRevision.previous_blocks_sha256 -or
        $beforeCnInputHash -ne [string]$sourceRevision.previous_cn_input_sha256) {
        throw 'The active files do not match the source-patch revision manifest.'
    }
    if ([IO.Path]::GetFullPath([string]$currentBook.alignment_dir) -ne [IO.Path]::GetFullPath($ResolvedAlignment) -or
        [IO.Path]::GetFullPath([string]$beforeBook.alignment_dir) -ne [IO.Path]::GetFullPath($ResolvedAlignment)) {
        throw 'The source-patch snapshot does not describe the requested alignment directory.'
    }
    if ([string]$currentBook.run_id -ne [string]$beforeBook.run_id -or
        [string]$currentState.run_id -ne [string]$beforeState.run_id) {
        throw 'The source-patch snapshot belongs to a different alignment run.'
    }

    $currentBlocks = Get-BlocksData -BlocksPath $blocksPath
    $beforeBlocks = Get-BlocksData -BlocksPath $beforeBlocksPath
    $patchMode = [string]$sourceRevision.patch_mode
    $insertIndex = [int]$sourceRevision.inserted_cn_index
    $insertCount = [int]$sourceRevision.inserted_cn_count
    $paragraphDelta = if (@($sourceRevision.PSObject.Properties.Name) -contains 'cn_paragraph_delta') {
        [int]$sourceRevision.cn_paragraph_delta
    } else {
        $insertCount
    }
    $affectedIndex = if (@($sourceRevision.PSObject.Properties.Name) -contains 'affected_cn_index') {
        [int]$sourceRevision.affected_cn_index
    } else {
        $insertIndex
    }
    $maximumInsertCount = if ($patchMode -in @('bulk_translation_draft', 'internal_bulk_translation_draft')) { 300 } else { 10 }
    $isCorrectionRevision = $patchMode -eq 'user_approved_cn_text_correction'
    if ($insertIndex -lt 1 -or $affectedIndex -lt 1 -or
        ($isCorrectionRevision -and ($insertCount -ne 0 -or $paragraphDelta -ne 0)) -or
        (-not $isCorrectionRevision -and ($insertCount -lt 1 -or $insertCount -gt $maximumInsertCount -or $paragraphDelta -lt $insertCount))) {
        throw 'The source-patch manifest has an invalid insertion range.'
    }
    if ($beforeBlocks.CN.Count -ne ($currentBlocks.CN.Count - $paragraphDelta) -or
        $affectedIndex -gt $beforeBlocks.CN.Count -or
        $insertIndex -gt $currentBlocks.CN.Count) {
        throw 'The active blocks do not have the paragraph count expected by the source-patch manifest.'
    }
    for ($i = 0; $i -lt ($affectedIndex - 1); $i++) {
        Assert-SameBlock -Expected $beforeBlocks.CN[$i] -Actual $currentBlocks.CN[$i] -Label "CN prefix paragraph $($i + 1)"
    }
    if ($patchMode -eq 'multi_gap_transaction') {
        $groups = @($sourceRevision.patch_groups)
        if ($groups.Count -lt 2) { throw 'The multi-gap source-patch manifest is missing its groups.' }
        $priorBoundary = 0
        $insertedBefore = 0
        foreach ($group in $groups) {
            $boundary = [int]$group.affected_cn_index
            $groupCount = [int]$group.inserted_cn_count
            $hashes = @($group.translation_sha256s)
            if ($boundary -le $priorBoundary -or $groupCount -lt 1 -or $hashes.Count -ne $groupCount) {
                throw 'The multi-gap source-patch manifest has an invalid group boundary or translation list.'
            }
            for ($j = 0; $j -lt $groupCount; $j++) {
                $actualHash = Get-StringSha256 -Text ([string]$currentBlocks.CN[$boundary - 1 + $insertedBefore + $j].Content)
                if ($actualHash -ne [string]$hashes[$j]) { throw "Multi-gap inserted CN text hash differs in group at old CN index $boundary." }
            }
            $insertedBefore += $groupCount
            $priorBoundary = $boundary
        }
        if ($insertedBefore -ne $insertCount -or $insertedBefore -ne $paragraphDelta) {
            throw 'The multi-gap source-patch manifest counts do not match the inserted paragraph total.'
        }
        $cumulativeInserted = 0
        $groupCursor = 0
        for ($oldIndex = 1; $oldIndex -le $beforeBlocks.CN.Count; $oldIndex++) {
            while ($groupCursor -lt $groups.Count -and [int]$groups[$groupCursor].affected_cn_index -le $oldIndex) {
                $cumulativeInserted += [int]$groups[$groupCursor].inserted_cn_count
                $groupCursor++
            }
            $newIndex = $oldIndex + $cumulativeInserted
            $expected = $beforeBlocks.CN[$oldIndex - 1]
            $actual = $currentBlocks.CN[$newIndex - 1]
            foreach ($property in @('Lang', 'Source', 'Kind', 'Content')) {
                if ([string]$expected.$property -cne [string]$actual.$property) { throw "CN paragraph $oldIndex differs at property $property." }
            }
            if ([int]$actual.Index -ne $newIndex) { throw "CN paragraph $oldIndex has an unexpected shifted index." }
        }
        $tailStart = $beforeBlocks.CN.Count + 1
    } elseif ($patchMode -in @('internal_paragraph_split', 'internal_bulk_translation_draft')) {
        if ($paragraphDelta -ne ($insertCount + 1) -or $insertIndex -ne ($affectedIndex + 1)) {
            throw 'The internal-split source-patch manifest has inconsistent paragraph offsets.'
        }
        $beforeSplit = $beforeBlocks.CN[$affectedIndex - 1]
        $currentPrefix = $currentBlocks.CN[$affectedIndex - 1]
        $currentSuffix = $currentBlocks.CN[$insertIndex - 1 + $insertCount]
        if ((Get-StringSha256 -Text ([string]$beforeSplit.Content)) -ne [string]$sourceRevision.split_original_sha256 -or
            (Get-StringSha256 -Text ([string]$currentPrefix.Content)) -ne [string]$sourceRevision.split_prefix_sha256 -or
            (Get-StringSha256 -Text ([string]$currentSuffix.Content)) -ne [string]$sourceRevision.split_suffix_sha256 -or
            [string]$currentPrefix.Source -cne [string]$beforeSplit.Source -or
            [string]$currentSuffix.Source -cne [string]$beforeSplit.Source -or
            [string]$currentPrefix.Kind -cne [string]$beforeSplit.Kind -or
            [string]$currentSuffix.Kind -cne [string]$beforeSplit.Kind -or
            [string]$beforeSplit.Content -cne ([string]$currentPrefix.Content + [string]$currentSuffix.Content)) {
            throw 'The active CN split does not match the source-patch manifest.'
        }
        $tailStart = $affectedIndex + 1
    } elseif ($isCorrectionRevision) {
        if ([int]$sourceRevision.corrected_cn_count -ne 1 -or $insertIndex -ne $affectedIndex) {
            throw 'The CN text-correction manifest has inconsistent indices or count.'
        }
        $beforeRow = $beforeBlocks.CN[$affectedIndex - 1]
        $currentRow = $currentBlocks.CN[$affectedIndex - 1]
        foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind')) {
            if ([string]$beforeRow.$property -cne [string]$currentRow.$property) { throw "Corrected CN row changed structural property $property." }
        }
        if ((Get-StringSha256 -Text ([string]$beforeRow.Content)) -ne [string]$sourceRevision.expected_cn_text_sha256 -or
            (Get-StringSha256 -Text ([string]$currentRow.Content)) -ne [string]$sourceRevision.corrected_cn_text_sha256) {
            throw 'The active corrected CN text does not match the source-patch manifest.'
        }
        $tailStart = $affectedIndex + 1
    } else {
        $tailStart = $affectedIndex
    }
    for ($i = $tailStart; $i -le $beforeBlocks.CN.Count; $i++) {
        $expectedTail = $beforeBlocks.CN[$i - 1]
        $actualTail = $currentBlocks.CN[$i - 1 + $paragraphDelta]
        foreach ($property in @('Lang', 'Source', 'Kind', 'Content')) {
            if ([string]$expectedTail.$property -cne [string]$actualTail.$property) {
                throw "CN tail paragraph $i differs at property $property."
            }
        }
        if ([int]$actualTail.Index -ne ($i + $paragraphDelta)) {
            throw "CN tail paragraph $i has an unexpected shifted index."
        }
    }
    if ($patchMode -ne 'multi_gap_transaction' -and -not $isCorrectionRevision) {
        if ($patchMode -eq 'internal_bulk_translation_draft') {
            $archivedDraft = [string]$sourceRevision.approved_draft_archive_path
            $archivedInternalManifest = [string]$sourceRevision.draft_manifest_archive_path
            if (-not (Test-Path -LiteralPath $archivedDraft -PathType Leaf) -or
                -not (Test-Path -LiteralPath $archivedInternalManifest -PathType Leaf) -or
                (Get-FileSha256 -Path $archivedDraft) -ne [string]$sourceRevision.approved_draft_sha256 -or
                (Get-FileSha256 -Path $archivedInternalManifest) -ne [string]$sourceRevision.draft_manifest_sha256) {
                throw 'Internal bulk restore requires the hash-verified archived draft and manifest.'
            }
        }
        $translationHashes = @($sourceRevision.translation_sha256s)
        if ($translationHashes.Count -ne $insertCount) { throw 'The source-patch manifest has mismatched translation hashes.' }
        for ($i = 0; $i -lt $insertCount; $i++) {
            $actualHash = Get-StringSha256 -Text ([string]$currentBlocks.CN[$insertIndex - 1 + $i].Content)
            if ($actualHash -ne [string]$translationHashes[$i]) {
                throw "The active inserted CN paragraph $($i + 1) does not match the source-patch manifest."
            }
        }
    }

    if ([int]$currentState.cn_end_index -ne ([int]$beforeState.cn_end_index + $paragraphDelta)) {
        throw 'The active state CN range does not match the source-patch insertion count.'
    }
    if ([int]$currentState.jp_next_index -gt [int]$beforeState.jp_next_index -or
        [int]$currentState.cn_next_index -gt [int]$beforeState.cn_next_index) {
        throw 'The active committed cursor is beyond the source-patch before snapshot.'
    }
    if ([int]$currentState.jp_next_index -lt [int]$currentState.jp_start_index -or
        [int]$currentState.cn_next_index -lt [int]$currentState.cn_start_index) {
        throw 'The active committed cursor is outside the alignment range.'
    }

    $currentSourceRevision = @($currentState.source_revisions | Where-Object {
        [IO.Path]::GetFullPath([string]$_.revision_dir) -eq $resolvedRevision
    })
    $currentBookSourceRevision = @($currentBook.source_revisions | Where-Object {
        [IO.Path]::GetFullPath([string]$_.revision_dir) -eq $resolvedRevision
    })
    if ($currentSourceRevision.Count -ne 1 -or $currentBookSourceRevision.Count -ne 1) {
        throw 'The active state/book do not record exactly this source-patch revision.'
    }

    $batchDir = Join-Path $ResolvedAlignment 'batches'
    foreach ($mappingFile in @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' -ErrorAction SilentlyContinue)) {
        foreach ($record in (Get-JsonlRecords -Path $mappingFile.FullName)) {
            $usedCn = @(Expand-BlockRange -ById $currentBlocks.ById -ByLangIndex $currentBlocks.ByLangIndex `
                -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
            if ($usedCn.Count -gt 0 -and [int]$usedCn[-1].Index -ge $affectedIndex) {
                throw "A committed mapping already uses the source-patch insertion or later: $($record.job_id)/$($record.seq)."
            }
        }
    }

    $currentJobPath = Join-Path $ResolvedAlignment 'current_job.json'
    $currentResultPath = Join-Path $ResolvedAlignment 'current_result.jsonl'
    $currentJobId = if ($currentState.current_job_id) { [string]$currentState.current_job_id } else { $null }
    $currentJobHashBefore = $null
    $currentResultHashBefore = $null
    $currentResultExistsBefore = $false
    $currentJobFiles = New-Object System.Collections.Generic.List[string]
    $currentJobFileHashesBefore = @{}
    if ($currentJobId) {
        if (-not (Test-Path -LiteralPath $currentJobPath -PathType Leaf)) { throw 'state.json registers a current job, but current_job.json is missing.' }
        $currentJob = Read-JsonFile -Path $currentJobPath
        if ([string]$currentJob.job_id -ne $currentJobId -or [string]$currentJob.blocks_sha256 -ne $currentBlocksHash) {
            throw 'The registered current job does not match the active source-patch state.'
        }
        $currentJobHashBefore = Get-FileSha256 -Path $currentJobPath
        $currentJobFiles.Add($currentJobPath) | Out-Null
        $currentResultExistsBefore = Test-Path -LiteralPath $currentResultPath -PathType Leaf
        if ($currentResultExistsBefore) {
            $currentResultHashBefore = Get-FileSha256 -Path $currentResultPath
            $currentJobFiles.Add($currentResultPath) | Out-Null
        }
        foreach ($artifactName in @((Get-CurrentAlignmentArtifactNames) | Where-Object { $_ -notin @('current_job.json', 'current_result.jsonl') })) {
            $artifactPath = Join-Path $ResolvedAlignment $artifactName
            if ((Test-Path -LiteralPath $artifactPath -PathType Leaf) -and -not $currentJobFiles.Contains($artifactPath)) { $currentJobFiles.Add($artifactPath) | Out-Null }
        }
        foreach ($directoryName in @('jobs', 'results', 'validated')) {
            $directory = Join-Path $ResolvedAlignment $directoryName
            foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) {
                if (-not $currentJobFiles.Contains($file.FullName)) { $currentJobFiles.Add($file.FullName) | Out-Null }
            }
        }
        foreach ($path in $currentJobFiles) { $currentJobFileHashesBefore[$path] = Get-FileSha256 -Path $path }
    }

    Write-Host ("Validated source-patch restore: {0}; CN paragraphs {1} -> {2}." -f `
        $resolvedRevision, $currentBlocks.CN.Count, $beforeBlocks.CN.Count)
    Write-Host ("Preserved committed cursors: JP {0}; CN {1}." -f $currentState.jp_next_index, $currentState.cn_next_index)
    if (-not $Apply) {
        Write-Host 'No files were changed. Re-run with -Apply to restore the validated before snapshot.'
        return
    }

    $stateHashBefore = Get-FileSha256 -Path $statePath
    $bookHashBefore = Get-FileSha256 -Path $bookPath
    $blocksHashBefore = Get-FileSha256 -Path $blocksPath
    $cnInputHashBefore = Get-FileSha256 -Path $currentCnInputPath
    if ($currentJobId) {
        if ((Get-FileSha256 -Path $currentJobPath) -ne $currentJobHashBefore) { throw 'current_job.json changed during source-patch restore preparation.' }
        if ($currentResultExistsBefore -and (Get-FileSha256 -Path $currentResultPath) -ne $currentResultHashBefore) {
            throw 'current_result.jsonl changed during source-patch restore preparation.'
        }
        foreach ($path in $currentJobFiles) {
            if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or (Get-FileSha256 -Path $path) -ne [string]$currentJobFileHashesBefore[$path]) {
                throw "Current job artifact changed during source-patch restore preparation: $path"
            }
        }
    }

    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
    $restoreDir = Join-Path $revisionsRoot ("source-patch-revert-$stamp")
    New-Item -ItemType Directory -Force -Path $restoreDir | Out-Null
    Copy-Item -LiteralPath $statePath -Destination (Join-Path $restoreDir 'state.current.json')
    Copy-Item -LiteralPath $bookPath -Destination (Join-Path $restoreDir 'book.current.json')
    Copy-Item -LiteralPath $blocksPath -Destination (Join-Path $restoreDir 'blocks.current.tsv')
    Copy-Item -LiteralPath $currentCnInputPath -Destination (Join-Path $restoreDir 'cn_input.current.txt')
    $archivedCurrentJobDir = Join-Path $restoreDir 'invalidated_current_job'
    foreach ($path in $currentJobFiles) {
        New-Item -ItemType Directory -Force -Path $archivedCurrentJobDir | Out-Null
        Copy-Item -LiteralPath $path -Destination (Join-Path $archivedCurrentJobDir ([IO.Path]::GetFileName($path)))
    }

    $knownOutputFiles = New-Object System.Collections.Generic.List[string]
    foreach ($directory in @((Join-Path $ResolvedAlignment 'merged'), (Join-Path $ResolvedAlignment 'output'), [string]$currentBook.final_output_dir)) {
        foreach ($name in @('alignment.jsonl', 'merge-report.json', 'aligned.tsv', 'aligned_pairs.txt', 'aligned_cn.txt')) {
            $path = Join-Path $directory $name
            if ((Test-Path -LiteralPath $path -PathType Leaf) -and -not $knownOutputFiles.Contains($path)) {
                $knownOutputFiles.Add($path) | Out-Null
            }
        }
    }
    foreach ($name in @(Get-AlignmentFinalArtifactNames -Book $currentBook -OutputDir ([string]$currentBook.final_output_dir))) {
        $path = Join-Path ([string]$currentBook.final_output_dir) $name
        if ((Test-Path -LiteralPath $path -PathType Leaf) -and -not $knownOutputFiles.Contains($path)) {
            $knownOutputFiles.Add($path) | Out-Null
        }
    }
    $staleOutputDir = Join-Path $restoreDir 'stale_outputs'
    foreach ($path in $knownOutputFiles) {
        New-Item -ItemType Directory -Force -Path $staleOutputDir | Out-Null
        $archiveName = '{0}-{1}' -f ([IO.Path]::GetFileName((Split-Path -Parent $path))), ([IO.Path]::GetFileName($path))
        Copy-Item -LiteralPath $path -Destination (Join-Path $staleOutputDir $archiveName)
    }

    $restoredState = $currentState | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $restoredState.blocks_sha256 = [string]$beforeState.blocks_sha256
    $restoredState.cn_end_index = [int]$beforeState.cn_end_index
    $restoredState.current_job_id = $null
    $restoredState.current_job_path = $null
    $restoredState.completed = $false
    if (@($beforeState.PSObject.Properties.Name) -contains 'source_revisions') {
        $restoredState.source_revisions = $beforeState.source_revisions
    } else {
        Remove-PropertyIfPresent -Object $restoredState -Name 'source_revisions'
    }
    $restoredState.updated_at = (Get-Date).ToString('o')
    $restoredBook = $beforeBook | ConvertTo-Json -Depth 20 | ConvertFrom-Json

    $restoreManifest = [ordered]@{
        schema_version = 1
        run_id = [string]$currentState.run_id
        action = 'source_patch_restore'
        created_at = (Get-Date).ToString('o')
        reason = $RestoreReason.Trim()
        alignment_dir = $ResolvedAlignment
        source_patch_revision_dir = $resolvedRevision
        source_patch_manifest_sha256 = Get-FileSha256 -Path $manifestPath
        before_state_sha256 = Get-FileSha256 -Path $beforeStatePath
        before_book_sha256 = Get-FileSha256 -Path $beforeBookPath
        before_blocks_sha256 = $beforeBlocksHash
        before_cn_input_sha256 = $beforeCnInputHash
        current_state_sha256 = $stateHashBefore
        current_book_sha256 = $bookHashBefore
        current_blocks_sha256 = $blocksHashBefore
        current_cn_input_sha256 = $cnInputHashBefore
        preserved_jp_cursor = [int]$restoredState.jp_next_index
        preserved_cn_cursor = [int]$restoredState.cn_next_index
        invalidated_current_job_id = $currentJobId
        invalidated_files = @($currentJobFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    }
    $restoreManifestPath = Join-Path $restoreDir 'source-patch-restore.json'
    Write-JsonAtomic -Path $restoreManifestPath -Value $restoreManifest

    try {
        $inputTemp = $currentCnInputPath + '.source-patch-restore.tmp'
        $blocksTemp = $blocksPath + '.source-patch-restore.tmp'
        Copy-Item -LiteralPath $beforeCnInputPath -Destination $inputTemp -Force
        Copy-Item -LiteralPath $beforeBlocksPath -Destination $blocksTemp -Force
        Move-Item -LiteralPath $inputTemp -Destination $currentCnInputPath -Force
        Move-Item -LiteralPath $blocksTemp -Destination $blocksPath -Force
        Write-JsonAtomic -Path $statePath -Value $restoredState
        Write-JsonAtomic -Path $bookPath -Value $restoredBook
    } catch {
        Remove-Item -LiteralPath ($currentCnInputPath + '.source-patch-restore.tmp') -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath ($blocksPath + '.source-patch-restore.tmp') -Force -ErrorAction SilentlyContinue
        Copy-Item -LiteralPath (Join-Path $restoreDir 'cn_input.current.txt') -Destination $currentCnInputPath -Force
        Copy-Item -LiteralPath (Join-Path $restoreDir 'blocks.current.tsv') -Destination $blocksPath -Force
        Copy-Item -LiteralPath (Join-Path $restoreDir 'state.current.json') -Destination $statePath -Force
        Copy-Item -LiteralPath (Join-Path $restoreDir 'book.current.json') -Destination $bookPath -Force
        throw
    }

    foreach ($path in $currentJobFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    foreach ($path in $knownOutputFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }

    Write-ActivityEvent -AlignmentDir $ResolvedAlignment -Event 'source_patch_reverted' -Data ([ordered]@{
        run_id = [string]$restoredState.run_id
        reason = $RestoreReason.Trim()
        source_patch_revision_dir = $resolvedRevision
        restore_revision_dir = $restoreDir
        restore_manifest_sha256 = Get-FileSha256 -Path $restoreManifestPath
        restored_blocks_sha256 = $beforeBlocksHash
        restored_cn_input_sha256 = $beforeCnInputHash
        invalidated_current_job_id = $currentJobId
        jp_cursor = [int]$restoredState.jp_next_index
        cn_cursor = [int]$restoredState.cn_next_index
    })
    Write-ProgressSnapshot -AlignmentDir $ResolvedAlignment -Status 'source_patch_restored' `
        -Message 'The erroneous source patch was restored from its before snapshot; create a replacement job from the preserved cursors.'
    Write-Host ("Restored source-patch before snapshot: {0}" -f $restoreDir)
    Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $restoredState.jp_next_index, $restoredState.cn_next_index)
    Write-Host 'The previous current job and stale outputs were archived. Run make_alignment_job.ps1 to continue.'
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
if ($PSCmdlet.ParameterSetName -eq 'Restore') {
    Invoke-SourcePatchRestore -ResolvedAlignment $resolvedAlignment -RevisionDir $RestoreRevisionDir `
        -RestoreReason $Reason -Apply:$Apply
    return
}
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'A completed alignment cannot receive a source patch.' }
if ((Get-FileSha256 -Path $state.blocks_path) -ne [string]$state.blocks_sha256) {
    throw 'blocks.tsv changed after initialization.'
}
if ((Get-FileSha256 -Path $state.config_path) -ne [string]$state.config_sha256) {
    throw 'alignment_config.json changed after initialization.'
}

$bookRoot = Split-Path -Parent $resolvedAlignment
$bookPath = Join-Path $bookRoot 'book.json'
$book = Read-JsonFile -Path $bookPath
if ([IO.Path]::GetFullPath([string]$book.alignment_dir) -ne [IO.Path]::GetFullPath($resolvedAlignment)) {
    throw 'book.json does not describe the requested alignment directory.'
}
if ([IO.Path]::GetFullPath([string]$book.blocks_path) -ne [IO.Path]::GetFullPath([string]$state.blocks_path)) {
    throw 'book.json and state.json use different blocks files.'
}

$isInternalBulk = $PSCmdlet.ParameterSetName -eq 'InternalBulkDraft'
$isBulkDraft = $PSCmdlet.ParameterSetName -in @('BulkDraft', 'InternalBulkDraft')
$isMultiGap = $PSCmdlet.ParameterSetName -eq 'MultiGap'
$isInternalSplit = $PSCmdlet.ParameterSetName -in @('InternalSingle', 'InternalMultiple', 'InternalBulkDraft')
$isTextCorrection = $PSCmdlet.ParameterSetName -eq 'TextCorrection'
$resolvedDraftPath = $null
$approvedDraftHash = $null
$draftRecords = @()
$patchGroupRecords = @()
$internalManifestPath = $null
$internalManifestHash = $null
$internalManifest = $null
if ($isBulkDraft) {
    $draftRoot = [IO.Path]::GetFullPath((Join-Path ([string]$book.final_output_dir) 'tmp\bulk-translation'))
    $resolvedDraftPath = [IO.Path]::GetFullPath($DraftPath)
    $draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
    if (-not $resolvedDraftPath.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "DraftPath must be inside the book draft directory: $draftRoot"
    }
    if (-not (Test-Path -LiteralPath $resolvedDraftPath -PathType Leaf)) {
        throw "Missing bulk translation draft: $resolvedDraftPath"
    }
    $approvedDraftHash = $ApprovedDraftSha256.ToLowerInvariant()
    $actualDraftHash = Get-FileSha256 -Path $resolvedDraftPath
    if ($actualDraftHash -ne $approvedDraftHash) {
        throw "The bulk translation draft hash does not match the user-approved hash; expected=$approvedDraftHash actual=$actualDraftHash."
    }
    $draftRecords = @(Get-JsonlRecords -Path $resolvedDraftPath)
    if ($isInternalBulk) {
        $internalManifestPath = $resolvedDraftPath + '.manifest.json'
        if (-not (Test-Path -LiteralPath $internalManifestPath -PathType Leaf)) {
            throw 'Internal bulk draft requires its generator-created read-only manifest.'
        }
        $internalManifestHash = Get-FileSha256 -Path $internalManifestPath
        $internalManifest = Read-JsonFile -Path $internalManifestPath
        if ([int]$internalManifest.schema_version -ne 1 -or
            [string]$internalManifest.patch_mode -cne 'internal_bulk_translation_draft' -or
            [string]$internalManifest.book_id -cne [string]$book.book_id -or
            [string]$internalManifest.run_id -cne [string]$state.run_id -or
            [string]$internalManifest.blocks_sha256 -cne [string]$state.blocks_sha256 -or
            [string]$internalManifest.draft_path -cne $resolvedDraftPath -or
            [string]$internalManifest.split_cn_id -cne $SplitCnId -or
            [string]$internalManifest.expected_cn_prefix -cne $ExpectedCnPrefix -or
            [string]$internalManifest.expected_cn_suffix -cne $ExpectedCnSuffix) {
            throw 'Internal bulk manifest metadata or exact split boundary does not match this patch.'
        }
        if ([string]$internalManifest.generator_sha256 -cne (Get-FileSha256 -Path (Join-Path $scriptDir 'new_cn_translation_draft.ps1'))) {
            throw 'Internal bulk draft generator changed after draft creation; regenerate the draft.'
        }
        $frozenDraftRecords = @($internalManifest.records)
        if ($draftRecords.Count -ne $frozenDraftRecords.Count) { throw 'Internal bulk draft line count changed.' }
        for ($i = 0; $i -lt $draftRecords.Count; $i++) {
            $draftRow = $draftRecords[$i]
            $frozenRow = $frozenDraftRecords[$i]
            $expectedNames = @($frozenRow.PSObject.Properties.Name) + @('manifest_sha256', 'cn_translation')
            if ((@($draftRow.PSObject.Properties.Name | Sort-Object) -join '|') -cne
                (@($expectedNames | Sort-Object) -join '|')) { throw "Internal bulk draft fields changed on line $($i + 1)." }
            if ([string]$draftRow.manifest_sha256 -cne $internalManifestHash) { throw 'Internal bulk manifest hash changed.' }
            foreach ($property in $frozenRow.PSObject.Properties) {
                $actual = ConvertTo-Json -InputObject $draftRow.($property.Name) -Compress -Depth 6
                $expected = ConvertTo-Json -InputObject $property.Value -Compress -Depth 6
                if ($actual -cne $expected) { throw "Internal bulk read-only field $($property.Name) changed on line $($i + 1)." }
            }
        }
    }
    [string[]]$patchJpIds = @($draftRecords | ForEach-Object { [string]$_.jp_id })
    [string[]]$translationTexts = @($draftRecords | ForEach-Object { [string]$_.cn_translation })
} elseif ($isMultiGap) {
    try { $patchGroupInputs = @($PatchGroupsJson | ConvertFrom-Json -Depth 10) }
    catch { throw "PatchGroupsJson is not valid JSON: $($_.Exception.Message)" }
    if ($patchGroupInputs.Count -lt 2) { throw 'MultiGap requires at least two non-contiguous patch groups.' }
    $flatJpIds = New-Object System.Collections.Generic.List[string]
    $flatTranslations = New-Object System.Collections.Generic.List[string]
    foreach ($groupNumber in 0..($patchGroupInputs.Count - 1)) {
        $group = $patchGroupInputs[$groupNumber]
        foreach ($requiredName in @('for_jp_ids', 'before_cn_id', 'translations')) {
            if (@($group.PSObject.Properties.Name) -notcontains $requiredName) { throw "Patch group $($groupNumber + 1) is missing $requiredName." }
        }
        $groupJpIds = @($group.for_jp_ids | ForEach-Object { ([string]$_).Trim() })
        $groupTranslations = @($group.translations | ForEach-Object { ([string]$_).Trim() })
        if ($groupJpIds.Count -lt 1 -or $groupJpIds.Count -ne $groupTranslations.Count) {
            throw "Patch group $($groupNumber + 1) must have the same non-zero number of JP IDs and translations."
        }
        if ([string]::IsNullOrWhiteSpace([string]$group.before_cn_id)) { throw "Patch group $($groupNumber + 1) has an empty before_cn_id." }
        $patchGroupRecords += [pscustomobject]@{
            for_jp_ids = @($groupJpIds)
            before_cn_id = ([string]$group.before_cn_id).Trim()
            translations = @($groupTranslations)
        }
        foreach ($value in $groupJpIds) { $flatJpIds.Add($value) | Out-Null }
        foreach ($value in $groupTranslations) { $flatTranslations.Add($value) | Out-Null }
    }
    [string[]]$patchJpIds = @($flatJpIds)
    [string[]]$translationTexts = @($flatTranslations)
    $BeforeCnId = [string]$patchGroupRecords[0].before_cn_id
    $ForJpIds = @($patchJpIds)
    $Translations = @($translationTexts)
} else {
    [string[]]$patchJpIds = if ($PSCmdlet.ParameterSetName -in @('Multiple', 'InternalMultiple')) { $ForJpIds } else { @($ForJpId) }
    [string[]]$translationTexts = if ($PSCmdlet.ParameterSetName -in @('Multiple', 'InternalMultiple')) { $Translations } else { @($Translation) }
}
if ($isBulkDraft) {
    if ($patchJpIds.Count -lt 11 -or $patchJpIds.Count -gt 300) {
        throw 'A bulk translation draft must cover between 11 and 300 consecutive JP paragraphs.'
    }
} elseif ($patchJpIds.Count -lt 1 -or $patchJpIds.Count -gt 10) {
    throw 'A direct source patch must cover between 1 and 10 consecutive JP paragraphs.'
}
if ($translationTexts.Count -ne $patchJpIds.Count) {
    throw "ForJpIds and Translations must contain the same number of items; JP=$($patchJpIds.Count), translations=$($translationTexts.Count)."
}
for ($i = 0; $i -lt $patchJpIds.Count; $i++) {
    $patchJpIds[$i] = ([string]$patchJpIds[$i]).Trim()
    if ($isBulkDraft) {
        if ([string]$translationTexts[$i] -cne ([string]$translationTexts[$i]).Trim()) {
            throw "Bulk draft translation $($i + 1) has leading or trailing whitespace."
        }
    } else {
        $translationTexts[$i] = ([string]$translationTexts[$i]).Trim()
    }
    if ([string]::IsNullOrWhiteSpace($patchJpIds[$i])) { throw "JP ID $($i + 1) cannot be empty." }
    if ([string]::IsNullOrWhiteSpace($translationTexts[$i])) { throw "Translation $($i + 1) cannot be empty." }
    if ($translationTexts[$i] -match "[`r`n`t]") {
        throw "Translation $($i + 1) must be exactly one physical paragraph without tabs or line breaks."
    }
}
$patchCount = $patchJpIds.Count
if ($isTextCorrection -and ([string]::IsNullOrWhiteSpace($ExpectedCnText) -or
    $ExpectedCnText -cne $ExpectedCnText.Trim() -or $ExpectedCnText -match "[`r`n`t]" -or
    $ExpectedCnText -ceq $translationTexts[0])) {
    throw 'ExpectedCnText must exactly identify a different, single frozen CN paragraph.'
}
if ([string]::IsNullOrWhiteSpace($ApprovalReference.Trim())) { throw 'ApprovalReference cannot be empty.' }
if ([string]::IsNullOrWhiteSpace($Reason.Trim())) { throw 'Reason cannot be empty.' }
if ($isInternalSplit) {
    foreach ($part in @($ExpectedCnPrefix, $ExpectedCnSuffix)) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -match "[`r`n`t]") {
            throw 'ExpectedCnPrefix and ExpectedCnSuffix must each be one non-empty physical paragraph fragment without tabs or line breaks.'
        }
        if ($part -cne $part.Trim()) {
            throw 'ExpectedCnPrefix and ExpectedCnSuffix cannot have leading or trailing whitespace.'
        }
    }
}

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
$targetCnId = if ($isInternalSplit) { $SplitCnId } elseif ($isTextCorrection) { $CorrectionCnId } else { $BeforeCnId }
if (-not $blocks.ById.ContainsKey($targetCnId) -or [string]$blocks.ById[$targetCnId].Lang -ne 'CN') {
    throw "The requested CN boundary is not a CN block in the frozen source: $targetCnId"
}
if ($isInternalSplit) {
    $originalSplitText = [string]$blocks.ById[$targetCnId].Content
    if ($originalSplitText -cne ($ExpectedCnPrefix + $ExpectedCnSuffix)) {
        throw 'ExpectedCnPrefix + ExpectedCnSuffix must exactly reproduce the frozen SplitCnId content.'
    }
    if ($isInternalBulk -and
        ([int]$internalManifest.split_cn_index -ne [int]$blocks.ById[$targetCnId].Index -or
         [string]$internalManifest.original_cn_text -cne $originalSplitText -or
         [string]$internalManifest.original_cn_sha256 -cne (Get-StringSha256 -Text $originalSplitText))) {
        throw 'Internal bulk manifest does not identify the exact frozen CN paragraph.'
    }
}
if ($isTextCorrection -and [string]$blocks.ById[$targetCnId].Content -cne $ExpectedCnText) {
    throw 'ExpectedCnText does not exactly match the frozen CN paragraph.'
}
$patchJpIndices = New-Object System.Collections.Generic.List[int]
foreach ($patchJpId in $patchJpIds) {
    if (-not $blocks.ById.ContainsKey($patchJpId) -or [string]$blocks.ById[$patchJpId].Lang -ne 'JP') {
        throw "ForJpId is not a JP block in the frozen source: $patchJpId"
    }
    $patchJpIndices.Add([int]$blocks.ById[$patchJpId].Index) | Out-Null
}
$patchOrigin = if ($AutoSmallGap) { 'ai_auto_small_gap' } else { 'user_confirmed' }
if ($AutoSmallGap) {
    if ($patchCount -lt 1 -or $patchCount -gt 3) {
        throw "AutoSmallGap supports at most 3 consecutive JP paragraphs (requested $patchCount); stop and request user confirmation for larger gaps."
    }
    $autoJpChars = 0
    foreach ($patchJpId in $patchJpIds) { $autoJpChars += ([string]$blocks.ById[$patchJpId].Content).Length }
    if ($autoJpChars -gt 300) {
        throw "AutoSmallGap exceeds the 300-character JP limit (actual $autoJpChars chars); stop and request user confirmation."
    }
    $autoCnChars = 0
    foreach ($t in $translationTexts) { $autoCnChars += ([string]$t).Length }
    if ($autoCnChars -gt 450) {
        throw "AutoSmallGap exceeds the 450-character CN translation limit (actual $autoCnChars chars); stop and request user confirmation."
    }
    if ($ApprovalReference.Trim().Length -lt 12) {
        throw 'AutoSmallGap requires ApprovalReference (>= 12 chars) summarizing the 3-candidate comparison and selection rationale.'
    }
    $activityLogPath = Join-Path $resolvedAlignment 'activity.jsonl'
    $priorAutoJpCount = 0
    if (Test-Path -LiteralPath $activityLogPath -PathType Leaf) {
        foreach ($ev in @(Get-JsonlRecords -Path $activityLogPath)) {
            if ([string]$ev.event -eq 'cn_source_patched' -and
                [string]$ev.run_id -eq [string]$state.run_id -and
                ($ev.PSObject.Properties.Name -contains 'patch_origin') -and
                [string]$ev.patch_origin -eq 'ai_auto_small_gap') {
                $priorAutoJpCount += [int]$ev.for_jp_count
            }
        }
    }
    if (($priorAutoJpCount + $patchCount) -gt 15) {
        throw "AutoSmallGap cumulative book limit (15 JP paragraphs) would be exceeded (existing=$priorAutoJpCount, requested=$patchCount). Stop and request user confirmation."
    }
}
if ($isBulkDraft) {
    for ($i = 0; $i -lt $draftRecords.Count; $i++) {
        $record = $draftRecords[$i]
        $jpRow = $blocks.ById[$patchJpIds[$i]]
        $expectedSchema = if ($isInternalBulk) { 2 } else { 1 }
        if ([int]$record.schema_version -ne $expectedSchema) { throw "Unsupported bulk draft schema on line $($i + 1)." }
        if ([string]$record.book_id -cne [string]$book.book_id) { throw "Bulk draft book_id changed on line $($i + 1)." }
        if ([string]$record.run_id -cne [string]$state.run_id) { throw "Bulk draft run_id changed on line $($i + 1)." }
        if ([string]$record.blocks_sha256 -cne [string]$state.blocks_sha256) { throw "Bulk draft blocks hash changed on line $($i + 1)." }
        if ($isInternalBulk) {
            $jpText = [string]$jpRow.Content
            $jpPrefix = [string]$record.expected_jp_prefix
            if ([string]$record.patch_mode -cne 'internal_bulk_translation_draft' -or
                [string]$record.split_cn_id -cne $SplitCnId -or
                ($i -gt 0 -and $jpPrefix.Length -ne 0) -or $jpPrefix -match "[`r`n`t]" -or
                -not $jpText.StartsWith($jpPrefix, [StringComparison]::Ordinal) -or
                $jpPrefix.Length -ge $jpText.Length -or
                [string]$record.jp_excerpt -cne $jpText.Substring($jpPrefix.Length)) {
                throw "Internal bulk JP fragment or split boundary changed on line $($i + 1)."
            }
        } elseif ([string]$record.insert_before_cn_id -cne $BeforeCnId) { throw "Bulk draft insertion boundary changed on line $($i + 1)." }
        if ([int]$record.jp_index -ne [int]$jpRow.Index) { throw "Bulk draft JP index changed on line $($i + 1)." }
        if ([string]$record.jp_text -cne [string]$jpRow.Content) { throw "Bulk draft JP text changed on line $($i + 1)." }
        if ([string]$record.jp_sha256 -cne (Get-StringSha256 -Text ([string]$jpRow.Content))) {
            throw "Bulk draft JP text hash changed on line $($i + 1)."
        }
        if ([string]$record.translation_origin -cne 'AI_DRAFT') { throw "Bulk draft origin changed on line $($i + 1)." }
    }
}
if ($isMultiGap) {
    $seenJp = @{}
    $previousGroupLast = 0
    foreach ($group in $patchGroupRecords) {
        $groupIndices = @($group.for_jp_ids | ForEach-Object { [int]$blocks.ById[$_].Index })
        for ($i = 1; $i -lt $groupIndices.Count; $i++) {
            if ($groupIndices[$i] -ne ($groupIndices[$i - 1] + 1)) { throw 'Each MultiGap JP group must be internally consecutive.' }
        }
        if ($groupIndices[0] -le $previousGroupLast) { throw 'MultiGap groups must be ordered by JP position and cannot overlap.' }
        $previousGroupLast = $groupIndices[-1]
        foreach ($id in $group.for_jp_ids) {
            if ($seenJp.ContainsKey($id)) { throw "JP ID occurs in more than one patch group: $id" }
            $seenJp[$id] = $true
        }
    }
} else {
    for ($i = 1; $i -lt $patchJpIndices.Count; $i++) {
        if ($patchJpIndices[$i] -ne ($patchJpIndices[$i - 1] + 1)) {
            throw 'ForJpIds must be ordered consecutive JP paragraphs.'
        }
    }
}
$firstJpIndex = $patchJpIndices[0]
$lastJpIndex = $patchJpIndices[-1]
$targetCnIndex = [int]$blocks.ById[$targetCnId].Index
$multiGapTargets = @()
if ($isMultiGap) {
    $previousCnIndex = 0
    $previousJpIndex = 0
    foreach ($group in $patchGroupRecords) {
        $boundaryId = [string]$group.before_cn_id
        if (-not $blocks.ById.ContainsKey($boundaryId) -or [string]$blocks.ById[$boundaryId].Lang -ne 'CN') {
            throw "MultiGap boundary is not a CN block in the frozen source: $boundaryId"
        }
        $boundaryIndex = [int]$blocks.ById[$boundaryId].Index
        $groupFirstJpIndex = [int]$blocks.ById[$group.for_jp_ids[0]].Index
        if ($boundaryIndex -le $previousCnIndex -or $groupFirstJpIndex -le $previousJpIndex) {
            throw 'MultiGap insertion boundaries and JP groups must both be strictly ordered.'
        }
        $groupLastJpIndex = [int]$blocks.ById[$group.for_jp_ids[-1]].Index
        $multiGapTargets += [pscustomobject]@{
            before_cn_id = $boundaryId
            cn_index = $boundaryIndex
            jp_start_index = $groupFirstJpIndex
            jp_end_index = $groupLastJpIndex
            for_jp_ids = @($group.for_jp_ids)
            translations = @($group.translations)
        }
        $previousCnIndex = $boundaryIndex
        $previousJpIndex = $groupLastJpIndex
    }
    $targetCnIndex = [int]$multiGapTargets[0].cn_index
}
if ($firstJpIndex -lt [int]$state.jp_next_index -or $lastJpIndex -gt [int]$state.jp_end_index) {
    throw "Every ForJpId must be uncommitted and inside the active JP range; range=$firstJpIndex..$lastJpIndex, next=$($state.jp_next_index)."
}
if ($targetCnIndex -lt [int]$state.cn_next_index -or $targetCnIndex -gt [int]$state.cn_end_index) {
    throw "The requested CN boundary must be uncommitted and inside the active CN range; index=$targetCnIndex, next=$($state.cn_next_index)."
}
if ($isBulkDraft -and -not $isInternalBulk -and ($firstJpIndex -ne [int]$state.jp_next_index -or $targetCnIndex -ne [int]$state.cn_next_index)) {
    throw "A bulk translation draft must start at both active cursors; JP=$firstJpIndex/$($state.jp_next_index), CN=$targetCnIndex/$($state.cn_next_index)."
}

$currentJobPath = Join-Path $resolvedAlignment 'current_job.json'
$currentResultPath = Join-Path $resolvedAlignment 'current_result.jsonl'
$currentJobId = if ($state.current_job_id) { [string]$state.current_job_id } else { $null }
if ($currentJobId) {
    if ($isInternalBulk) { throw 'Internal bulk patch requires current_job_id to be empty; preserve or invalidate the job through the controlled workflow.' }
    $currentJob = Read-JsonFile -Path $currentJobPath
    if ([string]$currentJob.job_id -ne $currentJobId) { throw 'current_job.json does not match state.json.' }
    if ([string]$currentJob.blocks_sha256 -ne [string]$state.blocks_sha256) { throw 'current_job.json uses a different blocks hash.' }
    if (-not $isBulkDraft) {
        foreach ($patchJpId in $patchJpIds) {
            if (@($currentJob.jp_required | Where-Object { [string]$_.id -eq $patchJpId }).Count -ne 1) {
                throw "ForJpId is not part of the current job: $patchJpId"
            }
        }
        $requiredBoundaries = if ($isMultiGap) { @($multiGapTargets | ForEach-Object { [string]$_.before_cn_id }) } else { @($targetCnId) }
        foreach ($boundary in $requiredBoundaries) {
            if (@($currentJob.cn_candidates | Where-Object { [string]$_.id -eq $boundary }).Count -ne 1) {
                throw "The requested CN boundary is not part of the current job candidate window: $boundary"
            }
        }
    }
}
if ($isTextCorrection -and -not $currentJobId) {
    throw 'A CN text correction requires a materialized unsubmitted current job.'
}

$batchDir = Join-Path $resolvedAlignment 'batches'
foreach ($mappingFile in @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' -ErrorAction SilentlyContinue)) {
    foreach ($record in (Get-JsonlRecords -Path $mappingFile.FullName)) {
        $usedCn = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex `
            -StartId $record.cn_start -EndId $record.cn_end -ExpectedLang 'CN')
        if ($usedCn.Count -gt 0 -and [int]$usedCn[-1].Index -ge $targetCnIndex) {
            throw "A committed mapping already uses CN index $targetCnIndex or later: $($record.job_id)/$($record.seq)."
        }
    }
}

$cnInputPath = [IO.Path]::GetFullPath([string]$book.cn_input.copied_path)
if (-not (Test-Path -LiteralPath $cnInputPath -PathType Leaf)) { throw "Frozen CN input is missing: $cnInputPath" }
if ((Get-FileSha256 -Path $cnInputPath) -ne [string]$book.cn_input.sha256) {
    throw 'The frozen CN input hash does not match book.json.'
}
$inputDir = [IO.Path]::GetFullPath([string]$book.input_dir)
if ((Split-Path -Parent $cnInputPath) -ne $inputDir) { throw 'The frozen CN input is outside book.json.input_dir.' }

$cnText = [IO.File]::ReadAllText($cnInputPath, [Text.Encoding]::UTF8)
$cnUnits = @(Get-ParagraphUnits -Text $cnText)
if ($cnUnits.Count -ne $blocks.CN.Count) { throw 'Frozen CN input paragraph count differs from blocks.tsv.' }
for ($i = 0; $i -lt $cnUnits.Count; $i++) {
    if (-not (Test-SourceUnitMatchesBlockContent -SourceText ([string]$cnUnits[$i]) -BlockText ([string]$blocks.CN[$i].Content))) {
        throw "Frozen CN input differs from blocks.tsv at paragraph $($i + 1)."
    }
}

$normalizedInput = $cnText -replace "\r\n", "`n" -replace "\r", "`n"
$rawLines = New-Object System.Collections.Generic.List[string]
foreach ($line in $normalizedInput.Split("`n")) { $rawLines.Add($line) | Out-Null }
$rawTargetIndex = -1
$paragraphNumber = 0
for ($i = 0; $i -lt $rawLines.Count; $i++) {
    if (-not [string]::IsNullOrWhiteSpace($rawLines[$i])) {
        $paragraphNumber++
        if ($paragraphNumber -eq $targetCnIndex) { $rawTargetIndex = $i; break }
    }
}
if ($rawTargetIndex -lt 0) { throw "Could not locate CN paragraph $targetCnIndex in the frozen input." }
$insertedCnIndex = if ($isInternalSplit) { $targetCnIndex + 1 } else { $targetCnIndex }
$cnParagraphDelta = if ($isTextCorrection) { 0 } elseif ($isInternalSplit) { $patchCount + 1 } else { $patchCount }
if ($isMultiGap) {
    $insertionsDescending = @($multiGapTargets | Sort-Object cn_index -Descending)
    foreach ($target in $insertionsDescending) {
        $rawTargetIndexForGroup = -1
        $paragraphNumberForGroup = 0
        for ($i = 0; $i -lt $rawLines.Count; $i++) {
            if (-not [string]::IsNullOrWhiteSpace($rawLines[$i])) {
                $paragraphNumberForGroup++
                if ($paragraphNumberForGroup -eq [int]$target.cn_index) { $rawTargetIndexForGroup = $i; break }
            }
        }
        if ($rawTargetIndexForGroup -lt 0) { throw "Could not locate CN boundary $($target.before_cn_id) in the frozen input." }
        for ($i = 0; $i -lt $target.translations.Count; $i++) {
            $rawLines.Insert($rawTargetIndexForGroup + $i, [string]$target.translations[$i])
        }
    }
    $cnParagraphDelta = $patchCount
} elseif ($isInternalSplit) {
    $rawLines[$rawTargetIndex] = $ExpectedCnPrefix
    for ($i = 0; $i -lt $patchCount; $i++) {
        $rawLines.Insert($rawTargetIndex + 1 + $i, $translationTexts[$i])
    }
    $rawLines.Insert($rawTargetIndex + 1 + $patchCount, $ExpectedCnSuffix)
} elseif ($isTextCorrection) {
    $rawLines[$rawTargetIndex] = $translationTexts[0]
} else {
    for ($i = 0; $i -lt $patchCount; $i++) {
        $rawLines.Insert($rawTargetIndex + $i, $translationTexts[$i])
    }
}
$newline = if ($cnText.Contains("`r`n")) { "`r`n" } else { "`n" }
$patchedCnText = @($rawLines | ForEach-Object { $_ }) -join $newline

$projectRoot = Split-Path -Parent $scriptDir
$tempRoot = Join-Path $projectRoot '_tmp'
$stamp = (Get-Date).ToString('yyyyMMdd-HHmmss-fff')
$stageDir = Join-Path $tempRoot ("source-patch-stage-$stamp")
$stageInputDir = Join-Path $stageDir 'input'
$stageWorkingDir = Join-Path $stageDir 'working'
New-Item -ItemType Directory -Force -Path $stageInputDir, $stageWorkingDir | Out-Null

try {
    foreach ($file in @(Get-ChildItem -LiteralPath $inputDir -File -Filter '*.txt')) {
        Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $stageInputDir $file.Name)
    }
    $stagedCnPath = Join-Path $stageInputDir ([IO.Path]::GetFileName($cnInputPath))
    Write-Utf8NoBom -Path $stagedCnPath -Text $patchedCnText
    & (Join-Path $scriptDir 'make_blocks.ps1') -InputDir $stageInputDir -WorkingDir $stageWorkingDir
    $stagedBlocksPath = Join-Path $stageWorkingDir 'blocks.tsv'
    $patchedBlocks = Get-BlocksData -BlocksPath $stagedBlocksPath

    if ($patchedBlocks.JP.Count -ne $blocks.JP.Count) { throw 'The source patch unexpectedly changed the JP paragraph count.' }
    for ($i = 0; $i -lt $blocks.JP.Count; $i++) {
        Assert-SameBlock -Expected $blocks.JP[$i] -Actual $patchedBlocks.JP[$i] -Label "JP paragraph $($i + 1)"
    }
    if ($patchedBlocks.CN.Count -ne ($blocks.CN.Count + $cnParagraphDelta)) {
        throw "The source patch must change the CN paragraph count by exactly $cnParagraphDelta."
    }
    for ($i = 0; $i -lt ($targetCnIndex - 1); $i++) {
        Assert-SameBlock -Expected $blocks.CN[$i] -Actual $patchedBlocks.CN[$i] -Label "Committed CN prefix paragraph $($i + 1)"
    }
    if ($isInternalSplit) {
        $oldSplitRow = $blocks.CN[$targetCnIndex - 1]
        $newPrefixRow = $patchedBlocks.CN[$targetCnIndex - 1]
        $newSuffixRow = $patchedBlocks.CN[$targetCnIndex + $patchCount]
        if ([string]$newPrefixRow.Content -cne $ExpectedCnPrefix -or
            [string]$newSuffixRow.Content -cne $ExpectedCnSuffix -or
            [string]$newPrefixRow.Source -cne [string]$oldSplitRow.Source -or
            [string]$newSuffixRow.Source -cne [string]$oldSplitRow.Source -or
            [string]$newPrefixRow.Kind -cne [string]$oldSplitRow.Kind -or
            [string]$newSuffixRow.Kind -cne [string]$oldSplitRow.Kind) {
            throw 'The staged blocks file does not preserve the exact requested CN split.'
        }
    }
    if ($isMultiGap) {
        $offset = 0
        foreach ($target in $multiGapTargets) {
            $groupInsertIndex = [int]$target.cn_index + $offset
            for ($i = 0; $i -lt $target.translations.Count; $i++) {
                if ([string]$patchedBlocks.CN[$groupInsertIndex - 1 + $i].Content -cne [string]$target.translations[$i]) {
                    throw "The staged blocks file does not contain approved translation at $($target.before_cn_id), item $($i + 1)."
                }
            }
            $offset += $target.translations.Count
        }
    } elseif ($isTextCorrection) {
        $oldRow = $blocks.CN[$targetCnIndex - 1]
        $newRow = $patchedBlocks.CN[$targetCnIndex - 1]
        foreach ($property in @('ID', 'Lang', 'Source', 'Index', 'Kind')) {
            if ([string]$oldRow.$property -cne [string]$newRow.$property) { throw "CN correction changed structural property $property." }
        }
        if ([string]$newRow.Content -cne $translationTexts[0]) { throw 'Staged corrected CN content does not equal the approved text.' }
    } else {
      for ($i = 0; $i -lt $patchCount; $i++) {
        if ([string]$patchedBlocks.CN[$insertedCnIndex - 1 + $i].Content -cne [string]$translationTexts[$i]) {
            throw "The staged blocks file does not contain approved translation $($i + 1) at the requested position."
        }
      }
    }
    if ($isMultiGap) {
        $cumulativeInsertions = 0
        $groupCursor = 0
        for ($oldIndex = 1; $oldIndex -le $blocks.CN.Count; $oldIndex++) {
            while ($groupCursor -lt $multiGapTargets.Count -and [int]$multiGapTargets[$groupCursor].cn_index -le $oldIndex) {
                $cumulativeInsertions += @($multiGapTargets[$groupCursor].translations).Count
                $groupCursor++
            }
            $newIndex = $oldIndex + $cumulativeInsertions
            $oldRow = $blocks.CN[$oldIndex - 1]
            $newRow = $patchedBlocks.CN[$newIndex - 1]
            foreach ($property in @('Lang', 'Source', 'Kind', 'Content')) {
                if ([string]$oldRow.$property -cne [string]$newRow.$property) {
                    throw "The CN source changed unexpectedly at old paragraph $oldIndex ($property)."
                }
            }
            if ([int]$newRow.Index -ne $newIndex) { throw "The CN index shifted unexpectedly at old paragraph $oldIndex." }
        }
    } else {
        $oldTailStart = if ($isInternalSplit -or $isTextCorrection) { $targetCnIndex + 1 } else { $targetCnIndex }
        for ($oldIndex = $oldTailStart; $oldIndex -le $blocks.CN.Count; $oldIndex++) {
            $oldRow = $blocks.CN[$oldIndex - 1]
            $newRow = $patchedBlocks.CN[$oldIndex - 1 + $cnParagraphDelta]
            if ([string]$oldRow.Content -cne [string]$newRow.Content -or [string]$oldRow.Source -cne [string]$newRow.Source) {
                throw "The CN tail changed unexpectedly while shifting old paragraph $oldIndex."
            }
        }
    }

    $stateHashBefore = Get-FileSha256 -Path $statePath
    $bookHashBefore = Get-FileSha256 -Path $bookPath
    $blocksHashBefore = Get-FileSha256 -Path ([string]$state.blocks_path)
    $cnInputHashBefore = Get-FileSha256 -Path $cnInputPath
    $blocksHashAfter = Get-FileSha256 -Path $stagedBlocksPath
    $cnInputHashAfter = Get-FileSha256 -Path $stagedCnPath

    $patchLabel = if ($isBulkDraft) { '{0} .. {1}' -f $patchJpIds[0], $patchJpIds[-1] } else { $patchJpIds -join ', ' }
    if ($isMultiGap) {
        Write-Host ("Validated one multi-gap CN source transaction: {0} groups, {1} JP paragraph(s), {2} inserted translation(s)." -f `
            $multiGapTargets.Count, $patchJpIds.Count, $patchCount)
        foreach ($target in $multiGapTargets) {
            Write-Host ("  {0}..{1} before {2} (CN index {3})" -f $target.for_jp_ids[0], $target.for_jp_ids[-1], $target.before_cn_id, $target.cn_index)
        }
    } elseif ($isTextCorrection) {
        Write-Host ("Validated approved CN text correction: {0} (CN index {1})." -f $CorrectionCnId, $targetCnIndex)
    } elseif ($isInternalSplit) {
        Write-Host ("Validated CN source patch: split {0} and insert {1} paragraph(s) for {2}." -f `
            $targetCnId, $patchCount, $patchLabel)
    } else {
        Write-Host ("Validated CN source patch: insert {0} paragraph(s) before {1} for {2}." -f `
            $patchCount, $targetCnId, $patchLabel)
    }
    if ($isBulkDraft) { Write-Host ("Approved bulk draft SHA256: {0}" -f $approvedDraftHash) }
    Write-Host ("CN paragraphs: {0} -> {1}; cursors remain JP {2} / CN {3}." -f `
        $blocks.CN.Count, $patchedBlocks.CN.Count, $state.jp_next_index, $state.cn_next_index)
    if (-not $Apply) {
        Write-Host 'No files were changed. Re-run with -Apply after confirming the exact translation and approval reference.'
        return
    }

    if ((Get-FileSha256 -Path $statePath) -ne $stateHashBefore -or
        (Get-FileSha256 -Path $bookPath) -ne $bookHashBefore -or
        (Get-FileSha256 -Path ([string]$state.blocks_path)) -ne $blocksHashBefore -or
        (Get-FileSha256 -Path $cnInputPath) -ne $cnInputHashBefore) {
        throw 'The active source or state changed during patch preparation; no source patch was applied.'
    }
    if ($isBulkDraft -and (Get-FileSha256 -Path $resolvedDraftPath) -ne $approvedDraftHash) {
        throw 'The approved bulk translation draft changed during patch preparation; no source patch was applied.'
    }
    if ($isInternalBulk -and (Get-FileSha256 -Path $internalManifestPath) -ne $internalManifestHash) {
        throw 'The internal bulk manifest changed during patch preparation; no source patch was applied.'
    }

    $revisionDir = Join-Path (Join-Path $resolvedAlignment 'revisions') ("source-patch-$stamp")
    New-Item -ItemType Directory -Force -Path $revisionDir | Out-Null
    Copy-Item -LiteralPath $statePath -Destination (Join-Path $revisionDir 'state.before.json')
    Copy-Item -LiteralPath $bookPath -Destination (Join-Path $revisionDir 'book.before.json')
    Copy-Item -LiteralPath ([string]$state.blocks_path) -Destination (Join-Path $revisionDir 'blocks.before.tsv')
    Copy-Item -LiteralPath $cnInputPath -Destination (Join-Path $revisionDir 'cn_input.before.txt')
    $archivedDraftPath = $null
    if ($isBulkDraft) {
        $archivedDraftPath = Join-Path $revisionDir 'approved-translation-draft.jsonl'
        Copy-Item -LiteralPath $resolvedDraftPath -Destination $archivedDraftPath
        if ((Get-FileSha256 -Path $archivedDraftPath) -ne $approvedDraftHash) {
            throw 'The archived bulk translation draft hash does not match the approved artifact.'
        }
        if ($isInternalBulk) {
            Copy-Item -LiteralPath $internalManifestPath -Destination ($archivedDraftPath + '.manifest.json')
            if ((Get-FileSha256 -Path ($archivedDraftPath + '.manifest.json')) -ne $internalManifestHash) {
                throw 'Archived internal bulk manifest hash mismatch.'
            }
        }
    }

    $invalidatedFiles = New-Object System.Collections.Generic.List[string]
    $activeArtifactPaths = @((Get-CurrentAlignmentArtifactNames) | ForEach-Object { Join-Path $resolvedAlignment $_ })
    foreach ($path in @($activeArtifactPaths + (Join-Path $resolvedAlignment 'BLOCKED.md'))) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { $invalidatedFiles.Add($path) | Out-Null }
    }
    if ($currentJobId) {
        foreach ($directoryName in @('jobs', 'results', 'validated')) {
            $directory = Join-Path $resolvedAlignment $directoryName
            foreach ($file in @(Get-ChildItem -LiteralPath $directory -File -Filter ($currentJobId + '*') -ErrorAction SilentlyContinue)) {
                if (-not $invalidatedFiles.Contains($file.FullName)) { $invalidatedFiles.Add($file.FullName) | Out-Null }
            }
        }
    }
    $invalidatedDir = Join-Path $revisionDir 'invalidated_current_job'
    foreach ($path in $invalidatedFiles) {
        New-Item -ItemType Directory -Force -Path $invalidatedDir | Out-Null
        Copy-Item -LiteralPath $path -Destination (Join-Path $invalidatedDir ([IO.Path]::GetFileName($path)))
    }

    $knownOutputFiles = New-Object System.Collections.Generic.List[string]
    foreach ($directory in @((Join-Path $resolvedAlignment 'merged'), (Join-Path $resolvedAlignment 'output'), [string]$book.final_output_dir)) {
        foreach ($name in @('alignment.jsonl', 'merge-report.json', 'aligned.tsv', 'aligned_pairs.txt', 'aligned_cn.txt')) {
            $path = Join-Path $directory $name
            if ((Test-Path -LiteralPath $path -PathType Leaf) -and -not $knownOutputFiles.Contains($path)) {
                $knownOutputFiles.Add($path) | Out-Null
            }
        }
    }
    foreach ($name in @(Get-AlignmentFinalArtifactNames -Book $book -OutputDir ([string]$book.final_output_dir))) {
        $path = Join-Path ([string]$book.final_output_dir) $name
        if ((Test-Path -LiteralPath $path -PathType Leaf) -and -not $knownOutputFiles.Contains($path)) {
            $knownOutputFiles.Add($path) | Out-Null
        }
    }
    $staleOutputDir = Join-Path $revisionDir 'stale_outputs'
    foreach ($path in $knownOutputFiles) {
        New-Item -ItemType Directory -Force -Path $staleOutputDir | Out-Null
        $archiveName = '{0}-{1}' -f ([IO.Path]::GetFileName((Split-Path -Parent $path))), ([IO.Path]::GetFileName($path))
        Copy-Item -LiteralPath $path -Destination (Join-Path $staleOutputDir $archiveName)
    }

    $translationHashes = @(
        foreach ($translationText in $translationTexts) {
            $translationBytes = [Text.Encoding]::UTF8.GetBytes($translationText)
            ([BitConverter]::ToString((New-Object Security.Cryptography.SHA256Managed).ComputeHash($translationBytes)) -replace '-', '').ToLowerInvariant()
        }
    )
    $revisionRecord = [ordered]@{
        applied_at = (Get-Date).ToString('o')
        action = 'cn_source_patch'
        patch_origin = $patchOrigin
        patch_mode = $(if ($isTextCorrection) { 'user_approved_cn_text_correction' } elseif ($isMultiGap) { 'multi_gap_transaction' } elseif ($isInternalBulk) { 'internal_bulk_translation_draft' } elseif ($isBulkDraft) { 'bulk_translation_draft' } elseif ($isInternalSplit) { 'internal_paragraph_split' } else { 'direct_translation' })
        for_jp_id = $patchJpIds[0]
        for_jp_end_id = $patchJpIds[-1]
        for_jp_count = $patchCount
        affected_cn_index = $targetCnIndex
        inserted_cn_index = $insertedCnIndex
        inserted_cn_count = $(if ($isTextCorrection) { 0 } else { $patchCount })
        cn_paragraph_delta = $cnParagraphDelta
        inserted_before_cn_id = $(if ($isInternalSplit) { $null } else { $BeforeCnId })
        approval_reference = $ApprovalReference.Trim()
        reason = $Reason.Trim()
        revision_dir = $revisionDir
        previous_cn_input_sha256 = $cnInputHashBefore
        current_cn_input_sha256 = $cnInputHashAfter
        previous_blocks_sha256 = $blocksHashBefore
        current_blocks_sha256 = $blocksHashAfter
    }
    if ($isBulkDraft) {
        $revisionRecord['approved_draft_source_path'] = $resolvedDraftPath
        $revisionRecord['approved_draft_archive_path'] = $archivedDraftPath
        $revisionRecord['approved_draft_sha256'] = $approvedDraftHash
    } else {
        $revisionRecord['for_jp_ids'] = @($patchJpIds)
        if ($isTextCorrection) {
            $revisionRecord['corrected_cn_count'] = 1
            $revisionRecord['corrected_cn_id'] = $CorrectionCnId
            $revisionRecord['expected_cn_text_sha256'] = Get-StringSha256 -Text $ExpectedCnText
            $revisionRecord['corrected_cn_text_sha256'] = Get-StringSha256 -Text $translationTexts[0]
        } else {
            $revisionRecord['translation_sha256'] = $translationHashes[0]
            $revisionRecord['translation_sha256s'] = @($translationHashes)
        }
        if ($isMultiGap) {
            $revisionRecord['patch_groups'] = @(
                foreach ($target in $multiGapTargets) {
                    [ordered]@{
                        for_jp_ids = @($target.for_jp_ids)
                        before_cn_id = [string]$target.before_cn_id
                        affected_cn_index = [int]$target.cn_index
                        inserted_cn_index = [int]$target.cn_index
                        inserted_cn_count = @($target.translations).Count
                        translation_sha256s = @(
                            foreach ($translationText in $target.translations) { Get-StringSha256 -Text ([string]$translationText) }
                        )
                    }
                }
            )
        }
        if ($isInternalSplit) {
            $revisionRecord['split_cn_id'] = $SplitCnId
            $revisionRecord['split_original_sha256'] = Get-StringSha256 -Text $originalSplitText
            $revisionRecord['split_prefix_sha256'] = Get-StringSha256 -Text $ExpectedCnPrefix
            $revisionRecord['split_suffix_sha256'] = Get-StringSha256 -Text $ExpectedCnSuffix
        }
    }
    if ($isInternalBulk) {
        $revisionRecord['split_cn_id'] = $SplitCnId
        $revisionRecord['translation_sha256s'] = @($translationHashes)
        $revisionRecord['split_original_sha256'] = Get-StringSha256 -Text $originalSplitText
        $revisionRecord['split_prefix_sha256'] = Get-StringSha256 -Text $ExpectedCnPrefix
        $revisionRecord['split_suffix_sha256'] = Get-StringSha256 -Text $ExpectedCnSuffix
        $revisionRecord['draft_manifest_sha256'] = $internalManifestHash
        $revisionRecord['draft_manifest_archive_path'] = $archivedDraftPath + '.manifest.json'
        $revisionRecord['jp_fragments'] = @(
            foreach ($draftRow in $draftRecords) {
                [ordered]@{
                    jp_id = [string]$draftRow.jp_id
                    preserved_jp_prefix_characters = ([string]$draftRow.expected_jp_prefix).Length
                    preserved_jp_prefix_sha256 = Get-StringSha256 -Text ([string]$draftRow.expected_jp_prefix)
                    missing_jp_characters = ([string]$draftRow.jp_excerpt).Length
                    missing_jp_sha256 = Get-StringSha256 -Text ([string]$draftRow.jp_excerpt)
                }
            }
        )
    }
    $manifest = [ordered]@{
        schema_version = 1
        run_id = [string]$state.run_id
        created_at = (Get-Date).ToString('o')
        patch_tool_sha256 = Get-FileSha256 -Path $MyInvocation.MyCommand.Path
        source_revision = $revisionRecord
        preserved_jp_cursor = [int]$state.jp_next_index
        preserved_cn_cursor = [int]$state.cn_next_index
        preserved_committed_batches = @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' -ErrorAction SilentlyContinue).Count
        invalidated_current_job_id = $currentJobId
        invalidated_files = @($invalidatedFiles | ForEach-Object { [IO.Path]::GetFileName($_) })
    }
    $manifestPath = Join-Path $revisionDir 'source-patch.json'
    Write-JsonAtomic -Path $manifestPath -Value $manifest

    $state.blocks_sha256 = $blocksHashAfter
    $state.cn_end_index = [int]$state.cn_end_index + $cnParagraphDelta
    $state.current_job_id = $null
    $state.current_job_path = $null
    $state.completed = $false
    if (@($state.PSObject.Properties.Name) -contains 'source_revisions') {
        $state.source_revisions = @(@($state.source_revisions) + $revisionRecord)
    } else {
        $state | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
    }
    $state.updated_at = (Get-Date).ToString('o')

    $book.cn_input.sha256 = $cnInputHashAfter
    $book.cn_input.paragraphs = [int]$book.cn_input.paragraphs + $cnParagraphDelta
    $book.blocks_sha256 = $blocksHashAfter
    if (@($book.PSObject.Properties.Name) -contains 'source_revisions') {
        $book.source_revisions = @(@($book.source_revisions) + $revisionRecord)
    } else {
        $book | Add-Member -MemberType NoteProperty -Name 'source_revisions' -Value @($revisionRecord)
    }

    try {
        $inputTemp = $cnInputPath + '.source-patch.tmp'
        $blocksTemp = ([string]$state.blocks_path) + '.source-patch.tmp'
        Copy-Item -LiteralPath $stagedCnPath -Destination $inputTemp -Force
        Copy-Item -LiteralPath $stagedBlocksPath -Destination $blocksTemp -Force
        Move-Item -LiteralPath $inputTemp -Destination $cnInputPath -Force
        Move-Item -LiteralPath $blocksTemp -Destination ([string]$state.blocks_path) -Force
        Write-JsonAtomic -Path $statePath -Value $state
        Write-JsonAtomic -Path $bookPath -Value $book
    } catch {
        Copy-Item -LiteralPath (Join-Path $revisionDir 'cn_input.before.txt') -Destination $cnInputPath -Force
        Copy-Item -LiteralPath (Join-Path $revisionDir 'blocks.before.tsv') -Destination ([string]$state.blocks_path) -Force
        Copy-Item -LiteralPath (Join-Path $revisionDir 'state.before.json') -Destination $statePath -Force
        Copy-Item -LiteralPath (Join-Path $revisionDir 'book.before.json') -Destination $bookPath -Force
        throw
    }

    foreach ($path in $invalidatedFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }
    foreach ($path in $knownOutputFiles) { Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue }

    $activityData = [ordered]@{
        run_id = [string]$state.run_id
        for_jp_id = $patchJpIds[0]
        for_jp_end_id = $patchJpIds[-1]
        for_jp_count = $patchCount
        patch_origin = $patchOrigin
        patch_mode = $revisionRecord.patch_mode
        affected_cn_index = $targetCnIndex
        inserted_cn_index = $insertedCnIndex
        inserted_cn_count = $(if ($isTextCorrection) { 0 } else { $patchCount })
        cn_paragraph_delta = $cnParagraphDelta
        inserted_before_cn_id = $(if ($isInternalSplit) { $null } else { $BeforeCnId })
        approval_reference = $ApprovalReference.Trim()
        reason = $Reason.Trim()
        previous_blocks_sha256 = $blocksHashBefore
        current_blocks_sha256 = $blocksHashAfter
        revision_dir = $revisionDir
        revision_manifest_sha256 = Get-FileSha256 -Path $manifestPath
        invalidated_current_job_id = $currentJobId
        jp_cursor = [int]$state.jp_next_index
        cn_cursor = [int]$state.cn_next_index
    }
    if ($isBulkDraft) {
        $activityData['approved_draft_sha256'] = $approvedDraftHash
        $activityData['approved_draft_archive_path'] = $archivedDraftPath
    } else {
        $activityData['for_jp_ids'] = @($patchJpIds)
        if ($isTextCorrection) {
            $activityData['corrected_cn_id'] = $CorrectionCnId
            $activityData['expected_cn_text_sha256'] = $revisionRecord.expected_cn_text_sha256
            $activityData['corrected_cn_text_sha256'] = $revisionRecord.corrected_cn_text_sha256
        } else {
            $activityData['translation_sha256'] = $revisionRecord.translation_sha256
            $activityData['translation_sha256s'] = @($translationHashes)
        }
        if ($isMultiGap) { $activityData['patch_groups'] = @($revisionRecord.patch_groups) }
        if ($isInternalSplit) {
            $activityData['split_cn_id'] = $SplitCnId
            $activityData['split_original_sha256'] = $revisionRecord.split_original_sha256
            $activityData['split_prefix_sha256'] = $revisionRecord.split_prefix_sha256
            $activityData['split_suffix_sha256'] = $revisionRecord.split_suffix_sha256
        }
    }
    if ($isInternalBulk) {
        foreach ($name in @('split_cn_id', 'split_original_sha256', 'split_prefix_sha256', 'split_suffix_sha256', 'draft_manifest_sha256', 'draft_manifest_archive_path', 'jp_fragments')) {
            $activityData[$name] = $revisionRecord[$name]
        }
    }
    Write-ActivityEvent -AlignmentDir $resolvedAlignment -Event 'cn_source_patched' -Data $activityData
    Write-ProgressSnapshot -AlignmentDir $resolvedAlignment -Status 'source_patched' `
        -Message ("Approved CN source patch inserted $patchCount paragraph(s); create a replacement job from the unchanged cursors.")

    Write-Host ("Applied CN source patch: {0}" -f $revisionDir)
    Write-Host ("Preserved cursors: JP {0}; CN {1}." -f $state.jp_next_index, $state.cn_next_index)
    Write-Host 'The previous current job was invalidated. Run make_alignment_job.ps1 to create its replacement.'
}
finally {
    if (Test-Path -LiteralPath $stageDir -PathType Container) {
        Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
