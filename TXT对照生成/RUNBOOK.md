# 全书对齐运行手册

> **最高优先级红线**：严禁调用任何子代理或委派工具（`invoke_subagent`、`define_subagent`、`run_workflow`、`swarm`、任何 `research`/`self` 子代理）。无论是查电子书、读 `current_job.json`、写计划/映射、语义复核、补译还是执行脚本，全部由当前主窗口直接同步顺序完成，不得以“节省上下文”或“文件太长”为由委派子代理。调用命令时一律直接运行 `.ps1`（禁止 `.bat` 防 `pause` 挂起），`WaitMsBeforeAsync` 设为 `10000` 且长耗时命令必须设置 `NotificationTimeoutSeconds: 60`，超时立即用 `manage_task(status)` 查日志并在确认卡死时 `kill` 重试。

目标：按启动提示定位或初始化本书，从 `book.json` 读取路径和内容范围，生成完整、可校验的日中段落 ID 映射，交付 `<book-id>_aligned.txt`；TSV、中文单语文件和报告写入 `tmp\export`。

日常执行先看 `QUICK_CHECKLIST.md` 的一页主循环和异常分流；本手册保留完整边界、证据和恢复规则，二者冲突时以本手册为准。

## 重要原则

- 一个独立窗口负责从初始化到最终导出。
- 磁盘上的逻辑批次只是断点和大小限制，不代表新建窗口。
- 一次只读取 `alignment\current_job.json` 中的正文，不要把全书一次性载入上下文。
- AI 结果只写 ID 映射，不复制或改写正文。
- 每次提交后以 `alignment\state.json` 为唯一进度来源。
- 所有关键操作由脚本自动追加到 `alignment\activity.jsonl`，并刷新 `alignment\PROGRESS.md`。mapping 统计通过可重建的 `alignment\PROGRESS_INDEX.json` 增量更新，只重扫新增或变化的批次文件。不要手工编辑这些文件。
- 不允许猜测窗口末端映射，不允许静默丢弃正文。
- 普通插图不做全书 OCR；少量日文图片确认承载正文时，由本窗口直接看图并按受控识读稿恢复。
- 用户明确放弃冻结来源缺失的正文时，只能通过 `approve_body_omission.ps1` 登记精确范围，再使用 `omit_user_approved`；不得伪装成 `drop_non_body`。
- 正式运行中不得修改共享脚本；工具链哈希变化时保留现场并停止。
- 除非遇到无法自行解决的校验错误，否则持续执行到最终导出。

## 0. 读取本书清单

用户会发送 `开始处理书籍：<book-id>`。先确定项目根和清单路径：

```powershell
$projectRoot = (Get-Location).Path
if (-not (Test-Path -LiteralPath (Join-Path $projectRoot 'TXT对照生成') -PathType Container)) {
    throw '请先将当前目录切换到中日对照项目根目录。'
}
$bookId = '<用户指定的 book-id>'
$pipelineDir = Join-Path $projectRoot 'TXT对照生成'
$manifestPath = Join-Path $projectRoot (Join-Path 'output' (Join-Path $bookId 'tmp\book.json'))
```

若 `book.json` 不存在，不要停留在路径搜索或只回复计划。在项目根自动准备：

```powershell
Set-Location $projectRoot
$bookInputDir = Join-Path (Join-Path $projectRoot 'input') $bookId
if (Test-Path -LiteralPath $bookInputDir -PathType Container) {
    .\prepare_new_book.ps1 -BookId $bookId -InputDir $bookInputDir
} else {
    .\prepare_new_book.ps1 -BookId $bookId
}
```

