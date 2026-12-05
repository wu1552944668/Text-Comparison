# 全书对齐运行手册

本手册供一个由用户创建并授权的独立对齐任务执行。不要创建其他任务或子代理，不要把正文发送到其他模型。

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

准备脚本会在输入目录恰好有两份 EPUB/AZW3 时使用这两份文件；多书共享输入池时，匹配 `<book-id>_jp/_ja` 和 `<book-id>_cn/_zh`。确认来源后，脚本先把两份原电子书按原文件名复制到 `output\<book-id>` 根目录并校验哈希，再开始转换；不得移动共享来源。如果脚本报告无法唯一配对，列出候选文件并请用户给出 JP/CN 路径；不得按文件名排序或排列顺序猜测。用户明确后使用：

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

### 3.1 日文 EPUB 图片承载正文但 TXT 缺失

不要对整本 EPUB 启用自动 OCR。只有当前窗口确认少量日文图片本身承载 `book.json` 范围内的小说正文、冻结日文 TXT 确实未收录，并且冻结中文来源存在对应译文时，才使用本分支。普通插图、装饰图、漫画页、范围不明内容或没有对应中文译文的图片维持原样。单次只允许一个连续插入点、1～20 张图片、最多 300 个日文物理段，以及最多 300 段连续中文译文证据；不满足时写 `BLOCKED.md` 并停止。

日文正式来源只有 AZW3 时，使用 `convert_azw3_to_epub.ps1 -Azw3Path <原书> -OutputEpubPath <output\book-id\tmp\source\转换文件.epub>`，将转换 EPUB 和登记放入书籍 `tmp\source`。脚本不改写 AZW3，并生成同名 `.epub.azw3-conversion.json`，记录原文件、转换结果、Calibre 和脚本哈希；已有目标缺少登记或登记不匹配时拒绝覆盖。图片识读和来源恢复会再次校验该登记、原 AZW3 及 EPUB。不得使用项目 `_tmp` 中未登记的检查用 EPUB。

#### 未提交正文中的单字图片转录校正

若图片已通过日文图片正文恢复写入冻结 JP，但第二遍视觉核对发现一个未提交 JP 段有单字识读错误，可在用户批准共享工具维护且完整自测通过后使用行内图片恢复器。只允许在一个现有段落中插入一个图片字符，或替换一个已有字符；不得改变段数、ID、索引、游标或批次边界。目标 JP 与对应 CN 必须未提交，图片 entry 唯一。活动作业存在时先按核心工具迁移规则作废，再用 `new_jp_inline_image_replacement_draft.ps1` 创建草稿；只改 `new_text`，两遍独立视觉复核后计算 SHA256。先 dry-run，再原参数增加 `-Apply` 调用 `recover_jp_inline_source_revision.ps1`。恢复器会归档旧来源、作业和图片证据，并保持游标、段数和 ID 不变。应用后按相同 job 编号重新生成作业，不得复用旧结果。

如果该书已经完成并导出，不得直接运行普通回退、工具链迁移或识读稿生成器。先确定最早受影响 job，在用户明确批准后使用独立维护入口：

```powershell
.\maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1 `
    -AlignmentDir $alignmentDir `
    -JobId '<最早受影响的已提交 job ID>' `
    -ApprovalReference '<用户明确批准重开已完成项目的说明>' `
    -Reason '<日文图片正文缺失及重开原因>'

# dry-run 正确后，以完全相同参数增加 -Apply
```

dry-run 必须报告影子副本回退成功、预期 JP/CN 游标和待归档交付及导出辅助文件，且正式 `state.json` 与最终成品哈希不变。应用后检查 `alignment\revisions\completed-reopen-*\completed-reopen.json`、`final-output-before` 中的交付及导出辅助文件、普通 rewind 归档和专用活动事件；确认原 EPUB 与书级 `tmp` 仍存在，而输出根目录的旧交付及导出辅助文件已经退役。状态必须为 `completed=false`、`current_job_id=null`，游标和 job 编号位于最早受影响 job。不要先创建 job，继续执行下面的图片识读步骤。

