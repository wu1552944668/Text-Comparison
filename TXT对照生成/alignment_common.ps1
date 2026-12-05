Set-StrictMode -Version Latest

function Resolve-AlignmentPath {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptDir,
        [Parameter(Mandatory = $true)][string]$Path
    )
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $ScriptDir $Path))
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text
    )
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Write-JsonAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)]$Value
    )
    $parent = Split-Path -Parent $Path
    if ($parent) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
    $tempPath = Join-Path $parent ('.{0}.{1}.tmp' -f ([System.IO.Path]::GetFileName($Path)), $PID)
    $json = $Value | ConvertTo-Json -Depth 20
    Write-Utf8NoBom -Path $tempPath -Text ($json + "`r`n")
    Move-Item -LiteralPath $tempPath -Destination $Path -Force
}

function Read-JsonFile {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Missing JSON file: $Path" }
    return (Get-Content -Raw -LiteralPath $Path -Encoding UTF8 | ConvertFrom-Json)
}

function Get-FileSha256 {
    param([Parameter(Mandatory = $true)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][AllowEmptyString()][string]$Text)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Text)
        return ([BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', '').ToLowerInvariant()
    } finally { $sha.Dispose() }
}

function Get-FileSnapshot {
    param([Parameter(Mandatory = $true)][string[]]$Paths)
    $snapshot = @{}
    foreach ($path in @($Paths | Select-Object -Unique)) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required file is missing: $path" }
        $snapshot[[IO.Path]::GetFullPath($path)] = Get-FileSha256 -Path $path
    }
    return $snapshot
}

function Assert-FileSnapshot {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Snapshot,
        [string]$Context = 'preparation'
    )
    foreach ($path in $Snapshot.Keys) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
            (Get-FileSha256 -Path $path) -ne [string]$Snapshot[$path]) {
            throw "A formal file changed during ${Context}: $path"
        }
    }
}

function Get-MappingRecords {
    param([Parameter(Mandatory = $true)][string]$BatchesDir)
    $records = New-Object System.Collections.Generic.List[object]
    foreach ($file in @(Get-ChildItem -LiteralPath $BatchesDir -File -Filter '*.mapping.jsonl' -ErrorAction SilentlyContinue)) {
        foreach ($record in @(Get-JsonlRecords -Path $file.FullName)) { $records.Add($record) | Out-Null }
    }
    return @($records | ForEach-Object { $_ })
}

function Get-AlignmentExportLayout {
    param(
        [Parameter(Mandatory = $true)][string]$AlignmentDir,
        [string]$OutputDir = ''
    )
    $parent = Split-Path -Parent ([IO.Path]::GetFullPath($AlignmentDir))
    $bookPath = Join-Path $parent 'book.json'
    $book = if (Test-Path -LiteralPath $bookPath -PathType Leaf) { Read-JsonFile -Path $bookPath } else { $null }
    $bookRoot = if ((Split-Path -Leaf $parent) -eq 'tmp') { Split-Path -Parent $parent } else { $parent }
    $bookId = if ($null -ne $book) { [string]$book.book_id } else { Split-Path -Leaf $bookRoot }
    if ($bookId -notmatch '^[\p{L}\p{N}][\p{L}\p{N}._-]{0,79}$') { throw "Invalid export project name: $bookId" }
    $root = if (-not [string]::IsNullOrWhiteSpace($OutputDir)) { [IO.Path]::GetFullPath($OutputDir) }
        elseif ($null -ne $book) { [IO.Path]::GetFullPath([string]$book.final_output_dir) }
        else { Join-Path $AlignmentDir 'output' }
    $processDir = Join-Path $root 'tmp\export'
    return [pscustomobject]@{
        OutputDir = $root
        ProcessDir = $processDir
        PairsPath = Join-Path $root ($bookId + '_aligned.txt')
        TsvPath = Join-Path $processDir 'aligned.tsv'
        CnPath = Join-Path $processDir 'aligned_cn.txt'
        ReportPath = Join-Path $processDir 'merge-report.json'
    }
}

function Get-AlignmentFinalArtifactNames {
    param(
        [Parameter(Mandatory = $true)]$Book,
        [Parameter(Mandatory = $true)][string]$OutputDir
    )
    # Maintenance must also be able to archive exports made before this layout.
    $pairsName = [string]$Book.book_id + '_aligned.txt'
    if (-not (Test-Path -LiteralPath (Join-Path $OutputDir $pairsName) -PathType Leaf) -and
        (Test-Path -LiteralPath (Join-Path $OutputDir 'aligned_pairs.txt') -PathType Leaf)) {
        $names = @('aligned.tsv', 'aligned_pairs.txt', 'merge-report.json')
        if (Test-Path -LiteralPath (Join-Path $OutputDir 'aligned_cn.txt') -PathType Leaf) { $names += 'aligned_cn.txt' }
        return $names
    }
    return @('tmp\export\aligned.tsv', $pairsName, 'tmp\export\merge-report.json', 'tmp\export\aligned_cn.txt')
}