准备脚本会在输入目录恰好有两份 EPUB/AZW3 时使用这两份文件；多书共享输入池时，匹配 `<book-id>_jp/_ja` 和 `<book-id>_cn/_zh`。确认来源后，脚本先把两份原电子书按原文件名复制到 `output\<book-id>` 根目录并校验哈希，再开始转换；不得移动共享来源。如果脚本仅凭文件名规则无法自动配对，**不要立刻停下来问用户**：先运行 `.\tools\diagnostics\inspect_ebook_metadata.ps1 -Path '.\input' -Filter '<卷号或关键词正则>'`（注意兼顾全角/半角数字）只读检查候选文件的书名、语言元数据与开头正文。只要能唯一确认 1 份 JP 和 1 份 CN 对应本书同一卷，直接传入 `-JpEbook` / `-CnEbook` 初始化并继续全书对齐；仅在核查内容后仍存在歧义或缺侧时，才列出候选文件请用户确认。验证唯一匹配后使用：

```powershell
.\prepare_new_book.ps1 -BookId $bookId -JpEbook '<日文绝对路径>' -CnEbook '<中文绝对路径>'
```

统一转换入口会恢复两类正文缺失标题：NCX/EPUB3 导航中与目标 XHTML `<title>` 一致的文件级标题；以及导航 `#fragment` 精确指向、仅含图片/SVG 且没有可读文本或 `alt` 的唯一正文锚点标题。后者用唯一的导航文字在锚点原位置恢复，不对普通插图做 OCR。转换器继续删除 `rt`/`rp` ruby 注音。

个别旧转换遗漏、但原 EPUB 正文中确实存在的图片标题，可由维护者提供 `-TitleRecoveryMapPath` 显式清单隔离重转。清单格式为：

```json
{
  "schema_version": 1,
  "epub_sha256": "<原 EPUB 的 64 位 SHA256>",
  "titles": [
    {
      "entry_path": "OEBPS/Text/chapter3.xhtml",
      "image_entry_path": "OEBPS/Images/example.jpg",
      "title": "<原来源已有、旧转换器遗漏的标题>"
    }
  ]
}
```

转换器只会在清单 `epub_sha256` 与输入 EPUB 完全一致时使用该清单，并验证正文 entry、图片 entry、唯一目标和标题位置；不启用普通插图自动 OCR，也不改写原 EPUB。该能力只用于恢复原来源已有内容，禁止借清单补译、猜测或改写正文。该预处理只作用于新转换；若某本书已初始化，其冻结 TXT 和 blocks 不会自动变化，禁止仅因转换器升级而重新初始化该书。

清单存在或初始化成功后再进入管线目录并读取：

```powershell
Set-Location $pipelineDir
$book = Get-Content -Raw -LiteralPath $manifestPath | ConvertFrom-Json
$alignmentDir = [string]$book.alignment_dir
$blocksPath = [string]$book.blocks_path
$finalOutputDir = [string]$book.final_output_dir
Test-Path -LiteralPath $blocksPath
Test-Path -LiteralPath (Join-Path $alignmentDir 'state.json')
```

确认 `book_id`、`content_scope`、`include_afterword`、JP/CN 输入路径和段落数。本流程默认排除作者后记；如果 `include_afterword=true`，后记必须按正文映射保留。

新书正常情况下已经由 `new_alignment_book.ps1` 生成 blocks 和初始状态。任一文件不存在时停止并报告，不要回退到共享的旧 `working` 或 `alignment` 目录。

## 1. 初始化或恢复

读取 `(Join-Path $alignmentDir 'state.json')` 并从现有游标恢复，绝对不要重新初始化或删除本书的 `alignment`。

如果项目目录从原工作区移动到另一盘符或父目录，先使用受控路径重定位入口；不要手工修改 `book.json`、`state.json` 或工具链路径：

```powershell
.\rebase_alignment_paths.ps1 `
    -AlignmentDir '<当前工作区中的 alignment 绝对路径>'