#### 已完成项目的行内图片字符替换

若图片只承载既有日文段落内部漏掉的一个字符，且对应中文译文与目标日文位于同一条已完成 `keep` 映射，先确认补字不会改变段落数、ID、索引、映射范围、批次边界或游标。只有用户明确批准保留旧批次时，才可跳过完成态重开，使用 `new_jp_inline_image_replacement_draft.ps1` 生成证据草稿。逐图填写唯一可编辑字段 `new_text`，再独立打开图片做第二遍视觉核对；每项必须只在旧文本内部插入一个字符。

计算草稿 SHA256 后，先 dry-run 调用 `recover_jp_inline_image_source_revision.ps1`，参数必须包含草稿哈希、两遍视觉核对说明、用户批准说明和原因；通过后增加 `-Apply`。恢复器会归档旧来源、blocks、状态、成品、合并结果和图片证据，受控迁移工具链，逐文件确认全部 batch mapping/report 哈希不变，然后重新合并导出。应用后确认 `completed=true`、`current_job_id=null`、段落计数及 JP/CN 游标不变、合并报告有效，并存在 `jp_inline_image_source_recovered`。若不是纯单字符插入或任何结构边界变化，停止并改用上一节完成态重开流程。

#### 中日两侧同时为图片的正文

若确认同一正文页在日文和中文 EPUB 中都只有图片、两侧冻结 TXT 均未收录，且图片页序、唯一 JP/CN 插入边界和两侧对应关系明确，使用完成态维护目录的双语流程。普通插图、漫画页、边界不唯一、仅一侧存在对应正文或超过限制时停止。完成态必须先按上一节受控重开；未完成项目不使用此维护入口。

```powershell
.\maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JpEpubPath '<output\\book-id 根目录中的日文 EPUB>' `
    -CnEpubPath '<output\\book-id 根目录中的中文 EPUB>' `
    -JpImageEntryPaths @('<JP EPUB 图片 entry 1>') `
    -CnImageEntryPaths @('<CN EPUB 图片 entry 1>') `
    -BeforeJpId '<图片正文之后的旧 JP ID>' `
    -BeforeCnId '<图片正文之后的旧 CN ID>'
```

草稿写入 `output\\<book-id>\\tmp\\jp-cn-image-recovery`，每行固定一个 JP/CN 图片对。执行代理按页序分别填写 `jp_paragraphs`、`cn_paragraphs`，两侧都完成首轮转录和独立第二遍视觉核对；不得用另一语言补写看不清的字符，也不得修改其他字段、manifest、图片证据或 EPUB。复核后计算最终 JSONL SHA256，在 `ReviewReference` 中记录两遍检查；先 dry-run，再以同一参数增加 `-Apply`：

```powershell
$draftSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $draft).Hash.ToLowerInvariant()
.\maintenance\completed-jp-image-recovery\recover_bilingual_image_source_revision.ps1 `
    -AlignmentDir '<alignment_dir>' -ImageDraftPath $draft `
    -ReviewedDraftSha256 $draftSha256 `
    -ReviewReference '<中日两侧逐图转录及第二遍视觉复核说明>' `
    -Reason '<两侧图片正文未进入冻结 TXT>'