function Get-AlignmentExportArtifactPaths {
    param([Parameter(Mandatory = $true)][string]$AlignmentDir, [string]$OutputDir = '')
    $layout = Get-AlignmentExportLayout -AlignmentDir $AlignmentDir -OutputDir $OutputDir
    return @(@($layout.PairsPath, $layout.TsvPath, $layout.CnPath, $layout.ReportPath) +
        @('aligned_pairs.txt', 'aligned.tsv', 'aligned_cn.txt', 'merge-report.json' | ForEach-Object { Join-Path $layout.OutputDir $_ }) | Select-Object -Unique)
}

function Assert-AlignmentMergeReady {
    param([Parameter(Mandatory = $true)][string]$AlignmentDir, [Parameter(Mandatory = $true)]$State, [switch]$AllowReview)
    if (-not [bool]$State.completed -or $State.current_job_id) { throw 'Alignment is not complete; export requires completed state without a current job.' }
    if ((Get-FileSha256 -Path $State.blocks_path) -ne [string]$State.blocks_sha256 -or
        (Get-FileSha256 -Path $State.config_path) -ne [string]$State.config_sha256) { throw 'Frozen blocks or configuration changed before export.' }
    $mergedPath = Join-Path $AlignmentDir 'merged\alignment.jsonl'
    $reportPath = Join-Path $AlignmentDir 'merged\merge-report.json'
    $report = Read-JsonFile -Path $reportPath
    if (-not [bool]$report.valid -or @($report.errors).Count -gt 0 -or
        [string]$report.blocks_sha256 -ne [string]$State.blocks_sha256) { throw 'A valid merge report for the current frozen blocks is required.' }
    $mergeEvents = @(Get-JsonlRecords -Path (Join-Path $AlignmentDir 'activity.jsonl') | Where-Object {
        $_.event -in @('merge_completed', 'merge_failed') -and [string]$_.run_id -eq [string]$State.run_id
    })
    if ($mergeEvents.Count -eq 0 -or $mergeEvents[-1].event -ne 'merge_completed') { throw 'The latest merge attempt did not succeed; merge again before exporting.' }
    $event = $mergeEvents[-1]
    $mergedHash = Get-FileSha256 -Path $mergedPath
    $reportHash = Get-FileSha256 -Path $reportPath
    if ($mergedHash -ne [string]$event.merged_sha256 -or $reportHash -ne [string]$event.report_sha256) { throw 'Merged mapping or report changed after the successful merge.' }
    $records = @(Get-JsonlRecords -Path $mergedPath)
    $files = @(Get-ChildItem -LiteralPath (Join-Path $AlignmentDir 'batches') -File -Filter 'batch-*.mapping.jsonl' | Sort-Object Name)
    $batchRecords = New-Object System.Collections.Generic.List[object]
    $batchHashes = [ordered]@{}
    foreach ($file in $files) {
        $batchReportPath = Join-Path $file.DirectoryName ($file.Name -replace '\.mapping\.jsonl$', '.report.json')
        $batchReport = Read-JsonFile -Path $batchReportPath
        $hash = Get-FileSha256 -Path $file.FullName
        if ($hash -ne [string]$batchReport.mapping_sha256) { throw "Batch mapping changed after validation: $($file.Name)" }
        $batchHashes[$file.FullName] = $hash
        $batchHashes[$batchReportPath] = Get-FileSha256 -Path $batchReportPath
        foreach ($record in @(Get-JsonlRecords -Path $file.FullName)) { $batchRecords.Add($record) | Out-Null }
    }
    if ($files.Count -ne [int]$report.batches -or $records.Count -ne [int]$report.mappings -or
        $batchRecords.Count -ne $records.Count -or
        [int]$report.jp_ids -ne ([int]$State.jp_end_index - [int]$State.jp_start_index + 1) -or
        [int]$report.cn_ids -ne ([int]$State.cn_end_index - [int]$State.cn_start_index + 1)) { throw 'Merged mapping counts or coverage do not match the completed run.' }
    for ($i = 0; $i -lt $records.Count; $i++) {
        if ((Convert-RecordToJsonLine -Record $records[$i]) -cne (Convert-RecordToJsonLine -Record $batchRecords[$i])) { throw 'Merged mapping no longer matches the validated batches.' }
    }
    if (-not $AllowReview -and [int]$report.review_mappings -gt 0) { throw 'Review mappings remain; formal export is blocked.' }
    return [pscustomobject]@{ Records=$records; Report=$report; MergedPath=$mergedPath; ReportPath=$reportPath; MergedHash=$mergedHash; ReportHash=$reportHash; BatchHashes=$batchHashes }
}