# dry-run 通过并确认所有警告后，使用完全相同参数增加：
# -Apply
# 若 dry-run 报告来源或工具链哈希差异，必须先单独完成相应的来源核对或工具链迁移；不能用路径重定位掩盖差异。
```

该入口只更新路径元数据，归档旧 `book.json`/`state.json` 和活动文件，不改变来源、blocks、映射、游标或当前作业内容。完成后重新读取 `book.json` 和 `state.json`，确认所有路径已指向当前项目根，再继续正常流程。

初始化后应确认以下留痕文件已经生成：

```text
<alignment_dir>\activity.jsonl
<alignment_dir>\PROGRESS.md
```

## 2. 循环处理作业

读取本书 `state.json`。如果 `completed` 为 `false` 且没有 `current_job_id`：

```powershell
.\make_alignment_job.ps1 -AlignmentDir $alignmentDir
```

为减少手工判断，可先运行只读状态入口：

```powershell
.\show_alignment_next_action.ps1 -AlignmentDir $alignmentDir
```

它根据 `state.json`、紧凑计划、正式结果和复核文件输出唯一下一步，不会修改正式文件。无结果时默认提示创建/展开紧凑计划；直接写 `current_result.jsonl` 仍兼容。生成器的新作业默认就是最多 150 个 JP 物理段的 `holistic` 窗口；不需要重复传入这两个参数。生成器会抽取最近已提交映射的 CN/JP 实际消耗比，在未显式指定 `-ExtraCnCandidates` 时按该比例加 20% 安全余量和至少 5 段缓冲。历史不足时，150 段窗口按至少 `1:1` 加同样余量扩充 CN 候选区。估算值及采样记录写入 `current_job.json` 和 `job_created` 事件。若显式指定候选数，显式参数优先。

然后完整读取：

```text
<alignment_dir>\current_job.json
```

`new_alignment_candidate_draft.ps1` 是可选的只读诊断，不是正常窗口的必经步骤，也不把 `1:1` 和非 `1:1` 拆成两套提交流程：

```powershell
.\new_alignment_candidate_draft.ps1 -AlignmentDir $alignmentDir
```

它会生成 `<alignment_dir>\current_candidate_draft.json`，不会写 `current_result.jsonl`、不会推进 JP/CN 游标，也不会创建正式映射。顶层 `risk_index` 按 `local_offset_risk`、极端长度比、句末形状不一致、低结构分数、未配对 JP/CN 和候选尾部等信号列出优先检查位置；`risk_summary` 汇总等级和类型。风险索引只决定先看哪里，`policy.full_window_semantic_read_required=true` 和 `risk_index_does_not_authorize_skipping=true` 明确禁止据此跳读。现有 `route` 字段仅为兼容的内部结构分组标签，不能替代语义判断：

- `one_to_one_fast`：兼容名称，表示连续结构信号较稳定的内部组；仍须逐段读完整个组和窗口，不能只抽查保护点。
- `mixed_review`：被稳定结构组夹住的短异常组；重点检查可能的 `1:N`、`N:1` 或 `N:M`，但不构成独立提交流程。
- `manual`：结构证据不足、连续性不足或触及候选尾部的组；风险索引会优先提示，仍与其他组一起完成整窗阅读。

草稿显式列出未配对 JP/CN 候选并写入风险索引。它们不代表可丢弃内容，也不能自动消费；必须在正式语义判断中确认其与当前窗口的拆并关系，或保留给后续窗口。任何候选都必须进入通常的正式结果和完整窗口复核，原有结构提交门槛不变。

对兼容标签为低风险 `one_to_one_fast` 的内部组，可以把候选 ID 映射物化为独立草稿，减少重复录入；这不会减少必须阅读的范围：

```powershell
.\materialize_alignment_candidate.ps1 `
    -AlignmentDir $alignmentDir `
    -WindowId 'candidate-window-001'

