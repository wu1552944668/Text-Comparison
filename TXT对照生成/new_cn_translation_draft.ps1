[CmdletBinding(DefaultParameterSetName = 'Boundary')]
param(
    [string]$AlignmentDir = '.\alignment',
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$JpStartId,
    [Parameter(Mandatory = $true)][ValidateNotNullOrEmpty()][string]$JpEndId,
    [Parameter(Mandatory = $true, ParameterSetName = 'Boundary')][ValidateNotNullOrEmpty()][string]$BeforeCnId,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulk')][ValidateNotNullOrEmpty()][string]$SplitCnId,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulk')][ValidateNotNullOrEmpty()][string]$ExpectedCnPrefix,
    [Parameter(Mandatory = $true, ParameterSetName = 'InternalBulk')][ValidateNotNullOrEmpty()][string]$ExpectedCnSuffix,
    [Parameter(ParameterSetName = 'InternalBulk')][string]$ExpectedJpPrefix = '',
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'
$scriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
. (Join-Path $scriptDir 'alignment_common.ps1')

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
    return ([BitConverter]::ToString(([Security.Cryptography.SHA256]::Create()).ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
}

$resolvedAlignment = Resolve-AlignmentPath -ScriptDir $scriptDir -Path $AlignmentDir
$statePath = Join-Path $resolvedAlignment 'state.json'
$state = Read-JsonFile -Path $statePath
Assert-AlignmentToolchainUnchanged -State $state
if ([bool]$state.completed) { throw 'A completed alignment does not need a translation draft.' }
if ($state.current_job_id) {
    throw "Create a bulk translation draft only when current_job_id is empty; current job: $($state.current_job_id)"
}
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

$blocks = Get-BlocksData -BlocksPath ([string]$state.blocks_path)
$isInternalBulk = $PSCmdlet.ParameterSetName -eq 'InternalBulk'
$jpRows = @(Expand-BlockRange -ById $blocks.ById -ByLangIndex $blocks.ByLangIndex `
    -StartId $JpStartId -EndId $JpEndId -ExpectedLang 'JP')
if ($jpRows.Count -lt 11 -or $jpRows.Count -gt 300) {
    throw "A bulk translation draft must cover between 11 and 300 consecutive JP paragraphs; found $($jpRows.Count)."
}
if ([int]$jpRows[0].Index -lt [int]$state.jp_next_index) {
    throw 'Every draft JP paragraph must be uncommitted.'
}
if (-not $isInternalBulk -and [int]$jpRows[0].Index -ne [int]$state.jp_next_index) {
    throw "JpStartId must be the next uncommitted JP paragraph; start=$($jpRows[0].Index), next=$($state.jp_next_index)."
}
if ([int]$jpRows[-1].Index -gt [int]$state.jp_end_index) {
    throw 'JpEndId is outside the active JP range.'
}
$targetCnId = if ($isInternalBulk) { $SplitCnId } else { $BeforeCnId }
if (-not $blocks.ById.ContainsKey($targetCnId) -or [string]$blocks.ById[$targetCnId].Lang -ne 'CN') {
    throw "Requested boundary is not a CN block in the frozen source: $targetCnId"
}
$beforeCnIndex = [int]$blocks.ById[$targetCnId].Index
if ($beforeCnIndex -lt [int]$state.cn_next_index -or $beforeCnIndex -gt [int]$state.cn_end_index) {
    throw 'The draft CN boundary must be uncommitted and inside the active range.'
}
if (-not $isInternalBulk -and $beforeCnIndex -ne [int]$state.cn_next_index) {
    throw "BeforeCnId must be the next uncommitted CN paragraph; index=$beforeCnIndex, next=$($state.cn_next_index)."
}
if ($isInternalBulk) {
    foreach ($part in @($ExpectedCnPrefix, $ExpectedCnSuffix)) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -cne $part.Trim() -or $part -match "[`r`n`t]") {
            throw 'Expected CN fragments must be non-empty, single-line exact fragments without edge whitespace.'
        }
    }
    if (($ExpectedCnPrefix + $ExpectedCnSuffix) -cne [string]$blocks.ById[$SplitCnId].Content) {
        throw 'ExpectedCnPrefix + ExpectedCnSuffix must exactly reproduce the frozen SplitCnId content.'
    }
    $firstJpText = [string]$jpRows[0].Content
    if ($ExpectedJpPrefix -match "[`r`n`t]" -or
        -not $firstJpText.StartsWith($ExpectedJpPrefix, [StringComparison]::Ordinal) -or
        $ExpectedJpPrefix.Length -ge $firstJpText.Length) {
        throw 'ExpectedJpPrefix must be an exact leading fragment that leaves non-empty missing JP text.'
    }
}

