# 图片正文恢复与日文来源受控修订手册

> 本文档为低频异常专题手册，日常对齐无需预读；仅在遇到“原 EPUB 图片承载正文但冻结 TXT 缺失”、“行内图片字符校正/补字”或“原 EPUB 可读正文与冻结日文段落不一致”时按需读取。

---

## 1. 日文 EPUB 图片承载正文但 TXT 缺失

不要对整本 EPUB 启用自动 OCR。只有当前窗口确认少量日文图片本身承载 `book.json` 范围内的小说正文、冻结日文 TXT 确实未收录，并且冻结中文来源存在对应译文时，才使用本分支。普通插图、装饰图、漫画页、范围不明内容或没有对应中文译文的图片维持原样。单次只允许一个连续插入点、1～20 张图片、最多 300 个日文物理段，以及最多 300 段连续中文译文证据；不满足时写 `BLOCKED.md` 并停止。

日文正式来源只有 AZW3 时，使用 `convert_azw3_to_epub.ps1 -Azw3Path <原书> -OutputEpubPath <output\book-id\tmp\source\转换文件.epub>`，将转换 EPUB 和登记放入书籍 `tmp\source`。脚本不改写 AZW3，并生成同名 `.epub.azw3-conversion.json`，记录原文件、转换结果、Calibre 和脚本哈希；已有目标缺少登记或登记不匹配时拒绝覆盖。图片识读和来源恢复会再次校验该登记、原 AZW3 及 EPUB。不得使用项目 `_tmp` 中未登记的检查用 EPUB。

先只读定位：

- 日文 EPUB 必须是 `output\<book-id>` 根目录保存的原文件副本，或由同目录 AZW3 经 `convert_azw3_to_epub.ps1` 生成并登记的正式转换副本。
- `ImageEntryPaths` 必须是 EPUB 内的准确 entry 路径，并按实际阅读页序排列。
- `BeforeJpId` 是图片正文结束后第一个旧 JP ID，必须尚未提交。若缺失范围已经进入历史映射，先从最早受影响 job 受控回退。
- `CnEvidenceStartId`～`CnEvidenceEndId` 必须是尚未提交、连续且明确对应图片正文的中文译文。若有 current job，整段证据必须位于其 `cn_candidates`。中文段落只能帮助确认图片确有对应译文、覆盖范围和顺序，不能作为日文字符来源。

仅当原日文图片正文确实缺失、冻结中文来源也缺少对应译文，但用户已在当前任务逐字确认该缺口的最终中文译文时，才可走受控双侧补订分支。不得用附近的章节标题或其他不对应段落充当 CN 证据。生成识读稿时改为提供 `-BeforeCnId`、`-ConfirmedCnTranslation` 和 `-TranslationApprovalReference`，不传 CN evidence IDs；工具会把用户确认文本和 CN 插入边界哈希冻结到 manifest。完整图片识读并两遍复核后，先按常规 dry-run/`-Apply` 恢复 JP 图片正文。恢复成功且 `current_job_id = null` 后，从新 blocks 中读取刚插入的唯一 JP ID；随后以相同确认文本和 manifest 中的 CN 边界调用 `apply_cn_source_patch.ps1`，先 dry-run 再 `-Apply`。两次操作之间不得创建或提交作业。确认 `jp_source_recovered` 与 `cn_source_patched` 两个事件、段落内容及游标后，再生成同编号替代 job。恢复修订清单会同时记录该用户确认文本、批准说明和边界哈希。

若工具链哈希不同，先按 `RUNBOOK.md` 的工具链迁移分支处理。核心工具变化且 current job 存在时使用 `-InvalidateCurrentJob`；迁移后读取新 `state.json`，确认游标和 job 编号不变、`current_job_id = null`。然后生成识读稿：