# dry-run 通过并确认窗口仍低风险后增加 -Apply
```

输出固定为 `current_candidate_result.jsonl`（或用 `-OutputPath` 指定独立路径），所有记录强制为 `type=1:1`、`disposition=review`、`confidence=0`。它不会覆盖 `current_result.jsonl`，也不能被提交器接受；这是兼容的机械录入辅助，不是快速通道。执行代理必须完整阅读整个窗口并确认文本对应后，把确认后的 ID 映射写入正式结果或紧凑计划，再按本手册复核并提交。状态、作业或 blocks 变化后，物化器会拒绝使用旧候选草稿。

文件中的：

- `anchors_read_only` 只用于确认前文，不得输出。
- `jp_required` 在 normal/jp_tail 模式下必须全部覆盖。
- `cn_candidates` 在 normal 模式下只能使用从第一项开始的连续前缀，末尾可以不用。
- `cn_candidates` 在 cn_tail 模式下必须全部覆盖。

如果一个完整、已授权的 CN-only 范围需要单独落入短尾窗，可运行 `make_alignment_job.ps1 -MaxCnTailParagraphs <1～1000>` 限制 `cn_tail` 候选数。生成器仍按连续前缀提供候选，并在作业和活动记录中保存请求的上限。授权范围必须完整放进同一作业，之后尾部剩余内容由下一作业继续处理。

根据语义识别 `1:1`、`1:N`、`N:1`、`N:M`。推荐先创建紧凑计划：

```powershell
.\new_alignment_result_plan.ps1 -AlignmentDir $alignmentDir
# dry-run 通过后增加 -Apply
```

它生成 `<alignment_dir>\current_result_plan.jsonl`，首行 `kind=meta` 绑定 run、job、state、blocks 和 job 哈希，必须保持只读。后续只写两类记录：

```json
{"kind":"zip_1to1","seq":1,"jp_start":"book_jp-0001","jp_end":"book_jp-0040","cn_start":"book_cn-0001","cn_end":"book_cn-0040","disposition":"keep","confidence":0.95,"note":"逐段确认的连续语义对应范围"}
{"kind":"mapping","seq":2,"jp_start":"book_jp-0041","jp_end":"book_jp-0042","cn_start":"book_cn-0041","cn_end":"book_cn-0041","type":"N:1","disposition":"keep","confidence":0.94,"note":"两段日文合并为一段译文"}
```

`zip_1to1` 两侧必须是等长、连续且已逐段语义确认的范围；它只把重复 ID 确定性展开成标准 `1:1`，不能根据数量或位置自动生成。`confidence` 应取该范围内实际最低把握，`note` 必须说明判断依据。计划必须完整覆盖全部 `jp_required`，CN 仍只能使用连续前缀。填写完成后：

```powershell
.\expand_alignment_result_plan.ps1 -AlignmentDir $alignmentDir
# dry-run 通过后增加 -Apply
```

`-Apply` 写入标准 `<alignment_dir>\current_result.jsonl`、生成 `current_result_plan.expansion.json`，并自动运行结构预检和语义复核稿生成。它不会判断任何语义，也不会批准或提交。第一遍整窗复核发现 ID/范围问题时，修改计划并重新运行展开器；展开器保留上一边界稿供复核器增加 `review_iteration`，从而强制纠正后的第二遍完整检查。提交器校验 plan/result/job/blocks/expander 哈希并归档计划及展开清单。

不使用紧凑计划时，仍可根据语义直接将标准结果写到：

```text
<alignment_dir>\current_result.jsonl
```

每个 JSON 对象必须独占一个物理行，不要代码围栏。字段必须严格为：

```text
job_id, seq, jp_start, jp_end, cn_start, cn_end, type, disposition, confidence, note
```

`disposition` 规则：

- `keep`：确定的正文映射。
- `drop_non_body`：清单排除的目录、版权、人物资料、作者后记、注释、转换残留等非正文。若 `include_afterword=true`，作者后记不得丢弃。
- `review`：正文疑似缺失或确实无法判断。正式提交不接受 review。

直接写完标准结果后先生成完整窗口语义复核稿和边界复核稿；计划展开器 `-Apply` 已自动执行此步骤。它不提交、不推进游标：

```powershell
.\review_alignment_job.ps1 -AlignmentDir $alignmentDir
```

对 `current_job.json.review_mode=holistic`，在 `current_semantic_review.jsonl` 中顺序检查完整窗口的展开 JP/CN 原文，不必为普通 `1:1 + keep` 逐行填写 verdict。拆分、合并、单侧或其他例外记录必须填写简短 `review_note`。第一遍发现的所有 ID/范围问题先集中列入边界稿 `issues`，不要边看边零散提交。若 `issues` 非空，复核器会拒绝批准：一次修改计划或直接结果中本轮发现的全部问题，重新展开/生成新复核稿，再完整检查修正后的窗口。计划与展开清单存在时不得绕过哈希绑定直接改 `current_result.jsonl`。结果哈希变化时必须在边界稿设置 `recheck_completed=true`。旧作业没有 `review_mode=holistic` 时，继续逐行填写 `semantic_verdict` 的兼容流程。

然后检查 `current_semantic_boundary.json`：必须先处理其中的 `risk_level`/`risk_flags`，再比较上一作业只读锚点、本作业首条、本作业末条和下一组未消费 JP/CN。交接上下文默认包含下一侧最多 4 段。`high` 风险通常表示候选窗口触底或下一段以续接标点开头；复核器和提交器都会拒绝这类作业，必须在当前作业内修正或扩大窗口后重新生成复核稿。`medium` 风险（如末段未以句末标点结束或末段为拆并/单侧映射）必须在 `review_note` 中说明实际边界依据。确认无整体偏移、跨作业拆并或半句边界后，设置 `head_checked`、`tail_checked`、`handoff_checked` 和 `window_checked` 为 `true`，清空 `issues`，并填写非空 `review_note`；纠正后复查还必须设置 `recheck_completed=true`。计算最终哈希并批准：

```powershell
$reviewDraft = Join-Path $alignmentDir 'current_semantic_review.jsonl'
$boundaryDraft = Join-Path $alignmentDir 'current_semantic_boundary.json'
$reviewSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $reviewDraft).Hash.ToLowerInvariant()
$boundarySha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $boundaryDraft).Hash.ToLowerInvariant()