$draftRoot = [IO.Path]::GetFullPath((Join-Path ([string]$book.final_output_dir) 'tmp\bulk-translation'))
if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $startIndex = [int]$jpRows[0].Index
    $endIndex = [int]$jpRows[-1].Index
    $namePrefix = if ($isInternalBulk) { 'cn-internal-translation-draft' } else { 'cn-translation-draft' }
    $OutputPath = Join-Path $draftRoot ('{0}-jp-{1:0000}-{2:0000}.jsonl' -f $namePrefix, $startIndex, $endIndex)
}
$resolvedOutput = [IO.Path]::GetFullPath($OutputPath)
$draftPrefix = $draftRoot.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
if (-not $resolvedOutput.StartsWith($draftPrefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "OutputPath must be inside the book draft directory: $draftRoot"
}
if ([IO.Path]::GetExtension($resolvedOutput) -ine '.jsonl') { throw 'OutputPath must use the .jsonl extension.' }
if (Test-Path -LiteralPath $resolvedOutput) {
    throw "Translation draft already exists and will not be overwritten: $resolvedOutput"
}
$manifestPath = $resolvedOutput + '.manifest.json'
if ($isInternalBulk -and (Test-Path -LiteralPath $manifestPath)) {
    throw "Internal draft manifest already exists and will not be overwritten: $manifestPath"
}

$records = @(
    foreach ($row in $jpRows) {
        [ordered]@{
            schema_version = 1
            book_id = [string]$book.book_id
            run_id = [string]$state.run_id
            blocks_sha256 = [string]$state.blocks_sha256
            insert_before_cn_id = $BeforeCnId
            jp_id = [string]$row.ID
            jp_index = [int]$row.Index
            jp_sha256 = Get-StringSha256 -Text ([string]$row.Content)
            jp_text = [string]$row.Content
            cn_translation = ''
            translation_origin = 'AI_DRAFT'
        }
    }
)
if ($isInternalBulk) {
    $metadata = @(
        for ($i = 0; $i -lt $jpRows.Count; $i++) {
            $row = $jpRows[$i]
            $prefix = if ($i -eq 0) { $ExpectedJpPrefix } else { '' }
            [ordered]@{
                schema_version = 2
                book_id = [string]$book.book_id
                run_id = [string]$state.run_id
                blocks_sha256 = [string]$state.blocks_sha256
                patch_mode = 'internal_bulk_translation_draft'
                split_cn_id = $SplitCnId
                jp_id = [string]$row.ID
                jp_index = [int]$row.Index
                jp_sha256 = Get-StringSha256 -Text ([string]$row.Content)
                jp_text = [string]$row.Content
                expected_jp_prefix = $prefix
                jp_excerpt = ([string]$row.Content).Substring($prefix.Length)
                translation_origin = 'AI_DRAFT'
            }
        }
    )
    $manifest = [ordered]@{
        schema_version = 1
        patch_mode = 'internal_bulk_translation_draft'
        book_id = [string]$book.book_id
        run_id = [string]$state.run_id
        blocks_sha256 = [string]$state.blocks_sha256
        draft_path = $resolvedOutput
        generator_sha256 = Get-FileSha256 -Path $MyInvocation.MyCommand.Path
        split_cn_id = $SplitCnId
        split_cn_index = $beforeCnIndex
        original_cn_text = [string]$blocks.ById[$SplitCnId].Content
        original_cn_sha256 = Get-StringSha256 -Text ([string]$blocks.ById[$SplitCnId].Content)
        expected_cn_prefix = $ExpectedCnPrefix
        expected_cn_suffix = $ExpectedCnSuffix
        context_before_jp = @($blocks.JP | Where-Object {
            [int]$_.Index -ge ([int]$jpRows[0].Index - 2) -and [int]$_.Index -lt [int]$jpRows[0].Index
        } | ForEach-Object { [ordered]@{jp_id=[string]$_.ID; jp_text=[string]$_.Content} })
        context_after_jp = @($blocks.JP | Where-Object {
            [int]$_.Index -gt [int]$jpRows[-1].Index -and [int]$_.Index -le ([int]$jpRows[-1].Index + 2)
        } | ForEach-Object { [ordered]@{jp_id=[string]$_.ID; jp_text=[string]$_.Content} })
        records = $metadata
    }
    Write-JsonAtomic -Path $manifestPath -Value $manifest
    $manifestHash = Get-FileSha256 -Path $manifestPath
    $records = @(
        foreach ($item in $metadata) {
            $record = [ordered]@{}
            foreach ($key in $item.Keys) { $record[$key] = $item[$key] }
            $record['manifest_sha256'] = $manifestHash
            $record['cn_translation'] = ''
            $record
        }
    )
    Write-Host ("Internal split manifest: {0}; insert {1} paragraphs between exact preserved CN fragments." -f $manifestPath, $records.Count)
    Write-Host 'Translate jp_excerpt only; jp_text provides the complete frozen paragraph as context. The first excerpt may start inside a JP paragraph.'
}
$jsonLines = @($records | ForEach-Object { Convert-RecordToJsonLine -Record $_ })
Write-Utf8NoBom -Path $resolvedOutput -Text (($jsonLines -join "`r`n") + "`r`n")

Write-Host ("Created bilingual translation draft: {0}" -f $resolvedOutput)
Write-Host ("JP range: {0} .. {1}; paragraphs: {2}; insert before: {3}." -f `
    $JpStartId, $JpEndId, $jpRows.Count, $targetCnId)
Write-Host ("Draft SHA256: {0}" -f (Get-FileSha256 -Path $resolvedOutput))
Write-Host 'Fill only cn_translation. Do not change JP text, IDs, indices, hashes, run metadata, or translation_origin.'