# dry-run 成功后原参数增加 -Apply
```

恢复器同时插入两侧段落，旧 JP/CN 内容、已提交前缀和游标保持不变；修订目录保存 `image_evidence` 和 `bilingual-image-source-recovery.json`，并追加 `bilingual_image_source_recovered`。应用后立即运行 `make_alignment_job.ps1` 生成同编号替代作业，再重新合并导出。每次最多 20 个图片对、JP/CN 各 300 个物理段。

先只读定位：

- 日文 EPUB 必须是 `output\<book-id>` 根目录保存的原文件副本，或由同目录 AZW3 经 `convert_azw3_to_epub.ps1` 生成并登记的正式转换副本。
- `ImageEntryPaths` 必须是 EPUB 内的准确 entry 路径，并按实际阅读页序排列。
- `BeforeJpId` 是图片正文结束后第一个旧 JP ID，必须尚未提交。若缺失范围已经进入历史映射，先从最早受影响 job 受控回退。
- `CnEvidenceStartId`～`CnEvidenceEndId` 必须是尚未提交、连续且明确对应图片正文的中文译文。若有 current job，整段证据必须位于其 `cn_candidates`。中文段落只能帮助确认图片确有对应译文、覆盖范围和顺序，不能作为日文字符来源。

仅当原日文图片正文确实缺失、冻结中文来源也缺少对应译文，但用户已在当前任务逐字确认该缺口的最终中文译文时，才可走受控双侧补订分支。不得用附近的章节标题或其他不对应段落充当 CN 证据。生成识读稿时改为提供 `-BeforeCnId`、`-ConfirmedCnTranslation` 和 `-TranslationApprovalReference`，不传 CN evidence IDs；工具会把用户确认文本和 CN 插入边界哈希冻结到 manifest。完整图片识读并两遍复核后，先按常规 dry-run/`-Apply` 恢复 JP 图片正文。恢复成功且 `current_job_id = null` 后，从新 blocks 中读取刚插入的唯一 JP ID；随后以相同确认文本和 manifest 中的 CN 边界调用 `apply_cn_source_patch.ps1`，先 dry-run 再 `-Apply`。两次操作之间不得创建或提交作业。确认 `jp_source_recovered` 与 `cn_source_patched` 两个事件、段落内容及游标后，再生成同编号替代 job。恢复修订清单会同时记录该用户确认文本、批准说明和边界哈希。

若工具链哈希不同，先按本手册后面的迁移分支处理。核心工具变化且 current job 存在时使用 `-InvalidateCurrentJob`；迁移后读取新 `state.json`，确认游标和 job 编号不变、`current_job_id = null`。然后生成识读稿：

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

#### 原 EPUB 可读正文与冻结日文段落不一致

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

恢复器会拒绝已提交 JP、旧文不匹配、entry 不唯一、替换文在 entry 中不唯一或改变了目标以外任何 JP/CN 段落。应用时归档旧来源、完整替换证据和未提交 current job；JP/CN 游标、段落数、ID、索引及既有批次保持不变，随后清空当前作业。确认 `jp_source_recovered` 事件、修订清单哈希、目标内容和游标后，用 `make_alignment_job.ps1 -AlignmentDir $alignmentDir` 生成同编号替代作业。纯插入/删除的旧 `-RecoveredJpTxt` 流程和图片识读稿流程继续按各自限制使用。

### 3.2 冻结中文来源存在一个连续正文缺口

先排除普通拆句/并句：必须确认缺失 JP 左侧对应旧 CN 的前一段、缺失 JP 右侧对应 `BeforeCnId`，且中间确实没有可合并的中文。正文缺失不能标为 `drop_non_body`，也不得使用 `commit_alignment_job.ps1 -AllowReview` 推进正式游标。

先只读检查 `book.json.cn_input.source_path`、冻结的 `cn_input.copied_path` 和缺口附近内容：

- 原始电子书或转换前来源含有该段：这是转换/输入准备问题，不得用人工补译掩盖。先确认共享转换器和完整自测已通过；然后检查原 EPUB、现有转换 TXT 和缺口的唯一范围。确属旧转换器遗漏时，按下文“中文转换来源受控恢复”隔离重转并写回；若无法唯一确定来源范围、EPUB 哈希不符或重转结果存在非预期差异，则写 `BLOCKED.md` 后停止报告。
- 来源本身存在一个连续缺口：1～10 段必须在聊天中给用户每段准确 JP ID、日文原文和至少三种标为 `AI_DRAFT` 的中文译文候选，并提供整个缺口之前两句、之后两句日文原文及左右 CN 边界摘要；边界不足两句时提供该侧全部可用原文。11～300 段改用本地双语 JSONL，不要把大量正文复制进聊天。候选和草稿都不得直接写入 `blocks.tsv`、冻结输入、当前结果或活动日志。
- 默认每次只处理一个连续缺口。用户明确授权且共享工具已通过完整自测时，可以在同一受控事务中处理多个非连续缺口：所有缺口必须位于同一未提交作业，各组 JP 内部连续，组间 JP 与 CN 插入边界顺序一致且严格递增，合计最多 10 个 JP 段；一次 dry-run/Apply 只创建一份修订、一个来源变更事件并一次清空 current job。不得把此类事务拆成多个正式应用。超过 300 段、版本大范围不同或边界不唯一时停止。若现存 CN 段从半句开始、到半句结束，或相邻 JP 也缺译，先扩大并重新确认真实连续缺口；不得只补已经确认的一句。缺失 JP 已提交时，应在用户批准维护且完整自测通过后从最早受影响 job 受控回退；不得重新初始化全书、手工改状态或把大缺口拆成多次 10 段补订。

写入 `BLOCKED.md` 时只记录 job ID、缺口 ID、左右边界、判断和需要用户确认的事项，不复制大段正文。对于 1～10 段缺口，在调用补订工具前必须完成上述“缺失原文 + 每段至少三种候选 + 前后各两句日文上下文”的聊天展示，并等待用户逐段明确回复最终译文、明确选择候选或给出修改稿；笼统的“继续”“自行处理”不构成译文确认。执行代理可以提出候选，但不得自行批准自己的候选。

`BLOCKED.md` 只描述写入当时的工具能力。若用户随后批准共享工具维护并确认完整自测通过，必须重新读取当前 `AGENTS.md`、本手册，并用 `Get-Command .\apply_cn_source_patch.ps1` 检查现有参数集。旧阻断记录中诸如“单段工具不支持多段”的结论若已被现行规则取代，不得当作永久禁令；不要手工删除或改写它，`apply_cn_source_patch.ps1 -Apply` 会归档后移除活动副本。

用户明确确认后，先 dry-run：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translation '<用户明确确认的一行中文译文>' `
    -ApprovalReference '<用户在当前任务中确认该文本或候选的说明>' `
    -Reason '<冻结中文来源缺少一个正文段落>'
```