.\review_alignment_job.ps1 `
    -AlignmentDir $alignmentDir `
    -Approve `
    -ReviewedDraftSha256 $reviewSha256 `
    -ReviewedBoundarySha256 $boundarySha256 `
    -ReviewReference '<完整窗口检查、例外项核对和首尾/交接边界核对的简短说明>'

.\commit_alignment_job.ps1 -AlignmentDir $alignmentDir
```

也可以在完成完整窗口和边界复核后使用合并入口，自动读取最终文件哈希并连续执行批准和提交，减少一次命令切换和两次哈希抄写：

```powershell
.\submit_alignment_job.ps1 `
    -AlignmentDir $alignmentDir `
    -ReviewReference '<完整窗口检查、风险信号处理和首尾/交接边界核对说明>'
```

运行 `review_alignment_job.ps1` 生成语义复核稿时，会先执行结构预检：字段、序号、ID 范围、重复/覆盖、映射类型、CN 连续前缀和候选耗尽会在复核稿生成前被拦截。结构预检失败时先修正结果或用 `-ReplaceCurrent` 扩大候选窗口，不要继续填写语义复核稿。

批准文件同时绑定 run、blocks、job、result、逐条复核稿和边界稿哈希。任一文件变化后批准立即失效，必须重新生成或复核；提交器不会接受只完成结构校验而缺少语义批准的结果。

提交成功后重新读取 `state.json`，继续下一作业。达到 6 个作业、300 个 JP 段或批次字符上限时，脚本会自动关闭一个逻辑批次；仍在本窗口继续即可。

每次生成、失败、重试和提交都会自动留痕。不需要复述过程，也不要把正文写入日志。

## 3. 校验失败的处理

提交失败时，状态和游标不会改变。读取：

```text
<alignment_dir>\results\<job_id>.validation.json
```

处理方式：