function Publish-AlignmentExportFiles {
    param([Parameter(Mandatory = $true)][string]$OutputDir,
        [Parameter(Mandatory = $true)][object[]]$Files,
        [string[]]$RetirePaths = @())
    $root = [IO.Path]::GetFullPath($OutputDir)
    $prefix = $root.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $history = Join-Path $root ('tmp\export\history\' + (Get-Date).ToString('yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N'))
    $targets = @(@($Files | ForEach-Object { [IO.Path]::GetFullPath([string]$_.target) }) + $RetirePaths | Select-Object -Unique)
    $snapshot = New-Object System.Collections.Generic.List[object]
    foreach ($path in $targets) {
        if (-not ([IO.Path]::GetFullPath($path)).StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw "Export target is outside the delivery directory: $path" }
        if (Test-Path -LiteralPath $path -PathType Container) { throw "Export target is a directory: $path" }
        $exists = Test-Path -LiteralPath $path -PathType Leaf
        $relative = [IO.Path]::GetRelativePath($root, $path)
        $snapshot.Add([pscustomobject]@{ path=$path; existed=$exists; sha256=if ($exists) { Get-FileSha256 -Path $path } else { $null }; backup=Join-Path $history ('before\' + $relative) }) | Out-Null
    }
    New-Item -ItemType Directory -Force -Path $history | Out-Null
    foreach ($item in $snapshot) {
        if ($item.existed) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $item.backup) | Out-Null
            Copy-Item -LiteralPath $item.path -Destination $item.backup
            if ((Get-FileSha256 -Path $item.backup) -ne $item.sha256 -or (Get-FileSha256 -Path $item.path) -ne $item.sha256) { throw 'Export backup verification failed; no delivery files were replaced.' }
        }
    }
    $manifest = [ordered]@{ action='export_publication'; phase='prepared'; files=@($snapshot.ToArray()); staged_files=@($Files); retired_paths=@($RetirePaths) }
    $manifestPath = Join-Path $history 'publication.json'
    Write-JsonAtomic -Path $manifestPath -Value $manifest
    $changed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($file in $Files) {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $file.target) | Out-Null
            $changed.Add([string]$file.target) | Out-Null
            [IO.File]::Move([string]$file.source, [string]$file.target, $true)
            if ((Get-FileSha256 -Path $file.target) -ne [string]$file.sha256) { throw 'Published export hash mismatch.' }
        }
        foreach ($path in $RetirePaths) {
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                $changed.Add($path) | Out-Null
                Remove-Item -LiteralPath $path -Force
            }
        }
        $manifest.phase = 'published'
        Write-JsonAtomic -Path $manifestPath -Value $manifest
    } catch {
        $failure = $_
        $rollbackErrors = New-Object System.Collections.Generic.List[string]
        foreach ($item in $snapshot) {
            if (-not $changed.Contains([string]$item.path)) { continue }
            try {
                if ($item.existed) {
                    if ((Test-Path -LiteralPath $item.path -PathType Leaf) -and (Get-FileSha256 -Path $item.path) -eq $item.sha256) { continue }
                    Copy-Item -LiteralPath $item.backup -Destination $item.path -Force
                    if ((Get-FileSha256 -Path $item.path) -ne $item.sha256) { throw 'Rollback hash mismatch.' }
                } elseif (Test-Path -LiteralPath $item.path -PathType Leaf) { Remove-Item -LiteralPath $item.path -Force }
            } catch { $rollbackErrors.Add($_.Exception.Message) | Out-Null }
        }
        $manifest.phase = if ($rollbackErrors.Count) { 'rollback_required' } else { 'rolled_back' }
        $manifest['error'] = $failure.Exception.Message
        $manifest['rollback_errors'] = @($rollbackErrors.ToArray())
        Write-JsonAtomic -Path $manifestPath -Value $manifest
        if ($rollbackErrors.Count) { throw "Export publication failed; recovery backups are preserved at $history. $($rollbackErrors -join '; ')" }
        throw $failure
    }
    return $manifestPath
}