```powershell
.\new_jp_image_transcription_draft.ps1 `
    -AlignmentDir $alignmentDir `
    -EpubPath '<output\book-id 根目录中的日文 EPUB 绝对路径>' `
    -ImageEntryPaths @('<EPUB 图片 entry 1>', '<EPUB 图片 entry 2>') `
    -BeforeJpId '<图片正文之后的第一个旧 JP ID>' `
    -CnEvidenceStartId '<对应中文译文首个 CN ID>' `
    -CnEvidenceEndId '<对应中文译文末个 CN ID>'
```

对于上面的用户确认 CN 来源缺段分支，改用：

```powershell
.\new_jp_image_transcription_draft.ps1 `
    -AlignmentDir $alignmentDir `
    -EpubPath '<output\book-id 根目录中的日文 EPUB 绝对路径>' `
    -ImageEntryPaths @('<EPUB 图片 entry>') `
    -BeforeJpId '<图片正文之后的第一个旧 JP ID>' `
    -BeforeCnId '<缺失译文之后的第一个旧 CN ID>' `
    -ConfirmedCnTranslation '<用户逐字确认的一段中文译文>' `
    -TranslationApprovalReference '<当前任务中用户确认该译文的说明>'
```

脚本把图片提取到 `output\<book-id>\tmp\jp-image-recovery\...\images`，把中文证据范围及逐段文本哈希冻结进 `manifest.json`，并生成同目录的 `transcription.jsonl`。逐图查看提取图片，按页序只填写每行的 `jp_paragraphs` 数组；每个数组项是一段完整日文，不按视觉折行拆段。不得修改 JSONL 的其他字段、行数、图片顺序、manifest、中文证据或图片文件。

填写完成后必须进行第二遍视觉复核：重新逐张打开图片，不依赖第一遍记忆，对照检查汉字、假名、标点、段落边界、跨页续接和漏行。中文只用于发现覆盖或顺序异常，不得据中文反推图片中看不清的日文。仍有不可辨字符时暂停请用户确认。复核通过后计算最终 JSONL 的 SHA256，并在 `ReviewReference` 中具体说明两遍检查；不能仅写无信息量的“已检查”。

先 dry-run：

```powershell
$draft = '<transcription.jsonl 绝对路径>'
$draftSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $draft).Hash.ToLowerInvariant()

.\recover_jp_source_revision.ps1 `
    -AlignmentDir $alignmentDir `
    -ImageDraftPath $draft `
    -ReviewedDraftSha256 $draftSha256 `
    -ReviewReference '<首轮逐图转录及第二遍视觉复核说明>' `
    -Reason '<日文 EPUB 图片正文未进入转换 TXT>'
```

dry-run 应报告新增 JP 段数和插入边界，且不改变正式文件。确认无误后以完全相同参数增加 `-Apply`。工具会再次验证 EPUB 与每张图片哈希、JSONL 只读元数据、插入边界、旧 JP/CN 全文以及并发变化；然后归档旧来源、旧 blocks、`BLOCKED.md`、完整识读证据和现有未提交 current job。应用后检查：

```text
JP/CN 游标与恢复前相同
job_number 与恢复前相同
current_job_id = null
JP 总段数增加实际识读段数
activity.jsonl 存在 jp_source_recovered
alignment\revisions\jp-source-recovery-* 含 image_evidence 和修订清单
```