1. 普通字段、顺序、漏号、类型错误：修改 `current_result.jsonl` 后重新提交。
2. `CN candidate buffer was exhausted`：先确认生成器的历史窗口估算没有被显式参数覆盖；仍然耗尽时用 `-ReplaceCurrent` 重建同一作业即可自动扩大中文候选区。替换器会继承当前作业的 JP 窗口大小和复核模式，不会从 `holistic` 退回旧逐条模式。每次自动增加 25 段，累计最多 300 段；自动扩展只在上一份验证报告明确报告该错误、且没有手工指定 `-ExtraCnCandidates` 时触发：

```powershell
.\make_alignment_job.ps1 -AlignmentDir $alignmentDir -ReplaceCurrent
```

如果已经达到自动上限，或需要指定不同窗口，才显式传入 `-ExtraCnCandidates`。每次都重新读取新的 `current_job.json`；作业文件和 `job_replaced` 事件会记录自动扩展原因及前后窗口。

3. `review mapping(s) remain`：重新核对语义。能确认正文对应时改成具体映射；确认是非正文时用 `drop_non_body`。不能确认时停止，不要使用 `-AllowReview` 完成正式任务。

4. 如果在下一作业中发现真实映射需要合并前一作业末尾和当前开头的 JP 段，不能拆成两个语义错误的映射。先按下文从最早受影响的已提交作业回退，再缩短前一替代窗口，使它结束在该真实映射的首个 JP 段之前：

```powershell
.\make_alignment_job.ps1 -AlignmentDir $alignmentDir -MaxJpParagraphs '<映射首段相对本作业起点的位置减 1；范围 1～150>'
```

提交这个不受影响的短前缀后，下一扇默认 150 段窗口必须完整包含并处理该拆并映射。正式窗口和单条 JP 映射都不得超过 150 段；如果映射从替代作业首段开始且自身超过 150 段，停止报告。不得手工扩写 `current_job.json`。

提交器会按 `job_id + current_result.jsonl SHA256 + 错误签名` 统计重复失败。完全相同的失败第三次发生时，会自动写入 `<alignment_dir>\BLOCKED.md`、记录 `alignment_auto_blocked` 事件并停止；游标和作业不会改变。阻断后直接重复提交会被拒绝，必须先修正结果或候选范围，再用 `make_alignment_job.ps1 -ReplaceCurrent` 生成替代作业；替代作业会把旧 `BLOCKED.md` 归档到 `alignment\results`。已经确认是冻结来源缺少正文的确定性问题时，不要机械重复提交三次，立即按下一节处理。

### 3.1 图片正文恢复与原 EPUB 正文不一致（按需读取）

遇到以下场景时，完整读取 `TXT对照生成\docs\IMAGE_RECOVERY.md` 并按其中的 dry-run / `-Apply` 命令执行：

- 日文 EPUB 图片承载正文但冻结 TXT 缺失（含 AZW3 先经 `convert_azw3_to_epub.ps1` 登记转换，以及双侧缺段受控补订）
- 未提交正文中的单字图片转录校正（`new_jp_inline_image_replacement_draft.ps1` / `recover_jp_inline_source_revision.ps1`）
- 已完成项目的受控重开、行内图片单字替换或中日双语图片恢复（`maintenance\completed-jp-image-recovery\`）
- 原 EPUB 可读正文与冻结日文段落不一致（`recover_jp_source_revision.ps1` Replacement 模式）

### 3.2 冻结中文来源缺段补译、受控恢复、重排与正文省略（按需读取）

遇到以下场景时，完整读取 `TXT对照生成\docs\SOURCE_PATCH_AND_OMISSION.md` 并按其中的 dry-run / `-Apply` 命令执行：

- 冻结中文来源缺少 1～3 段零星小缺口（AI 拟 3 候选自主择优并通过 `-AutoSmallGap` 受控补订，不设全书累计上限，一路续跑至导出）、连续大段缺译（4～10 段人工确认补译、多缺口同事务、段内切分或 11～300 段大段双语 JSONL 补译，`new_cn_translation_draft.ps1` / `apply_cn_source_patch.ps1`）
- 单侧独有的特典/店铺 SS/宣传试读等非正文内容可由 AI 自主标 `drop_non_body` 并在最终报告汇总（正编章节不适用）
- 原中文 EPUB 已有内容但旧转换器遗漏的受控来源恢复（`recover_cn_source_revision.ps1`）
- 原中文 EPUB 连续段落顺序错误的受控重排（`reorder_cn_source_revision.ps1`）
- 用户明确决定放弃缺失正文时的正文省略授权（`approve_body_omission.ps1` + `omit_user_approved`）

### 3.3 历史已提交作业回退与工具链迁移

如果发现错误已经进入以前提交的作业，先确定最早受影响的 job ID，然后自主执行可审计回退：

```powershell
.\reopen_alignment_from_job.ps1 `
    -AlignmentDir $alignmentDir `
    -JobId '<最早受影响的 job ID>' `
    -Reason '<不复制正文的简短原因和范围说明>' `
    -Apply