连续多段共用一个插入点时，使用数组参数，JP ID 与译文必须按对应顺序排列且数量相同：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpIds @('<缺失 JP ID 1>', '<缺失 JP ID 2>') `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translations @('<用户确认译文 1>', '<用户确认译文 2>') `
    -ApprovalReference '<用户在当前任务中确认每段文本的说明>' `
    -Reason '<冻结中文来源存在一个连续正文缺口>'
```

多个非连续缺口经用户明确批准在同一事务处理时，按 JP/CN 顺序传入 JSON 数组。每组包含 `for_jp_ids`、`before_cn_id` 和对应的 `translations`；组内 JP 连续，组间边界严格递增，全部确认译文合计最多 10 段。示例及正式执行都只调用工具一次：

```powershell
$patchGroups = @(
    [ordered]@{ for_jp_ids = @('<JP ID 1>', '<JP ID 2>'); before_cn_id = '<第一个 CN 边界>'; translations = @('<确认译文 1>', '<确认译文 2>') }
    [ordered]@{ for_jp_ids = @('<后续 JP ID>'); before_cn_id = '<后续 CN 边界>'; translations = @('<确认译文>') }
)
$patchGroupsJson = ConvertTo-Json -InputObject $patchGroups -Depth 8 -Compress
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -PatchGroupsJson $patchGroupsJson `
    -ApprovalReference '<用户在当前任务确认全部缺口译文及同事务处理的说明>' `
    -Reason '<冻结中文来源存在多个非连续正文缺口>'

# dry-run 成功后完全相同参数增加 -Apply
```