function Assert-BookEpubEvidencePath {
    param(
        [Parameter(Mandatory = $true)][string]$EpubPath,
        [Parameter(Mandatory = $true)][string]$OutputDir
    )
    $root = [IO.Path]::GetFullPath($OutputDir)
    $path = [IO.Path]::GetFullPath($EpubPath)
    if ((Split-Path -Parent $path) -eq $root) { return }
    if ((Split-Path -Parent $path) -ne (Join-Path $root 'tmp\source')) {
        throw 'EPUB evidence must be an original book copy or a registered AZW3 conversion under tmp\source.'
    }
    $registration = Read-JsonFile -Path ($path + '.azw3-conversion.json')
    $source = [IO.Path]::GetFullPath([string]$registration.source_path)
    if ([int]$registration.schema_version -ne 1 -or [string]$registration.conversion -cne 'azw3_to_epub' -or
        (Split-Path -Parent $source) -ne $root -or [IO.Path]::GetExtension($source) -ine '.azw3' -or
        [IO.Path]::GetFullPath([string]$registration.output_path) -ne $path -or
        (Get-FileSha256 -Path $source) -ne [string]$registration.source_sha256 -or
        (Get-FileSha256 -Path $path) -ne [string]$registration.output_sha256) {
        throw 'The registered EPUB evidence does not match its original book AZW3 source.'
    }
}

function Get-CurrentAlignmentArtifactNames {
    return @(
        'current_job.json',
        'current_result_plan.jsonl',
        'current_result_plan.expansion.json',
        'current_result.jsonl',
        'current_candidate_draft.json',
        'current_candidate_result.jsonl',
        'current_semantic_review.jsonl',
        'current_semantic_boundary.json',
        'current_semantic_approval.json'
        'current_plan_suggestion.jsonl',
        'current_alignment_workspace.json'
    )
}

function Get-AlignmentToolchainManifest {
    param([Parameter(Mandatory = $true)][string]$ScriptDir)
    $names = @(
        'alignment_common.ps1',
        'convert_azw3_to_epub.ps1',
        'new_cn_translation_draft.ps1',
        'new_jp_image_transcription_draft.ps1',
        'new_jp_inline_image_replacement_draft.ps1',
        'apply_cn_source_patch.ps1',
        'recover_cn_source_revision.ps1',
        'reorder_cn_source_revision.ps1',
        'recover_jp_source_revision.ps1',
        'recover_jp_inline_source_revision.ps1',
        'approve_body_omission.ps1',
        'make_alignment_job.ps1',
        'new_alignment_result_plan.ps1',
        'expand_alignment_result_plan.ps1',
        'review_alignment_job.ps1',
        'commit_alignment_job.ps1',
        'reopen_alignment_from_job.ps1',
        'merge_alignment_batches.ps1',
        'export_aligned_txt.ps1'
    )
    return @($names | ForEach-Object {
        $path = Join-Path $ScriptDir $_
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing toolchain file: $path" }
        [ordered]@{
            name = $_
            path = [System.IO.Path]::GetFullPath($path)
            sha256 = Get-FileSha256 -Path $path
        }
    })
}

function Assert-AlignmentToolchainUnchanged {
    param([Parameter(Mandatory = $true)]$State)
    if (@($State.PSObject.Properties.Name) -notcontains 'toolchain' -or $null -eq $State.toolchain) {
        return
    }
    foreach ($entry in @($State.toolchain)) {
        if (-not (Test-Path -LiteralPath $entry.path -PathType Leaf)) {
            throw "Alignment toolchain file is missing: $($entry.path)"
        }
        $actual = Get-FileSha256 -Path $entry.path
        if ($actual -ne [string]$entry.sha256) {
            throw "Alignment toolchain changed after initialization: $($entry.name). Preserve the run and report the mismatch."
        }
    }
}