```

脚本会把该 job 及之后的 job、raw、validated、批次文件和旧输出移入 `<alignment_dir>\revisions\<时间戳>`，活动日志保持追加，并把状态恢复到目标 job 提交前。随后读取新的 `state.json`；普通错误运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir`。若旧边界切断真实 JP 拆并映射，改用 `-MaxJpParagraphs <1～150>` 缩短前一替代窗口到该映射之前，提交前缀后再让下一扇默认窗口完整处理该映射。

若错误是在当前未提交作业的逐条或交接复核中发现，则不要回退，修正结果或受控替换当前作业即可。若到下一作业检查交接边界时才发现上一作业末尾可能消费错了 JP/CN，最早可疑范围默认从上一已提交作业开始，必须立即回退上一作业后重做；不得继续提交来等待重新对齐。每个替代作业都必须重新生成逐条复核稿和边界稿，旧批准不得复用。

不得直接改写 validated 文件、批次报告或游标，也不得编写一次性偏移脚本。只有无法确定最早受影响 job、正式回退工具失败，或输入/工具链发生变化时才停止报告。

如果用户在暂停期间批准了共享工具维护，新脚本会与旧运行冻结的哈希不一致。完整自测通过后，通常只在 `current_job_id` 为空时按用户授权执行：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir $alignmentDir `
    -Reason '<用户批准的维护原因>' `
    -Apply
```

迁移脚本会在 `<alignment_dir>\revisions\toolchain-migration-*` 保存迁移前状态和新旧哈希，追加 `toolchain_migrated` 事件，然后允许已有运行使用新工具链。不得手工更新 `state.json.toolchain`；没有用户明确批准时仍应停止报告。

若已经存在未提交的 current job，不要恢复旧共享脚本。如果迁移前检查确认唯一变化是 `make_alignment_job.ps1`，并且活动目录中没有 `current_result_plan*` 或 `current_candidate*` 辅助文件，可保留当前作业：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir $alignmentDir `
    -Reason '<用户批准的维护原因>' `
    -PreserveCurrentJob `
    -Apply
```

工具会归档 `state.json`、`current_job.json` 和已有的 `current_result.jsonl`，验证迁移准备期间三者未被并发改写，并保持活动状态中的 current job ID 不变。迁移成功后重新读取 `state.json` 和原 current job；已有结果可以直接运行提交器。紧凑计划、展开清单和候选辅助文件绑定迁移前 state 哈希，存在任一这类文件时保留会被拒绝。若变化包含 `commit_alignment_job.ps1`、`alignment_common.ps1` 或其他非生成器文件，保留当前作业也会被拒绝；不得继续尝试保留，按下一段使用受控作废分支。

若用户已批准核心工具维护、完整自测通过、已有 current job 尚未提交，且变化包含 `alignment_common.ps1`、提交器、公共校验器或其他非生成器文件，不要尝试 `-PreserveCurrentJob`，改用受控作废分支：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir $alignmentDir `
    -Reason '<用户批准的核心工具维护原因>' `
    -InvalidateCurrentJob `
    -Apply