dry-run 必须报告 CN 物理段净增量、JP/CN 游标保持不变且没有文件被修改；普通边界补订的净增量等于补订段数。确认无误后使用完全相同的参数增加 `-Apply`。不得跳过 dry-run。

#### 中文转换来源受控恢复

本节只用于“原中文 EPUB 已有内容，但旧转换器没有写入冻结 CN TXT”的单个连续标题或正文范围；它不是补译工具，也不得用于改变已有文字。必须先满足：

- 共享转换器和恢复器完整自测通过，且该书 `current_job_id` 已按工具链迁移规则清零；原 EPUB 保持只读，清单绑定 SHA256。
- 隔离重转输出与旧 CN TXT 的差异只能是同一个连续范围，最多 300 段；重转不能改变 JP 段、已有 CN 文字、ID 索引顺序、已提交前缀或游标。
- 证据说明必须写出标题恢复清单绝对路径及其 SHA256、原 EPUB SHA256、正文 entry、图片 entry 和隔离重转输出 SHA256。

先创建显式标题恢复清单，并用修改后的统一转换入口把原 EPUB 重转为一份隔离 TXT；确认重转只新增或删除目标范围，再运行：

```powershell
.\recover_cn_source_revision.ps1 `
    -AlignmentDir $alignmentDir `
    -RecoveredCnTxt '<隔离重转后的 CN TXT 绝对路径>' `
    -EvidenceReference '<清单路径及 SHA256；原 EPUB SHA256；entry 和图片证据>' `
    -Reason '<旧转换器遗漏原来源已有内容的原因>'
```

先 dry-run，确认报告唯一连续范围、目标插入点不早于 `cn_next_index`，且正式文件未改变；通过后以完全相同参数增加 `-Apply`。恢复器会归档旧中文来源、旧 blocks、旧状态、清单、`BLOCKED.md` 和被作废的当前作业，保持 JP/CN 游标、批次统计和 job 编号不变，清空 current job，并追加 `cn_source_recovered` 活动事件。完成后必须重新读取 `book.json`/`state.json` 和 blocks：CN 段数只能按记录范围变化，JP 全文及未提交边界必须一致；随后运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir` 生成同编号替代作业。若差异多于一个连续范围、涉及替换/改写、触及已提交前缀或 EPub 哈希不符，立即停止，不得拆分应用或手工改冻结文件。

#### 中文冻结来源段落顺序受控重排

只用于原中文 EPUB 中一组连续段落顺序错误、每段文字均已存在且能唯一对应原日文正文的情况。必须取得用户对精确 CN ID 范围和新顺序的明确批准；目标范围必须完整位于未提交游标之后，`current_job_id` 为空。该入口不能补译、删文、改写段落或改变段数。先确认 `book.json` 中原中文 EPUB 保存在书籍根目录，记录其 SHA256、唯一 XHTML entry 和证据说明，再按完全相同参数先 dry-run、后 `-Apply`：

```powershell
.\reorder_cn_source_revision.ps1 `
    -AlignmentDir $alignmentDir `
    -CnStartId '<连续错序范围首个旧 CN ID>' `
    -CnEndId '<连续错序范围末个旧 CN ID>' `
    -NewOrderIds @('<目标位置 1 原属 CN ID>', '<目标位置 2 原属 CN ID>', '<目标位置 3 原属 CN ID>') `
    -SourceEpubPath '<output\\book-id 根目录中的原中文 EPUB>' `
    -SourceEpubEntryPath '<EPUB 中含有这些原文段落的唯一 XHTML entry>' `
    -SourceEpubSha256 '<原中文 EPUB SHA256>' `
    -ApprovalReference '<用户在当前任务中批准的精确范围与新顺序>' `
    -EvidenceReference '<entry、日文对应关系与 EPUB SHA256 的核对说明>' `
    -Reason '<原中文 EPUB 正文段落顺序与日文对应顺序不一致>'