function Get-BlocksData {
    param([Parameter(Mandatory = $true)][string]$BlocksPath)
    if (-not (Test-Path -LiteralPath $BlocksPath -PathType Leaf)) { throw "Missing blocks file: $BlocksPath" }

    $lines = [System.IO.File]::ReadAllLines($BlocksPath, [System.Text.Encoding]::UTF8)
    if ($lines.Length -le 1) { throw "No block rows found in: $BlocksPath" }

    $rows = New-Object System.Collections.Generic.List[object]
    for ($i = 1; $i -lt $lines.Length; $i++) {
        $line = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $parts = $line.Split("`t", 6)
        if ($parts.Length -lt 6) { throw "Malformed blocks.tsv row at line $($i + 1): $line" }
        $content = $parts[5]
        if ($content.Length -ge 2 -and $content.StartsWith('"') -and $content.EndsWith('"')) {
            $content = $content.Substring(1, $content.Length - 2)
        }
        $rows.Add([pscustomobject]@{
            ID = $parts[0]
            Lang = $parts[1]
            Source = $parts[2]
            Index = [int]$parts[3]
            Kind = $parts[4]
            Content = $content
        }) | Out-Null
    }
    if ($rows.Count -eq 0) { throw "No block rows found in: $BlocksPath" }

    $byId = @{}
    $byLangIndex = @{
        JP = @{}
        CN = @{}
    }
    foreach ($row in $rows) {
        if ([string]::IsNullOrWhiteSpace($row.ID)) { throw "A block row has an empty ID." }
        if ($byId.ContainsKey($row.ID)) { throw "Duplicate block ID: $($row.ID)" }
        if ($row.Lang -notin @('JP', 'CN')) { continue }
        $row.Index = [int]$row.Index
        if ($byLangIndex[$row.Lang].ContainsKey([int]$row.Index)) {
            throw "Duplicate $($row.Lang) block index: $($row.Index)"
        }
        $byId[$row.ID] = $row
        $byLangIndex[$row.Lang][[int]$row.Index] = $row
    }

    $jp = @($rows | Where-Object { $_.Lang -eq 'JP' } | Sort-Object { [int]$_.Index })
    $cn = @($rows | Where-Object { $_.Lang -eq 'CN' } | Sort-Object { [int]$_.Index })
    if ($jp.Count -eq 0 -or $cn.Count -eq 0) { throw "blocks.tsv must contain both JP and CN rows." }

    foreach ($side in @(@('JP', $jp), @('CN', $cn))) {
        $expected = 1
        foreach ($row in $side[1]) {
            if ([int]$row.Index -ne $expected) {
                throw "$($side[0]) indices must be contiguous from 1. Expected $expected, found $($row.Index)."
            }
            $expected++
        }
    }

    return [pscustomobject]@{
        Rows = $rows.ToArray()
        JP = $jp
        CN = $cn
        ById = $byId
        ByLangIndex = $byLangIndex
    }
}

function Select-LimitedRows {
    param(
        [Parameter(Mandatory = $true)][object[]]$Rows,
        [Parameter(Mandatory = $true)][int]$StartIndex,
        [Parameter(Mandatory = $true)][int]$EndIndex,
        [Parameter(Mandatory = $true)][int]$MaxCount,
        [Parameter(Mandatory = $true)][int]$MaxCharacters
    )
    $selected = New-Object System.Collections.Generic.List[object]
    $characters = 0
    foreach ($row in $Rows) {
        $index = [int]$row.Index
        if ($index -lt $StartIndex -or $index -gt $EndIndex) { continue }
        if ($selected.Count -ge $MaxCount) { break }
        $length = ([string]$row.Content).Length
        if ($selected.Count -gt 0 -and ($characters + $length) -gt $MaxCharacters) { break }
        $selected.Add($row) | Out-Null
        $characters += $length
    }
    return @($selected | ForEach-Object { $_ })
}

function Convert-BlockRowsForJob {
    param([object[]]$Rows)
    if ($null -eq $Rows) { return @() }
    return @($Rows | Where-Object { $null -ne $_ } | ForEach-Object {
        [ordered]@{
            id = $_.ID
            index = [int]$_.Index
            content = $_.Content
        }
    })
}

function Expand-BlockRange {
    param(
        [Parameter(Mandatory = $true)][hashtable]$ById,
        [Parameter(Mandatory = $true)][hashtable]$ByLangIndex,
        [AllowNull()][string]$StartId,
        [AllowNull()][string]$EndId,
        [Parameter(Mandatory = $true)][string]$ExpectedLang
    )
    $startEmpty = [string]::IsNullOrWhiteSpace($StartId)
    $endEmpty = [string]::IsNullOrWhiteSpace($EndId)
    if ($startEmpty -and $endEmpty) { return @() }
    if ($startEmpty -or $endEmpty) {
        throw "$ExpectedLang range must provide both start and end IDs."
    }
    if (-not $ById.ContainsKey($StartId)) { throw "Unknown block ID: $StartId" }
    if (-not $ById.ContainsKey($EndId)) { throw "Unknown block ID: $EndId" }
    $start = $ById[$StartId]
    $end = $ById[$EndId]
    if ($start.Lang -ne $ExpectedLang -or $end.Lang -ne $ExpectedLang) {
        throw "Range $StartId .. $EndId is not $ExpectedLang."
    }
    $startIndex = [int]$start.Index
    $endIndex = [int]$end.Index
    if ($endIndex -lt $startIndex) { throw "Reversed range: $StartId .. $EndId" }
    $source = $start.Source
    if ($end.Source -ne $source) { throw "A range cannot cross source files: $StartId .. $EndId" }
    if (-not $ByLangIndex.ContainsKey($ExpectedLang)) {
        throw "Missing block index for language: $ExpectedLang"
    }
    $rows = New-Object System.Collections.Generic.List[object]
    for ($index = $startIndex; $index -le $endIndex; $index++) {
        if (-not $ByLangIndex[$ExpectedLang].ContainsKey($index)) {
            throw "Missing $ExpectedLang block index inside range: $index"
        }
        $row = $ByLangIndex[$ExpectedLang][$index]
        if ($row.Source -ne $source) {
            throw "A range cannot cross source files: $StartId .. $EndId"
        }
        $rows.Add($row) | Out-Null
    }
    return @($rows | ForEach-Object { $_ })
}