```

该分支会把迁移前状态、current job/result 及该 job 的生成文件归档到 `alignment\revisions\toolchain-migration-*\invalidated_current_job`，更新工具链后清空 `current_job_id`。未提交作业从未推进游标，因此迁移前后 JP/CN 游标、批次统计和 job 编号必须完全相同；这不是回退已提交作业，不得调用 `reopen_alignment_from_job.ps1`。迁移后确认清单中 `invalidated_current_job=true`、活动 current job/result 已移除，再运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir`。替代作业必须使用原 job ID，且不得复用归档结果。

## 4. 完成、合并和导出

当 `state.json` 中 `completed` 为 `true`：

```powershell
.\merge_alignment_batches.ps1 -AlignmentDir $alignmentDir
.\export_aligned_txt.ps1 -AlignmentDir $alignmentDir -OutputDir $finalOutputDir
```

必须确认以下文件存在且非空：

```text
<alignment_dir>\merged\alignment.jsonl
<alignment_dir>\merged\merge-report.json
<final_output_dir>\tmp\export\aligned.tsv
<final_output_dir>\<book-id>_aligned.txt
<final_output_dir>\tmp\export\aligned_cn.txt
<final_output_dir>\tmp\export\merge-report.json
<alignment_dir>\activity.jsonl
<alignment_dir>\PROGRESS.md
```

检查 `merge-report.json`：

- `valid` 必须为 `true`
- `review_mappings` 必须为 `0`
- `jp_ids` 和 `cn_ids` 必须覆盖初始化范围
- 如果存在正文省略，`user_approved_omission_mappings` 与 `user_approved_omitted_jp_paragraphs` 必须与授权记录一致；这类省略不计作 `review` 或 `drop_non_body`

还要检查 `PROGRESS.md` 的最终状态为 `export_complete`，并确认 `activity.jsonl` 最后一项为 `export_completed`。
完成态交付升级也可由 `completed_export_upgraded` 作为最后事件。运行 `show_alignment_next_action.ps1` 必须返回 `done`，它会核对有效合并和导出文件哈希，而不仅是文件存在。

导出先在 `tmp\export\staging-*` 中生成并复查来源，再保存旧版到 `tmp\export\history` 并发布；中途失败不允许破坏上一版成品。`-AllowReview` 只产生独立诊断文件，不替换正式输出，不标记 `export_complete`。

已完成书籍仅需更新交付命名、布局或导出工具时，在用户批准维护后使用 `maintenance\completed-export-upgrade\upgrade_completed_export.ps1`。先 dry-run，再用相同的 `AlignmentDir`、`ApprovalReference`、`Reason` 参数增加 `-Apply`；它在影子副本验证后受控更新工具链，保留完成状态、批次和游标。它不能修复正文、搬迁书籍或替代图片正文维护流程。

如果运行中曾在提交后修复已归档映射，不得改写旧活动事件或假装原校验已覆盖修复结果。必须保留原始 raw 文件，并另外生成 `alignment\POST_RUN_AUDIT.md`，明确记录原提交哈希、当前文件哈希、修复原因及修复后的全局校验结果。

如果另一个检查任务随后完成 post-run 审计，可以追加 `post_run_audit_completed` 事件，并将进度状态更新为 `audit_complete`；这不改变已经成功导出的结论。

最终向用户报告 run ID、批次数、映射数、`1:N/N:1/N:M` 数量、丢弃的非正文数量、正文省略映射数/JP 段数、授权记录、留痕文件和输出路径。合并脚本负责全书结构检查；逐段语义复核在每个作业提交前完成并留下哈希绑定的 review 记录，完成后只需再次抽查拆分/合并、单侧段落、长度异常、章节边界和批次交接，不要把全书一次性重新载入模型。

## 用户启动指令

直接发送：

```text
开始处理书籍：<book-id>
```