随后运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir`，生成同编号替代作业并重新判断；不得复用被归档的旧结果。已提交前缀不需要重做。

---

## 2. 未提交正文中的单字图片转录校正

若图片已通过日文图片正文恢复写入冻结 JP，但第二遍视觉核对发现一个未提交 JP 段有单字识读错误，可在用户批准共享工具维护且完整自测通过后使用行内图片恢复器。只允许在一个现有段落中插入一个图片字符，或替换一个已有字符；不得改变段数、ID、索引、游标或批次边界。目标 JP 与对应 CN 必须未提交，图片 entry 唯一。活动作业存在时先按核心工具迁移规则作废，再用 `new_jp_inline_image_replacement_draft.ps1` 创建草稿；只改 `new_text`，两遍独立视觉复核后计算 SHA256。先 dry-run，再原参数增加 `-Apply` 调用 `recover_jp_inline_source_revision.ps1`。恢复器会归档旧来源、作业和图片证据，并保持游标、段数和 ID 不变。应用后按相同 job 编号重新生成作业，不得复用旧结果。

---

## 3. 已完成项目的图片维护入口

### 3.1 已完成项目先受控重开

如果该书已经完成并导出（`state.json.completed=true`），不得直接运行普通回退、工具链迁移或识读稿生成器。先确定最早受影响 job，在用户明确批准后使用独立维护入口：

```powershell
.\maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1 `
    -AlignmentDir $alignmentDir `
    -JobId '<最早受影响的已提交 job ID>' `
    -ApprovalReference '<用户明确批准重开已完成项目的说明>' `
    -Reason '<日文图片正文缺失及重开原因>' `
    -RestoreOutputFrom '<旧 output\<book-id> 目录；目标 output 不存在时必填>'

# dry-run 正确后，以完全相同参数增加 -Apply
```

dry-run 会在项目根 `_tmp\completed-reopen-preflight-*` 的影子副本中更新工具链并真实执行回退校验，且正式 `state.json` 与最终成品哈希不变。应用后检查 `alignment\revisions\completed-reopen-*\completed-reopen.json`、`final-output-before` 中的交付及导出辅助文件、普通 rewind 归档和 `completed_alignment_reopened_for_jp_image_recovery` 事件；确认原 EPUB 与书级 `tmp` 仍存在，输出根目录旧交付已退役，状态为 `completed=false`、`current_job_id=null`。不要先创建 job，立即执行图片识读和来源恢复，再生成同编号替代作业并重新合并导出。

### 3.2 已完成项目的行内图片字符替换

只有在图片恰好替代既有日文物理段落内部的单个字符、中文冻结来源存在对应译文、目标 JP/CN 位于同一条已完成 `keep` 映射，并且修订不改变任何段落数量、ID、索引、映射范围、批次边界或游标时，用户可明确批准保留全部旧批次，跳过完成态重开：

```powershell
.\maintenance\completed-jp-image-recovery\new_jp_inline_image_replacement_draft.ps1 `
    -AlignmentDir '<alignment_dir>' `
    -SourceEbookPath '<output\book-id 根目录中的原始 EPUB/AZW3>' `
    -EvidenceEpubPath '<从该来源生成并位于项目 _tmp 的检查用 EPUB；原 EPUB 可直接使用其检查副本>' `
    -TargetJpIds @('<目标 JP ID>') `
    -TargetImageEntryPaths @('<每个目标对应的图片 entry；可重复>') `
    -CnEvidenceIds @('<每个目标对应的 CN ID>') `
    -EvidenceReference '<检查用 EPUB 的来源和图片证据说明>'
```

逐图填写 `replacement.jsonl` 的唯一可编辑字段 `new_text` 并完成第二遍独立视觉核对（每项必须只比旧文本多一个位于段落内部的图片字符）。计算最终草稿 SHA256 后，先 dry-run 再 `-Apply`：

```powershell
.\maintenance\completed-jp-image-recovery\recover_jp_inline_image_source_revision.ps1 `
    -AlignmentDir '<alignment_dir>' `
    -DraftPath '<replacement.jsonl>' `
    -ReviewedDraftSha256 '<最终草稿 SHA256>' `
    -ReviewReference '<两遍视觉核对说明>' `
    -ApprovalReference '<用户明确批准保留旧批次的说明>' `
    -Reason '<行内图片字符遗漏原因>'