# dry-run 成功并核对置换结果后，使用完全相同的参数增加 -Apply。
```

工具会验证目标 ID 恰为连续范围的完整置换、原 EPUB entry 唯一且段落文字逐字唯一匹配，并验证冻结 TXT 行与 blocks 一一对应。历史受控补订可能已使冻结副本不同于原始转换 TXT，因此重排只更新冻结副本和 blocks；转换 TXT 保持只读并归档其哈希作为基线。应用时归档旧冻结副本、转换 TXT 基线、blocks、book/state，记录新旧哈希、原 EPUB 证据和用户批准，并追加 `cn_source_reordered`。它保留其他段落、空行、段数、ID/索引、JP、已提交前缀和游标。应用后确认 CN 总段数、JP/CN 游标和 job 编号未变，重排范围的 blocks 文本正好按新顺序变化且其他段逐字不变；随后运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir` 生成同编号作业。若范围不连续、目标段不能逐字唯一匹配原 EPUB、顺序不唯一、触及已提交 CN、存在 current job，或需要任何文字编辑，停止报告，不得手工调整 TXT/blocks。

若 1～10 段缺口确实位于一个未提交 CN 物理段内部，不存在唯一 `BeforeCnId`，先把该 CN 段逐字符拆成两个非空且不可改写的部分。只有 `ExpectedCnPrefix + ExpectedCnSuffix` 完全等于冻结段落、缺失 JP 范围完整且用户同时确认译文和边界时，才可运行：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -Translation '<用户明确确认的一行中文译文>' `
    -SplitCnId '<包含缺口的未提交 CN ID>' `
    -ExpectedCnPrefix '<逐字符保留的 CN 前缀>' `
    -ExpectedCnSuffix '<逐字符保留的 CN 后缀>' `
    -ApprovalReference '<用户确认译文和精确边界的说明>' `
    -Reason '<冻结中文来源在一个物理段内部缺失正文>'

# 多个连续 JP 段改用 -ForJpIds 和 -Translations；dry-run 后原参数增加 -Apply。
```

此模式固定生成“原前缀 / 确认译文 / 原后缀”，不允许编辑已有中文；CN 物理段净增量为“补订段数 + 1”。dry-run 若报告拼接不等于冻结段、目标已提交、JP/CN 不在当前作业或哈希不一致，立即停止，不得改用普通 `BeforeCnId` 绕过。

11～300 段时，确保 `current_job_id = null`、JP 游标等于缺口首段、CN 游标等于 `BeforeCnId`。如果此前已经提交省略映射，先用 `reopen_alignment_from_job.ps1 -Apply` 回退最早受影响 job。然后生成本地双语草稿：

```powershell
.\new_cn_translation_draft.ps1 `
    -AlignmentDir $alignmentDir `
    -JpStartId '<连续缺口首个 JP ID>' `
    -JpEndId '<连续缺口末个 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>'
```

草稿位于 `book.json.final_output_dir\tmp\bulk-translation`，每行含不可修改的日文对照、JP ID/索引/哈希和空的 `cn_translation`。在同一窗口按可控字符量分块填写，只能修改 `cn_translation`；完成一致性复核后向用户报告路径和 SHA256。用户可直接修改该文件；每次修改都会产生新哈希。只有用户明确确认最终文件的 SHA256 后才能继续：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -DraftPath '<用户最终确认的 JSONL 绝对路径>' `
    -ApprovedDraftSha256 '<用户确认的 SHA256>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -ApprovalReference '<用户在当前任务确认该文件哈希的说明>' `
    -Reason '<冻结中文来源缺少该连续正文范围>'