function Get-JsonlRecords {
    param([Parameter(Mandatory = $true)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Missing JSONL file: $Path" }
    $records = New-Object System.Collections.Generic.List[object]
    $lineNumber = 0
    foreach ($line in [System.IO.File]::ReadAllLines($Path, [System.Text.Encoding]::UTF8)) {
        $lineNumber++
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        if ($line.Trim().StartsWith('```')) { throw "Code fences are not allowed in JSONL (line $lineNumber)." }
        try { $record = $line | ConvertFrom-Json }
        catch { throw "Invalid JSON on line $lineNumber`: $($_.Exception.Message)" }
        $records.Add($record) | Out-Null
    }
    if ($records.Count -eq 0) { throw "No JSONL records found in: $Path" }
    return @($records | ForEach-Object { $_ })
}

function Convert-RecordToJsonLine {
    param([Parameter(Mandatory = $true)]$Record)
    return ($Record | ConvertTo-Json -Depth 10 -Compress)
}

function Write-ActivityEvent {
    param(
        [Parameter(Mandatory = $true)][string]$AlignmentDir,
        [Parameter(Mandatory = $true)][string]$Event,
        $Data = $null
    )
    New-Item -ItemType Directory -Force -Path $AlignmentDir | Out-Null
    $record = [ordered]@{
        timestamp = (Get-Date).ToString('o')
        event = $Event
    }
    if ($null -ne $Data) {
        if ($Data -is [System.Collections.IDictionary]) {
            foreach ($key in $Data.Keys) { $record[[string]$key] = $Data[$key] }
        } else {
            foreach ($property in $Data.PSObject.Properties) { $record[$property.Name] = $property.Value }
        }
    }
    $activityPath = Join-Path $AlignmentDir 'activity.jsonl'
    $writer = New-Object System.IO.StreamWriter($activityPath, $true, (New-Object System.Text.UTF8Encoding($false)))
    try { $writer.WriteLine((Convert-RecordToJsonLine -Record $record)) }
    finally { $writer.Dispose() }
}

function Get-StateRunId {
    param([Parameter(Mandatory = $true)]$State)
    if (@($State.PSObject.Properties.Name) -contains 'run_id' -and -not [string]::IsNullOrWhiteSpace([string]$State.run_id)) {
        return [string]$State.run_id
    }
    return 'legacy-run-without-id'
}

function New-ProgressMappingCounts {
    return [pscustomobject][ordered]@{
        total = 0
        types = [pscustomobject][ordered]@{
            '1:1' = 0; '1:N' = 0; 'N:1' = 0; 'N:M' = 0
            jp_only = 0; cn_only = 0; unresolved = 0
        }
        dispositions = [pscustomobject][ordered]@{
            keep = 0; drop_non_body = 0; omit_user_approved = 0; review = 0
        }
    }
}

function Add-ProgressMappingCounts {
    param([Parameter(Mandatory = $true)]$Total, [Parameter(Mandatory = $true)]$Add)
    $Total.total = [int]$Total.total + [int]$Add.total
    foreach ($name in @($Total.types.PSObject.Properties.Name)) {
        $Total.types.$name = [int]$Total.types.$name + [int]$Add.types.$name
    }
    foreach ($name in @($Total.dispositions.PSObject.Properties.Name)) {
        $Total.dispositions.$name = [int]$Total.dispositions.$name + [int]$Add.dispositions.$name
    }
}

function Test-ProgressMappingCounts {
    param($Counts)
    if ($null -eq $Counts) { return $false }
    try {
        [void][int]$Counts.total
        foreach ($name in @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')) {
            if ($Counts.types.PSObject.Properties.Name -notcontains $name) { return $false }
            [void][int]$Counts.types.$name
        }
        foreach ($name in @('keep', 'drop_non_body', 'omit_user_approved', 'review')) {
            if ($Counts.dispositions.PSObject.Properties.Name -notcontains $name) { return $false }
            [void][int]$Counts.dispositions.$name
        }
        return $true
    } catch { return $false }
}

function Get-ProgressFileCounts {
    param([Parameter(Mandatory = $true)][string]$Path)
    $counts = New-ProgressMappingCounts
    foreach ($record in (Get-JsonlRecords -Path $Path)) {
        $counts.total = [int]$counts.total + 1
        $type = [string]$record.type
        $disposition = [string]$record.disposition
        if ($counts.types.PSObject.Properties.Name -contains $type) {
            $counts.types.$type = [int]$counts.types.$type + 1
        }
        if ($counts.dispositions.PSObject.Properties.Name -contains $disposition) {
            $counts.dispositions.$disposition = [int]$counts.dispositions.$disposition + 1
        }
    }
    return $counts
}

function Get-ProgressMappingIndex {
    param(
        [Parameter(Mandatory = $true)][string]$AlignmentDir,
        [Parameter(Mandatory = $true)][string]$BlocksSha256
    )
    $indexPath = Join-Path $AlignmentDir 'PROGRESS_INDEX.json'
    $oldFiles = @{}
    $oldIndex = $null
    if (Test-Path -LiteralPath $indexPath -PathType Leaf) {
        try {
            $oldIndex = Read-JsonFile -Path $indexPath
            if ([int]$oldIndex.schema_version -eq 1 -and [string]$oldIndex.blocks_sha256 -eq $BlocksSha256) {
                foreach ($entry in @($oldIndex.files)) { $oldFiles[[string]$entry.name] = $entry }
            } else { $oldIndex = $null }
        } catch { $oldIndex = $null; $oldFiles = @{} }
    }

    $batchDir = Join-Path $AlignmentDir 'batches'
    $files = if (Test-Path -LiteralPath $batchDir -PathType Container) {
        @(Get-ChildItem -LiteralPath $batchDir -File -Filter 'batch-*.mapping.jsonl' -ErrorAction SilentlyContinue | Sort-Object Name)
    } else { @() }
    $entries = New-Object System.Collections.Generic.List[object]
    $counts = New-ProgressMappingCounts
    $reused = 0
    $rescanned = 0
    $invalid = 0
    foreach ($file in $files) {
        $old = if ($oldFiles.ContainsKey($file.Name)) { $oldFiles[$file.Name] } else { $null }
        $lastWriteTicks = $file.LastWriteTimeUtc.Ticks
        $oldProperties = if ($null -ne $old) { @($old.PSObject.Properties.Name) } else { @() }
        $hasOldFields = $null -ne $old -and
            $oldProperties -contains 'length' -and
            $oldProperties -contains 'last_write_utc_ticks' -and
            $oldProperties -contains 'counts'
        $sameFingerprint = $hasOldFields -and
            [int64]$old.length -eq [int64]$file.Length -and
            [int64]$old.last_write_utc_ticks -eq [int64]$lastWriteTicks -and
            (Test-ProgressMappingCounts -Counts $old.counts)
        if ($sameFingerprint) {
            $fileCounts = $old.counts
            $reused++
        } else {
            try {
                $fileCounts = Get-ProgressFileCounts -Path $file.FullName
            } catch {
                $fileCounts = New-ProgressMappingCounts
                $invalid++
            }
            $rescanned++
        }
        Add-ProgressMappingCounts -Total $counts -Add $fileCounts
        $entry = [ordered]@{
            name = $file.Name
            length = [int64]$file.Length
            last_write_utc_ticks = [int64]$lastWriteTicks
            sha256 = if ($sameFingerprint -and $old.PSObject.Properties.Name -contains 'sha256') { [string]$old.sha256 } else { Get-FileSha256 -Path $file.FullName }
            counts = $fileCounts
        }
        $entries.Add($entry) | Out-Null
    }
    $newIndex = [ordered]@{
        schema_version = 1
        blocks_sha256 = $BlocksSha256
        files = @($entries.ToArray())
        total_mappings = [int]$counts.total
        reused_files = $reused
        rescanned_files = $rescanned
        invalid_files = $invalid
        updated_at = (Get-Date).ToString('o')
    }
    Write-JsonAtomic -Path $indexPath -Value $newIndex
    return [pscustomobject]@{ Counts = $counts; Index = $newIndex }
}

function Write-ProgressSnapshot {
    param(
        [Parameter(Mandatory = $true)][string]$AlignmentDir,
        [string]$Status = '',
        [string]$Message = ''
    )
    $statePath = Join-Path $AlignmentDir 'state.json'
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return }
    $state = Read-JsonFile -Path $statePath
    $runId = Get-StateRunId -State $state
    if ([string]::IsNullOrWhiteSpace($Status)) {
        $Status = if ([bool]$state.completed) { 'alignment_complete' }
            elseif ($state.current_job_id) { 'job_in_progress' }
            else { 'ready_for_next_job' }
    }

    $mappingIndex = Get-ProgressMappingIndex -AlignmentDir $AlignmentDir -BlocksSha256 ([string]$state.blocks_sha256)
    $mappingCounts = $mappingIndex.Counts

    $jpTotal = [int]$state.jp_end_index - [int]$state.jp_start_index + 1
    $cnTotal = [int]$state.cn_end_index - [int]$state.cn_start_index + 1
    $jpDone = [Math]::Max(0, [Math]::Min($jpTotal, [int]$state.jp_next_index - [int]$state.jp_start_index))
    $cnDone = [Math]::Max(0, [Math]::Min($cnTotal, [int]$state.cn_next_index - [int]$state.cn_start_index))
    $typeNames = @('1:1', '1:N', 'N:1', 'N:M', 'jp_only', 'cn_only', 'unresolved')
    $typeLines = New-Object System.Collections.Generic.List[string]
    foreach ($typeName in $typeNames) {
        $count = [int]$mappingCounts.types.$typeName
        $typeLines.Add(("- `{0}`: {1}" -f $typeName, $count)) | Out-Null
    }
    $keepCount = [int]$mappingCounts.dispositions.keep
    $dropCount = [int]$mappingCounts.dispositions.drop_non_body
    $omitCount = [int]$mappingCounts.dispositions.omit_user_approved
    $reviewCount = [int]$mappingCounts.dispositions.review
    $activityPath = Join-Path $AlignmentDir 'activity.jsonl'
    $lastEvent = 'none'
    if (Test-Path -LiteralPath $activityPath -PathType Leaf) {
        $lastActivityLine = Get-Content -LiteralPath $activityPath -Tail 1 -Encoding UTF8
        if (-not [string]::IsNullOrWhiteSpace([string]$lastActivityLine)) {
            try {
                $last = [string]$lastActivityLine | ConvertFrom-Json
                $lastTimestamp = if ($last.timestamp -is [datetime]) { $last.timestamp.ToString('o') } else { [string]$last.timestamp }
                $lastEvent = '{0} at {1}' -f $last.event, $lastTimestamp
            } catch { $lastEvent = 'unreadable activity entry' }
        }
    }
    $safeMessage = $Message -replace "`r?`n", ' '
    $lines = @(
        '# Alignment Progress',
        '',
        ('- Updated: {0}' -f (Get-Date).ToString('o')),
        ('- Run ID: `{0}`' -f $runId),
        ('- Status: `{0}`' -f $Status),
        ('- Message: {0}' -f $(if ([string]::IsNullOrWhiteSpace($safeMessage)) { 'none' } else { $safeMessage })),
        ('- Last event: {0}' -f $lastEvent),
        ('- Current job: `{0}`' -f $(if ($state.current_job_id) { $state.current_job_id } else { 'none' })),
        '',
        '## Cursor',
        '',
        ('- JP: {0}/{1} processed; next index {2}' -f $jpDone, $jpTotal, $state.jp_next_index),
        ('- CN: {0}/{1} processed; next index {2}' -f $cnDone, $cnTotal, $state.cn_next_index),
        ('- Logical batch: {0}; jobs {1}; JP paragraphs {2}; input characters {3}' -f $state.batch_number, $state.batch_jobs, $state.batch_jp_paragraphs, $state.batch_input_characters),
        '',
        '## Mapping Types',
        ''
    ) + @($typeLines | ForEach-Object { $_ }) + @(
        '',
        '## Dispositions',
        '',
        ('- `keep`: {0}' -f $keepCount),
        ('- `drop_non_body`: {0}' -f $dropCount),
        ('- `omit_user_approved`: {0}' -f $omitCount),
        ('- `review`: {0}' -f $reviewCount),
        '',
        '## Integrity',
        '',
        ('- Blocks SHA256: `{0}`' -f $state.blocks_sha256),
        ('- Config SHA256: `{0}`' -f $state.config_sha256),
        ('- Activity log: `activity.jsonl`')
    )
    Write-Utf8NoBom -Path (Join-Path $AlignmentDir 'PROGRESS.md') -Text (($lines -join "`r`n") + "`r`n")
}