# dry-run 成功后增加 -Apply
```

恢复器归档旧来源/blocks/状态/成品/合并结果/图片证据，受控迁移工具链，确认全部 batch mapping/report 哈希不变并自动重新合并导出，记录 `jp_inline_image_source_recovered`。若需要删除、替换或移动现有字符，或任何结构边界发生变化，必须停止并改用 3.1 完成态重开流程。

### 3.3 中日两侧同时为图片的正文

若确认同一正文页在日文和中文 EPUB 中都只有图片、两侧冻结 TXT 均未收录，且图片页序、唯一 JP/CN 插入边界和两侧对应关系明确，使用完成态维护目录的双语流程（完成态必须先按 3.1 受控重开；未完成项目不使用此入口）：

```powershell
.\maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JpEpubPath '<output\book-id 根目录中的日文 EPUB>' `
    -CnEpubPath '<output\book-id 根目录中的中文 EPUB>' `
    -JpImageEntryPaths @('<JP EPUB 图片 entry 1>') `
    -CnImageEntryPaths @('<CN EPUB 图片 entry 1>') `
    -BeforeJpId '<图片正文之后的旧 JP ID>' `
    -BeforeCnId '<图片正文之后的旧 CN ID>'
```

草稿写入 `output\<book-id>\tmp\jp-cn-image-recovery`，每行固定一个 JP/CN 图片对。分别填写 `jp_paragraphs`、`cn_paragraphs` 并对两侧各做第二遍独立视觉核对，不得以另一语言反推看不清的字符。复核后计算 JSONL SHA256，先 dry-run 再 `-Apply`：

```powershell
$draftSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $draft).Hash.ToLowerInvariant()
.\maintenance\completed-jp-image-recovery\recover_bilingual_image_source_revision.ps1 `
    -AlignmentDir '<alignment_dir>' -ImageDraftPath $draft `
    -ReviewedDraftSha256 $draftSha256 `
    -ReviewReference '<中日两侧逐图转录及第二遍视觉复核说明>' `
    -Reason '<两侧图片正文未进入冻结 TXT>'

# dry-run 成功后原参数增加 -Apply
```

应用后立即运行 `make_alignment_job.ps1` 生成同编号替代作业，再重新合并导出。单次最多 20 个图片对、JP/CN 各 300 个物理段。

---

## 4. 原 EPUB 可读正文与冻结日文段落不一致

如果冻结 JP 段落本身存在文字，但与原日文 EPUB 的唯一正文段落不一致（例如被错误语言文本替换），这不是图片转录或插入/删除。不得直接编辑冻结 TXT 或 `blocks.tsv`。仅当目标 JP ID 尚未提交、冻结旧文逐字匹配、原 EPUB 路径受 `Assert-BookEpubEvidencePath` 验证、指定 XHTML entry 唯一且替换文字与其中恰好一个 `<p>` 正文逐字一致时，才可用日文来源恢复器的 `Replacement` 参数集：

```powershell
$replacementArgs = @{
    AlignmentDir = $alignmentDir
    SourceEpubPath = '<output\book-id 根目录中的原始日文 EPUB>'
    SourceEpubEntryPath = '<EPUB 内唯一 XHTML 正文 entry>'
    ReplaceJpId = '<尚未提交的目标 JP ID>'
    ExpectedOldText = '<与冻结 JP 段落逐字相同的旧文本>'
    ReplacementText = '<经原 XHTML 正文验证的逐字新文本>'
    Reason = '<原 EPUB 正文正确、旧转换结果错换该段>'
}

.\recover_jp_source_revision.ps1 @replacementArgs
# dry-run 通过并核对替换 ID、旧/新文本哈希、EPUB entry 与段落数后，原参数增加 -Apply。
```

恢复器拒绝已提交 JP、旧文不匹配、entry 不唯一、替换文不唯一或改变了目标以外任何段落。应用后游标、段落数、ID、索引及既有批次保持不变，清空当前作业并记录 `jp_source_recovered`；随后运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir` 生成同编号替代作业。