# dry-run 通过后原参数增加 -Apply
```

导入器会逐行核对日文原文、JP 哈希、run/blocks 哈希、唯一插入边界和中文单段格式，并在修订目录原样归档经确认的 JSONL。哈希不符时说明文件在确认后变化，必须停止并请用户确认新哈希，不得自行沿用旧批准。

#### 11～300 段的内部缺口和首段缺失片段

同一 CN 物理段两端已有译文、中间遗漏连续正文时，使用内部双语稿，而不使用普通 `BeforeCnId`。涉及 JP 物理段为 11～300 段，允许首个 JP 仅缺后半部分，其后至末段必须完整缺译。原 EPUB 必须也缺少该内容；发现已提交边界错误先从最早影响作业回退。工具链迁移后要求 `current_job_id=null`，JP 范围和目标 CN 都未提交；缺口可以位于当前游标之后，不需要先提交此前未提交的前缀。

```powershell
.\new_cn_translation_draft.ps1 `
    -AlignmentDir $alignmentDir `
    -JpStartId '<首个涉及缺译的 JP ID>' `
    -JpEndId '<末个完整缺译 JP ID>' `
    -SplitCnId '<一个包含缺口的旧 CN ID>' `
    -ExpectedCnPrefix '<旧 CN 原样保留的前缀>' `
    -ExpectedCnSuffix '<旧 CN 原样保留的后缀>' `
    -ExpectedJpPrefix '<首个 JP 已经译出的精确前缀；整段缺译时省略>'
```

CN 两端必须非空且逐字符拼回原段；JP 前缀必须精确匹配首段开头且留下非空缺失文字。生成器把完整原文、实际缺失 `jp_excerpt`、边界及所有只读字段冻结在 `cn-internal-translation-draft-jp-*.jsonl.manifest.json`，每行草稿绑定其 SHA256。只填写草稿的 `cn_translation`，每行一个非空中文物理段；只翻译 `jp_excerpt`，不能重译首段已译出的前缀。禁止改写清单、原文、片段、顺序、行数或其他元数据。

完成分块翻译与复核后报告 JSONL 路径和 SHA256，请用户明确确认完整文件及最终哈希。维护批准不构成译文批准。然后：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -DraftPath '<最终内部双语稿>' `
    -ApprovedDraftSha256 '<用户确认的 SHA256>' `
    -SplitCnId '<包含缺口的旧 CN ID>' `
    -ExpectedCnPrefix '<与生成稿件相同的原前缀>' `
    -ExpectedCnSuffix '<与生成稿件相同的原后缀>' `
    -ApprovalReference '<用户在本任务确认整份稿件及哈希的说明>' `
    -Reason '<一个真实连续缺口及首段部分缺译的说明>'

# dry-run 通过后以完全相同参数增加 -Apply
```

一次事务顺序为原前缀、全部批准译文、原后缀，CN 净增“稿件行数 + 1”。全部 JP 及已有 CN 文字必须保持不变，已提交批次、游标和 job 编号保持不变。修订目录归档草稿和只读清单，审计只记录 ID、哈希、片段长度和来源，不复制正文。正式 `-RestoreRevisionDir` 支持原样撤销此模式。补订后从同编号替代作业重新对齐，首个 JP 可对应“CN 前缀 + 补译片段”，CN 后缀留给其真实对应 JP。不得拆分事务来规避上限或用户确认。

工具应用时会：

- 拒绝修改已提交的 JP/CN 范围；
- 验证 JP 全文不变、CN 已提交前缀不变，旧 CN 后缀仅按补订模式记录的物理段净增量顺延；
- 在 `alignment\revisions\source-patch-*` 归档旧输入、旧 `blocks.tsv`、旧 `state.json`、旧 `book.json`、被作废的 current job/result、`BLOCKED.md` 和已有陈旧输出；
- 更新冻结中文副本、blocks 哈希、CN 终点、`book.json`/`state.json` 的来源修订记录；
- 保持 JP/CN 游标、已提交批次和 job 编号不变，清空 current job，并追加 `cn_source_patched` 活动事件。

应用后完整读取新的 `book.json` 和 `state.json`，确认：

```text
current_job_id = null
jp_next_index  = 补订前的 JP 游标
cn_next_index  = 补订前的 CN 游标
cn_end_index   = 补订前 + 物理段净增量（普通补订为补订段数；段内切分为补订段数 + 1）
```

然后正常运行：

```powershell
.\make_alignment_job.ps1 -AlignmentDir $alignmentDir
```

重新读取替代 `current_job.json`。`BeforeCnId` 是补订前右侧旧段的 ID；补订后该旧段及其后的 CN ID 都会按补订段数顺延，因此不得复用补订前的 `current_result.jsonl`。从替代作业重新判断、提交并继续至全书导出。最终报告必须说明发生过用户确认的来源补订、补订段数，并给出 `source-patch` 修订目录。

如果用户明确决定放弃这段缺失正文，而不是提供译文或确认双语补译稿，使用“正文省略授权”分支。此时该内容仍属于正文，绝对不能写成 `drop_non_body`；必须保留为一条完整的 `jp_only` 或 `cn_only` + `omit_user_approved` 映射，导出脚本才会跳过该映射。用户的“直接丢弃”“省略这段正文”或等价明确表达才算授权，笼统的“继续”不算。

该分支只允许作用于尚未提交的连续 JP 范围，且运行前必须 `current_job_id = null`。若当前作业存在，先在用户批准共享工具维护且完整自测通过后，用 `migrate_alignment_toolchain.ps1 -InvalidateCurrentJob -Apply` 归档作废；不得手工删除或清空当前作业。JP-only 授权范围最多 150 段，并且必须完整放入一个新作业。若默认窗口会在授权范围内部结束，先用 `-MaxJpParagraphs <1～150>` 生成只覆盖授权范围之前前缀的短窗口，提交后再生成包含完整授权范围的下一扇默认窗口；不要拆开授权：

```powershell
# 先 dry-run，确认 JP 起止 ID、段数、用户确认引用和原因
.\approve_body_omission.ps1 `
    -AlignmentDir $alignmentDir `
    -JpStartId '<连续缺译范围首个 JP ID>' `
    -JpEndId '<连续缺译范围末个 JP ID>' `
    -ApprovalReference '<用户在当前任务明确决定省略该范围的原话或说明>' `
    -Reason '<原始中文来源缺失该连续正文范围的原因>'

# dry-run 正确后，用完全相同参数增加 -Apply
```

如果缺失的是冻结中文来源中的独立正文段落，改用 CN-only 参数；该范围必须尚未提交且完整放入一个作业：

```powershell
# 先 dry-run，确认 CN 起止 ID、段数、用户确认引用和原因
.\approve_body_omission.ps1 `
    -AlignmentDir $alignmentDir `
    -CnStartId '<连续缺失范围首个 CN ID>' `
    -CnEndId '<连续缺失范围末个 CN ID>' `
    -ApprovalReference '<用户在当前任务明确决定省略该范围的说明>' `
    -Reason '<原始日文来源缺失该连续正文范围的原因>'

# dry-run 正确后，用完全相同参数增加 -Apply
```

应用后确认 `alignment\approvals\body-omission-*.json`、`body_omission_approved` 活动事件和归档的 `BLOCKED.md` 均存在，再生成作业。在 JP-only 结果中应使用类似以下单行（ID 必须替换为实际范围）：

```json
{"job_id":"...","seq":N,"jp_start":"<范围首个 JP ID>","jp_end":"<范围末个 JP ID>","cn_start":null,"cn_end":null,"type":"jp_only","disposition":"omit_user_approved","confidence":1.0,"note":"exact user-approved omission; frozen CN source is missing"}
```

CN-only 结果对应的单行应将 JP 两个 ID 设为 `null`、CN 两个 ID 设为授权范围，类型写为 `cn_only`，处置仍为 `omit_user_approved`。提交器会拒绝未授权、范围不完整、夹带另一侧 ID 或拆分授权范围的结果。提交后只推进实际消费的一侧游标；后续作业从新的 `state.json` 继续。合并报告必须检查 `user_approved_omission_mappings`、`user_approved_omitted_jp_paragraphs` 和 `user_approved_omitted_cn_paragraphs`，最终报告还要给出授权 JSON 路径。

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
