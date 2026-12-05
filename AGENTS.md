# 日中对照项目规则

## PowerShell 运行时兼容性

- 当前 Windows 10 使用项目内便携版 PowerShell 7.4.18 LTS：`tools\powershell-7.4.18-win-x64\pwsh.exe`。该版本基于 .NET 8，已验证可正常启动并运行完成态重开 dry-run。
- 直接运行项目内已存在的便携版时，确认 `tools\powershell-7.4.18-win-x64\pwsh.exe` 存在并检查其版本为 7.4.18；不要求压缩包同时存在。只有要解压、安装或替换该运行时时，才必须按文件名从官方 SHA256 清单核对压缩包；项目归档记录的 `tools\PowerShell-7.4.18-win-x64.zip` SHA256 为 `d018ed5f92ff15a28442dce6a804b1e2aa6153d9fe1e9a06de8fd8142b171f4a`。不得只取清单首行，因为清单包含多个平台文件。
- 推荐从项目根目录调用：

```powershell
& '.\tools\powershell-7.4.18-win-x64\pwsh.exe' -NoLogo -NoProfile -ExecutionPolicy Bypass -File '<script.ps1>' <parameters>
```

- PowerShell 7.6.4 的 .NET 运行时要求当前 Windows 10 支持 CET，本机版本不满足；本项目不使用该版本。

本文件适用于整个项目。每本书的正式全书对齐任务由一个用户创建并授权的窗口独立完成；不要在同一本书上创建第二个窗口、子任务、其他代理或调用其他模型。

## 项目结构

- 项目内长期复用的便携运行时和通用诊断工具统一放在根目录 `tools\`；不得再放入根目录 `_tmp\`。
- 共享转换入口：`convert_ebook_to_txt.ps1` / `.bat`
- AZW3 正式来源转换入口：`TXT对照生成\convert_azw3_to_epub.ps1`；转换 EPUB 必须与 AZW3 来源一起记录 `.azw3-conversion.json` 来源及输出哈希，原 AZW3 保持只读。
- 统一转换入口会从 NCX/EPUB3 导航恢复正文缺失的标题：既支持与 XHTML `<title>` 匹配的文件级标题，也支持导航 `#fragment` 精确指向、正文锚点仅含图片/SVG 且没有可读文本或 `alt` 的图片章节标题。片段目标和导航标题必须唯一，且正文尚未包含同名标题；同时继续删除日文 `rt`/`rp` ruby 注音。该逻辑与语言无关，不需要中日两套转换器。
- 个别旧转换遗漏、但原 EPUB 正文中确实存在的图片标题，可在共享转换器完整自测通过后，用绑定原 EPUB SHA256 的显式 `-TitleRecoveryMapPath` 清单隔离重转；清单只可声明正文 entry、图片 entry 和应恢复标题，禁止把人工翻译或推测文字伪装成来源恢复。已经初始化的书不得重新初始化，只可通过 `TXT对照生成\recover_cn_source_revision.ps1` 或日文受控恢复器写回并保留全部审计。
- 共享对齐程序：`TXT对照生成\*.ps1`
- 紧凑映射计划生成/确定性展开：`TXT对照生成\new_alignment_result_plan.ps1` / `expand_alignment_result_plan.ps1`
- 双语大段补译稿生成器：`TXT对照生成\new_cn_translation_draft.ps1`
- 日文图片正文识读稿生成器：`TXT对照生成\new_jp_image_transcription_draft.ps1`
- 用户确认的连续缺段补译工具：`TXT对照生成\apply_cn_source_patch.ps1`
- 中文转换来源受控恢复工具：`TXT对照生成\recover_cn_source_revision.ps1`
- 中文冻结来源连续段落受控重排：`TXT对照生成\reorder_cn_source_revision.ps1`
- 日文来源受控恢复工具：`TXT对照生成\recover_jp_source_revision.ps1`
- 已完成项目图片补录维护入口：`TXT对照生成\maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1`
- 已完成项目交付升级入口：`TXT对照生成\maintenance\completed-export-upgrade\upgrade_completed_export.ps1`；先 dry-run，用户明确批准的交付维护才可 `-Apply`，保留完成状态、批次和游标。
- 已完成项目中日双语图片正文恢复：`TXT对照生成\maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1` / `recover_bilingual_image_source_revision.ps1`
- 用户明确放弃缺译正文的受控授权工具：`TXT对照生成\approve_body_omission.ps1`
- 已完成书籍审计备份：`backup\completed-books\`；只读读取入口：`tools\read_completed_backup.ps1`。归档后的完成态书籍不再从活动 `output\<book-id>\` 继续运行。
- 详细运行手册：`TXT对照生成\RUNBOOK.md`
- 新书目录：`output\<book-id>\`
- 根目录 `input\` 是所有书共用的只读来源池；准备任务不得移动、改写或删除其中的文件。
- 每本书的 `tmp` 下必须有自己的 `input`、`working`、`alignment`、`book.json` 和 `START_PROMPT.txt`。其中 `input` 是冻结副本，`working` 和 `alignment` 是可恢复的正式状态；放入 `tmp` 不代表可随意删除。
- 书籍输出根目录只保留两本原始 EPUB/AZW3 和 `<book-id>_aligned.txt` 双语交付文件。转换 TXT、缓存、转换 EPUB 及登记、草稿、TSV、中文单语文件、报告和全部对齐审计均放入书级 `tmp`。导出辅助文件位于 `tmp\export`；项目级测试、诊断仍使用根目录 `_tmp`。
- 每本书确认来源后，把日文和中文 EPUB/AZW3 按原文件名复制到 `output\<book-id>\` 根目录，与最终成品共同保存；共享 `input\` 中的来源仍然只读且不得移动。
- 书籍级可重建中间文件：`output\<book-id>\tmp\`；项目级测试、诊断及一次性脚本：根目录 `_tmp\`。
- 不得把新书放进已完成书籍的目录，也不得删除或重新初始化已有 `alignment\state.json`。
- 测试脚本、一次性诊断脚本、临时补丁脚本和所有自测产物一律放入根目录 `_tmp`；不得散落在项目根目录、`TXT对照生成` 源码目录或书籍目录。正式运行期间不得创建一次性修复脚本。

## 新书准备

用户可以预先初始化，也可以直接发送短启动指令。已有两个转换后的 TXT 时，可运行：

```powershell
Set-Location '.\TXT对照生成'
.\new_alignment_book.ps1 -BookId '<简短唯一书名>' -JpTxt '<日文TXT绝对路径>' -CnTxt '<中文TXT绝对路径>'
```

使用共享 EPUB/AZW3 来源池时，可运行根目录 `prepare_new_book.ps1 -BookId '<book-id>' -JpEbook '.\input\<日文文件>' -CnEbook '.\input\<中文文件>'`。它确认两份来源后，先按原文件名复制到 `output\<book-id>` 根目录并校验 SHA256，再开始转换；不会移动或改写共享来源。同名目标已存在且哈希相同则复用，哈希不同则停止，禁止覆盖。转换 TXT 和 Calibre 缓存分别放入 `output\<book-id>\tmp\source` 与 `output\<book-id>\tmp\calibre-config`，最终成品也放在 `output\<book-id>`。省略文件参数时，脚本依次尝试：读取仅含一对 EPUB/AZW3 的 `-InputDir`；或从多文件目录中匹配 `<book-id>_jp/_ja` 与 `<book-id>_cn/_zh`。无法唯一配对时必须停止并请用户指定文件，不得按排列顺序猜测语言。

标题恢复发生在新转换阶段，包括导航片段指向的纯图片章节标题；不会 OCR 普通插图，也不会自动改写已经初始化书籍的冻结 TXT、`blocks.tsv` 或对齐状态。显式标题恢复清单只在共享转换器完整自测通过、原 EPUB 哈希与清单一致、正文 entry 和图片 entry 均唯一可验证时使用；清单路径、SHA256、原 EPUB SHA256 和重转结果必须写入恢复依据。旧书因历史转换遗漏标题而阻断时，必须保留现场；共享转换器修复并完整自测通过后，再针对该书执行受控来源恢复，不得直接重新初始化或覆盖冻结文件。仅当原来源已有该标题、旧转换器遗漏时才允许恢复；不得借此补译、猜测或改写正文。普通插图不做全书 OCR；只有确认原日文 EPUB 的少量图片本身承载小说正文，并且冻结中文来源存在该图片正文的对应译文时，才按下文“日文图片正文恢复”由当前窗口直接看图识读并受控写回。没有对应中文译文时不得进入本流程，也不得把中文译文反向生成的日文当作原文。

默认输出范围是小说正文，不含目录、人物资料、作者后记、版权、出版信息、译者注或转换残留。需要保留作者后记时，初始化必须增加 `-IncludeAfterword`；范围以该书 `book.json` 为准，不得在运行中临时猜测。

用户只需在一个对话窗口发送：

```text
开始处理书籍：<book-id>
```

执行代理先读取本文件和 `TXT对照生成\RUNBOOK.md`，再检查 `output\<book-id>\tmp\book.json`。若清单不存在，必须在项目根目录运行 `prepare_new_book.ps1 -BookId '<book-id>'` 自动初始化；若自动配对失败，只报告候选文件并请用户明确 JP/CN，不得自行猜测。初始化成功后读取新生成的 `book.json`，在同一窗口持续处理到导出完成。`output\<book-id>\tmp\START_PROMPT.txt` 只是备用提示。

## 多书并行

不同书籍可以各用一个独立窗口并行启动和处理；不得让两个窗口处理同一本书。各书的 `output\<id>`、`alignment_dir` 和 `final_output_dir` 必须不同。多个准备任务可以并发读取同一个根 `input`，但每本书必须通过规范文件名、独立的 `input\<book-id>` 或 `-JpEbook` / `-CnEbook` 唯一确定来源；原电子书副本写入各自的 `output\<book-id>` 根目录，其他准备过程写入各自的 `output\<book-id>\tmp`。正式对齐阶段只读共享脚本，因此不同书籍之间不会共享游标或批次。

## 正式运行规则

1. 先完整读取本文件和 `TXT对照生成\RUNBOOK.md`；按启动规则确保该书 `book.json` 存在并完整读取，再执行，不要只回复计划。
2. 只使用 `book.json` 指定的 `blocks_path` 和 `alignment_dir`。每次提交后以该目录的 `state.json` 为唯一进度来源。
3. 一次只读取 `current_job.json`。不得一次载入全书，也不得把正文复制进活动日志、说明文件或聊天总结。
4. AI 通常只写 ID 映射，正文由脚本从 `blocks.tsv` 回填。为减少连续 `1:1` 的机械录入，可以先用 `new_alignment_result_plan.ps1 -Apply` 创建绑定当前 state/job/blocks 哈希的 `current_result_plan.jsonl`，保留首行只读元数据，只填写后续 `zip_1to1` 或 `mapping` 记录，再用 `expand_alignment_result_plan.ps1` dry-run/`-Apply` 确定性展开成标准 `current_result.jsonl`。`zip_1to1` 只表示已经逐段语义确认的等长连续范围，不是按位置自动判断；展开后仍必须完整阅读所有配对。第一遍复核发现映射问题时，修改计划并重新展开，不能直接修改已绑定的结果；提交器会校验并归档计划、展开清单和结果哈希。直接写 `current_result.jsonl` 的旧流程继续兼容。冻结中文来源确认存在连续正文缺口时，用户可以明确确认具体译文后通过 `apply_cn_source_patch.ps1` 受控补订；也可以明确决定放弃该段译文后，通过 `approve_body_omission.ps1` 登记精确范围。原 EPUB 已有、旧转换器遗漏的单个连续中文标题或正文范围，只能在共享转换器修复并完整自测通过后隔离重转，再用 `recover_cn_source_revision.ps1` 写回；禁止借该入口人工补译。冻结中文 EPUB 与日文正文顺序唯一对应、但一个未提交的连续 CN 范围自身顺序错误时，只有用户明确批准精确范围与新顺序后，才可用 `reorder_cn_source_revision.ps1` 按原 EPUB 哈希和 XHTML entry 受控重排；该工具只移动既有段落，不改文字、段数、已提交前缀或游标，并归档旧来源、blocks、book/state 和重排证据。原日文 EPUB 的可读正文与冻结日文段落不一致时，只有确认唯一未提交 JP ID 和唯一 XHTML 正文段落后，才可用 `recover_jp_source_revision.ps1` 的受控替换模式修复；该模式必须逐字确认冻结旧文，并验证替换文在指定原 EPUB entry 中唯一存在。日文 EPUB 图片承载、转换 TXT 未收录的正文仍使用 `new_jp_image_transcription_draft.ps1` 和 `recover_jp_source_revision.ps1` 受控恢复。不得直接编辑来源、`blocks.tsv`、状态、草稿元数据或审批文件。
5. 正式窗口最多包含 150 个 JP 物理段。统一按完整窗口进行语义检查，不按“纯 `1:1`”与“非 `1:1`”拆成不同提交流程；不能因数量相同或候选位置相邻就假定 `1:1`。重点检查拆句、并句、章节边界、插入资料及窗口首尾。
6. 写入结果前至少核对：所有 `jp_required` 均覆盖一次、CN 只使用连续前缀、首尾语义对应、拆分/合并范围正确、正文没有被标成 `drop_non_body`。
   写入或展开出 `current_result.jsonl` 后、正式提交前，必须运行 `review_alignment_job.ps1` 生成 `current_semantic_review.jsonl` 和 `current_semantic_boundary.json`；计划展开器 `-Apply` 会自动完成这一步。对 `review_mode=holistic`，先完整检查整个窗口；普通 `1:1 + keep` 不必逐行填写 verdict。拆分、合并、单侧或其他非 `1:1 + keep` 记录必须在语义稿写简短 `review_note`。第一遍发现的问题全部登记到边界稿 `issues`，此时不得批准；一次修正计划或直接结果中的全部 ID/范围问题后，重新展开/生成复核稿并再次完整检查窗口。结果哈希变化后，复核器要求明确 `recheck_completed=true`。旧作业若未声明 `review_mode`，继续使用逐行 verdict 兼容流程。
   边界稿必须同时核对上一作业只读锚点、本作业第一条、本作业最后一条，以及下一组尚未消费的 JP/CN 上下文，并将 `head_checked`、`tail_checked`、`handoff_checked` 和整体模式下的 `window_checked` 明确设为 `true`。随后用最终两个文件的 SHA256 调用 `review_alignment_job.ps1 -Approve`；`commit_alignment_job.ps1` 会拒绝缺少批准、未清空问题、未完成纠正后复查、例外项缺说明、边界未确认或任何哈希失效的结果。
   复核发现当前未提交作业内错位时不得提交，直接修正结果或受控替换当前作业。若错位是在生成下一作业、核对交接边界时才暴露，最早可疑范围从上一已提交作业开始，立即按上一作业 job ID 受控回退；不得继续提交以观察偏移是否自行恢复。若能定位到更早的具体错误，则从实际最早受影响 job 回退。
7. `confidence` 必须反映实际把握，不能全书机械填写 `0.99`。`note` 应简短说明对应依据或结构异常，不得统一使用无信息量模板，也不得复制大段正文。
8. 共享脚本、`alignment_config.json`、本文件和运行手册在正式运行中只读。若工具链哈希不一致或发现脚本缺陷，保留现场并停止报告；不得边跑边修改校验器。只有用户明确批准维护且共享程序已通过完整自测后，才可运行 `migrate_alignment_toolchain.ps1 -Apply` 受控迁移。通常要求 `current_job_id` 为空；若唯一变化是 `make_alignment_job.ps1`，且不存在活动紧凑计划、展开清单或候选辅助文件，可增加 `-PreserveCurrentJob`，由迁移工具归档并校验当前 job/result 后原样保留。活动辅助文件绑定旧 state 哈希时不得保留，必须作废当前作业。提交器、公共校验器或其他核心文件变化时也不得保留当前作业；若此时已有未提交 current job，必须改用 `-InvalidateCurrentJob`，由迁移工具归档并作废该作业、保持游标和 job 编号不变，再生成同编号替代作业。不得手工清空作业或修改工具链哈希。
9. 不得手工编辑 `activity.jsonl` 或 `PROGRESS.md`。不要改写旧事件、raw 文件或已关闭批次来掩盖历史。
10. 如果发现错误已经进入已提交作业，先确定最早受影响的 job ID 和原因，然后自主运行 `reopen_alignment_from_job.ps1 -Apply`。该工具会归档受影响产物、恢复游标；随后从替代作业继续到全书完成。若真实的 `N:1` / `N:M` 映射跨越旧 JP 作业边界，回退后用 `make_alignment_job.ps1 -MaxJpParagraphs <1～150>` 把前一替代窗口结束在该映射首个 JP 段之前；提交不受影响的前缀后，由下一扇默认 150 段窗口完整处理该映射。任何正式窗口及单条 JP 映射都不得超过 150 段。不得直接改写 validated、批次报告、作业文件或游标，也不得编写一次性偏移脚本。
11. 普通校验错误按手册修正并重试。同一作业连续三次仍失败时写 `BLOCKED.md` 后停止。已经确认是冻结来源缺少正文的确定性问题时，不需要为了凑满三次而重复提交；按下文“冻结来源缺段”立即阻断并请求用户确认。`BLOCKED.md` 是阻断发生时的现场快照，不是高于本文件的永久禁令；用户批准共享工具维护且完整自测通过后，执行代理必须重新读取本文件、运行手册和工具参数。旧 `BLOCKED.md` 中已被新版规则取代的处置结论不得继续阻止合法恢复，正式补订工具会自动归档该旧记录。
12. 持续执行到合并和导出完成，不需要用户逐批确认。

### 日文图片正文恢复

本分支只处理“原日文 EPUB 的少量图片直接承载正文、冻结日文 TXT 没有这些文字，并且冻结中文来源存在对应译文”的情况。普通插图、装饰图、已有可读标题、漫画页、不能确定属于正文范围的图片，以及没有对应中文译文的图片均不进入本流程，也不启用全书自动 OCR。必须能确定 1～20 个 EPUB 图片 entry 的唯一阅读顺序、一个尚未提交的旧 `BeforeJpId` 插入点，以及一段尚未提交且明确对应图片正文的连续 CN 证据范围；一次恢复最多 300 个日文物理段，CN 证据也最多 300 段。边界不唯一、图片顺序不明、中文对应关系不明或超过限制时停止报告。缺失已进入未完成项目的提交历史时，先用普通受控回退恢复到最早受影响 job；项目已经完成并导出时，必须改用下文的独立完成态维护入口。

#### 已完成项目先受控重开

`state.json.completed=true` 时，普通迁移、图片识读和来源恢复工具都会拒绝，不能直接改状态或重新初始化。用户明确批准重开并已确定图片缺失最早影响的 job 后，只使用独立维护入口；该工具不与日常脚本混放：

```powershell
.\maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JobId '<最早受影响的已提交 job ID>' `
    -ApprovalReference '<用户明确批准重开已完成项目的说明>' `
    -Reason '<日文图片正文缺失及重开原因>' `
    -RestoreOutputFrom '<旧 output\<book-id> 目录；目标 output 不存在时必填>'

# dry-run 成功后原参数重跑，并增加：
# -Apply
```

dry-run 会在项目根 `_tmp\completed-reopen-preflight-*` 的影子副本中更新工具链并真实执行回退校验；影子副本只复制当前活动文件，不复制既有 `revisions`，结束后自动删除，正式项目不得变化。目标 `output\<book-id>` 不存在时，必须用 `-RestoreOutputFrom` 明确指定保存的旧输出目录；dry-run 只校验其交付及导出辅助文件哈希，`-Apply` 才复制目录。`-Apply` 随后在 `alignment\revisions\completed-reopen-*` 归档旧状态、清单、活动快照及 `output\<book-id>` 中的 `<book-id>_aligned.txt` 和 `tmp\export` 中的 `aligned.tsv`、`aligned_cn.txt`、`merge-report.json`，记录维护脚本和新旧工具链哈希，再调用正式回退器。只有回退成功且归档哈希一致后才删除输出目录中的过期交付及导出辅助文件；原 EPUB/AZW3、共享 `input` 和书级 `tmp` 不动。

应用后必须确认 `completed=false`、`current_job_id=null`、JP/CN 游标恢复到目标 job 提交前、job 编号等于目标 job，并存在 `completed_alignment_reopened_for_jp_image_recovery` 活动事件。此时不要先生成替代 job；立即按本节生成图片识读稿、恢复日文来源，再生成同编号替代作业。最终重新合并导出，并按完成标准报告完成态重开归档和图片恢复归档。

#### 已完成项目的行内图片字符替换

只有在图片恰好替代既有日文物理段落内部的单个字符、中文冻结来源存在对应译文、目标 JP/CN 位于同一条已完成 `keep` 映射，并且修订不改变任何段落数量、ID、索引、映射范围、批次边界或游标时，用户可明确批准保留全部旧批次。此时不使用完成态重开，也不得把整段图片正文插入工具用于字符替换；只使用本目录的行内维护入口：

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

逐图转录后只填写 `replacement.jsonl` 的 `new_text`，并重新打开图片做第二遍独立视觉核对。每项新文本必须只比旧文本多一个位于段落内部的图片字符；现有字符、标点和段落边界均不得变化。计算最终草稿 SHA256，先 dry-run，再以相同参数增加 `-Apply`：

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

恢复器必须归档旧来源、旧 blocks、旧状态、旧成品、旧合并结果、草稿和图片证据；逐项证明只是单字符插入，迁移冻结工具链，保持 `completed=true`、`current_job_id=null`、全部段落计数和游标不变，并逐文件确认所有 batch mapping/report 哈希不变。应用后自动重新合并导出并记录 `jp_inline_image_source_recovered`。任一目标需要删除、替换或移动现有字符，或任何段落、ID、索引、映射、批次、游标发生变化时，必须停止并改用完成态重开流程。

#### 中日两侧同时为图片的正文

如果确认同一正文页在日文和中文 EPUB 中都只有图片、两侧冻结 TXT 都缺少该页文字，且阅读顺序、唯一插入边界和一一对应关系明确，使用维护目录中的双语入口。它只适用于已完成项目重开后的未提交边界；普通插图、漫画页、边界不明或只有一侧有对应正文时禁止使用。先按上一节完成重开，再运行：

```powershell
.\maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1 `
    -AlignmentDir '<alignment_dir>' `
    -JpEpubPath '<output\\book-id 根目录日文 EPUB>' `
    -CnEpubPath '<output\\book-id 根目录中文 EPUB>' `
    -JpImageEntryPaths @('<JP 图片 entry 1>') `
    -CnImageEntryPaths @('<CN 图片 entry 1>') `
    -BeforeJpId '<图片正文之后的旧 JP ID>' `
    -BeforeCnId '<图片正文之后的旧 CN ID>'
```

草稿位于 `output\\<book-id>\\tmp\\jp-cn-image-recovery`。执行代理必须按页序分别转录两侧图片，并对两侧各做第二遍独立视觉核对；只能修改 JSONL 中的 `jp_paragraphs` 和 `cn_paragraphs`，不得以另一语言反推看不清的字符。复核后计算 JSONL SHA256，先 dry-run，再用同一参数增加 `-Apply` 调用 `recover_bilingual_image_source_revision.ps1`，并在 `ReviewReference` 记录两遍视觉核对。工具会同时重建两侧冻结 TXT 和 blocks、归档双语图片证据、保持已提交前缀与游标不变并追加 `bilingual_image_source_recovered` 事件；随后必须生成同编号替代 job、重新合并导出。双语恢复单次最多 20 个图片对、两侧各 300 个物理段。

若共享工具刚升级，先按本文件的工具链迁移规则处理。变化包含 `alignment_common.ps1` 或其他核心文件且存在未提交 current job 时，先运行 `migrate_alignment_toolchain.ps1 -InvalidateCurrentJob -Apply`；迁移保持 JP/CN 游标和 job 编号不变。迁移完成后创建识读稿：

```powershell
.\new_jp_image_transcription_draft.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -EpubPath '<output\book-id 根目录中的日文 EPUB 绝对路径>' `
    -ImageEntryPaths @('<EPUB 内图片路径 1>', '<EPUB 内图片路径 2>') `
    -BeforeJpId '<图片正文之后的第一个旧 JP ID>' `
    -CnEvidenceStartId '<对应中文译文首个 CN ID>' `
    -CnEvidenceEndId '<对应中文译文末个 CN ID>'
```

工具把图片按参数顺序提取到 `output\<book-id>\tmp\jp-image-recovery\<draft>\images`，把连续中文证据的 ID、段号、文本和哈希冻结进只读 `manifest.json`，并生成可填写的 `transcription.jsonl`。若 CN 证据不是有效的未提交连续范围，或 current job 存在时证据不完全位于 `cn_candidates`，工具会拒绝。每个图片恰好对应 JSONL 一行；只能修改该行的 `jp_paragraphs` 数组，其他字段、行数、图片顺序、manifest、图片文件和 EPUB 都不得修改。每个数组项必须是一段完整日文物理段落；按语义段落和原排版判断，不得把图片中的视觉折行机械拆段，也不得把多个原段落机械合并。

识读必须由处理本书的同一个窗口完成：先按图片页序逐图转录，再重新打开每张图片做独立的第二遍视觉核对，检查汉字、假名、标点、段落边界、跨页续接和漏行。中文对应内容只能用于检查覆盖范围、阅读顺序和明显漏段，不能作为日文字符来源，不能据中文补写图片中无法辨认的日文。第二遍仍有不可辨认字符或边界时停止并请用户确认，不得自行猜测。`ReviewReference` 必须简要记录两遍视觉核对已经完成及任何用户确认，不能只写“已检查”。

复核完成后计算 `transcription.jsonl` 的 SHA256。先 dry-run，确认插入数、唯一边界、JP/CN 旧内容不变以及未触及已提交前缀，再用完全相同的参数增加 `-Apply`：

```powershell
$draft = '<transcription.jsonl 绝对路径>'
$draftSha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $draft).Hash.ToLowerInvariant()

.\recover_jp_source_revision.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -ImageDraftPath $draft `
    -ReviewedDraftSha256 $draftSha256 `
    -ReviewReference '<逐图转录并完成第二遍视觉复核的具体说明>' `
    -Reason '<日文 EPUB 图片承载正文而转换 TXT 未收录>'

# dry-run 成功后原参数重跑，并增加：
# -Apply
```

恢复工具会重新校验 EPUB、EPUB 内图片、提取图片、manifest、草稿哈希和所有只读字段；把经确认的日文段落插入冻结日文来源并重建 blocks，同时保证全部旧 JP 段和全部 CN 段逐字不变。它会把旧来源、旧 blocks、状态、`BLOCKED.md`、识读证据和现有未提交 current job 归档到 `alignment\revisions\jp-source-recovery-*`，保持 JP/CN 游标、批次统计和 job 编号不变，并清空 current job。应用后必须确认 `jp_source_recovered` 活动事件、修订清单、增加后的 JP 总段数和 `current_job_id = null`，再运行 `make_alignment_job.ps1` 生成同编号替代作业；不得复用旧结果或重新处理已提交前缀。

### 冻结来源缺少一个或一组连续正文段落

只有同时满足以下条件，才可保留不受影响的已提交前缀并补订后继续：

- 缺失的是中文来源中的一个独立正文段落、一个连续缺口，或经用户明确授权同一事务处理的多个非连续连续组，不是普通拆句、并句、错译或内容范围问题。
- 已用左右相邻映射确认准确插入位置；每组缺失段必须是连续 JP ID，普通操作共用同一个旧 `BeforeCnId`。若用户明确批准多个缺口同一事务处理，各组必须处于同一未提交窗口、JP 与 CN 插入边界按相同顺序严格递增，每组边界各自唯一，所有组总计不超过 10 个 JP 段。若缺口确实位于一个未提交 CN 物理段内部，可以改用唯一 `SplitCnId`，但必须给出逐字符拼回该冻结段落的非空 `ExpectedCnPrefix` 和 `ExpectedCnSuffix`；此段内切分不与多缺口模式混用。
- 1～10 段使用命令参数补订。调用工具前，必须提供每个缺失段的准确日文原文、至少三种标为 `AI_DRAFT` 的中文译文候选，以及整个缺口之前两句和之后两句日文原文供用户判断；边界不足两句时提供该侧全部可用原文。用户必须在当前任务明确选定或修改并确认每一段最终中文文本。11～300 段使用本地双语 JSONL 补译稿，用户必须明确确认修改后的整份文件及其 SHA256。笼统的“继续”“自行处理”不视为译文确认。
- 默认每次处理一个连续缺口；不得把大缺口拆成多次小补订。用户明确授权且共享补订工具支持时，可以在同一受控事务中处理多个非连续缺口：每段仍须逐段确认最终译文，所有缺口必须位于同一未提交窗口、边界唯一且 JP/CN 顺序一致，合计最多 10 个 JP 物理段；事务须一次校验、一次归档、一次状态更新和一次审计事件。超过 300 个物理段落、转换器遗漏或无法确认唯一左右边界时停止报告。若现存 CN 段本身从半句开始、到半句结束，或检查发现相邻 JP 也缺译，必须扩大并重新确认真实连续缺口；不得把它伪装成只缺一个已确认 JP 的段内切分。
- 正式应用时缺口必须位于当前未提交游标。若缺口或此前错误省略已进入历史作业，先按最早受影响 job 受控回退；不受影响的更早前缀保留，不得重新初始化全书。

发现这种缺口时，立即执行以下行动：

1. 停止正式提交，不得把正文标为 `drop_non_body`，不得使用 `-AllowReview` 推进游标。
2. 检查当前作业的左右边界，并尽可能只读检查 `book.json.cn_input.source_path` 与冻结副本，判断是转换遗漏还是来源本身缺失。原始电子书含有该段时，停止并报告转换问题，不得用人工补译掩盖。
3. 来源本身确实只缺一个连续缺口时，1～10 段必须在聊天中给出每段 JP ID、准确日文原文和至少三种标为 `AI_DRAFT` 的中文候选，并附缺口整体之前两句、之后两句日文原文及左右 CN 边界摘要；边界不足两句时提供该侧全部可用原文。用户据此逐段选定、修改并确认最终译文后，才可调用补订工具。11～300 段不得把全文塞进聊天；按下文生成本地双语 JSONL，在同一个窗口分块填写和复核。`BLOCKED.md` 只记录 ID、边界、原因和所需确认，不复制大量正文。
4. 用户明确确认最终译文或最终 JSONL 哈希后，先不带 `-Apply` 运行补订工具进行 dry-run；只有 dry-run 通过才增加 `-Apply`。`ApprovalReference` 必须说明用户在当前任务中的确认方式；大段补译还必须包含用户确认的 SHA256，不能写成代理自行批准。
5. 应用后重新读取 `book.json` 和 `state.json`，确认 JP/CN 游标未变化、`current_job_id` 为空、存在 `cn_source_patched` 活动事件。普通边界补订的 CN 总段数增加补订段数；段内切分还会把原 CN 段拆成前后两段，因此净增量是“补订段数 + 1”。随后正常运行 `make_alignment_job.ps1` 生成同编号替代作业并继续，不需要重新处理已提交前缀。

通用命令如下；`BeforeCnId` 表示补订前位于缺口右侧的旧 CN 段，应用后该段及后续 CN ID 会顺延补订段数：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translation '<用户明确确认的一行中文译文>' `
    -ApprovalReference '<用户在当前任务中确认该文本或候选的说明>' `
    -Reason '<来源缺段的简短原因>'

# 连续多段共用一个插入点时，改用数组参数（最多 10 段）：
.\apply_cn_source_patch.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -ForJpIds @('<缺失 JP ID 1>', '<缺失 JP ID 2>') `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translations @('<用户确认译文 1>', '<用户确认译文 2>') `
    -ApprovalReference '<用户在当前任务中确认每段文本的说明>' `
    -Reason '<连续正文缺段的简短原因>'

# dry-run 成功后原参数重跑，并增加：
# -Apply
```

用户明确批准多个非连续缺口同一事务处理时，必须使用共享工具 `MultiGap` 参数集一次完成联合 dry-run 与一次 Apply：

```powershell
$patchGroups = @(
    [ordered]@{ for_jp_ids = @('<连续 JP ID 组>'); before_cn_id = '<该组唯一 CN 边界>'; translations = @('<逐段确认译文>') }
    [ordered]@{ for_jp_ids = @('<后续连续 JP ID 组>'); before_cn_id = '<后续唯一 CN 边界>'; translations = @('<逐段确认译文>') }
)
$patchGroupsJson = ConvertTo-Json -InputObject $patchGroups -Depth 8 -Compress
.\apply_cn_source_patch.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -PatchGroupsJson $patchGroupsJson `
    -ApprovalReference '<用户确认所有最终译文及同事务处理的说明>' `
    -Reason '<冻结中文来源存在多个非连续正文缺口>'

# dry-run 成功后以完全相同参数增加 -Apply；所有缺口只会生成一份来源修订和一个 cn_source_patched 事件。
```

缺口位于一个 CN 物理段内部时，命令参数方式仅限 1～10 个连续完整 JP 段，使用精确切分参数代替 `BeforeCnId`；11～300 段或包含首个 JP 段后半部分的大段缺口使用下文的内部双语稿分支：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -Translation '<用户明确确认的一行中文译文>' `
    -SplitCnId '<包含缺口的未提交 CN ID>' `
    -ExpectedCnPrefix '<缺口左侧必须原样保留的完整前缀>' `
    -ExpectedCnSuffix '<缺口右侧必须原样保留的完整后缀>' `
    -ApprovalReference '<用户确认译文和物理边界的说明>' `
    -Reason '<来源在一个 CN 物理段内部缺失正文>'

# 多个连续 JP 段改用 -ForJpIds 和 -Translations；dry-run 后再增加 -Apply。
```

工具要求 `ExpectedCnPrefix + ExpectedCnSuffix` 逐字符等于 `SplitCnId` 的冻结正文，且两部分均非空；应用后顺序固定为“原前缀 / 确认译文 / 原后缀”。不得猜测分割文本，也不得用此模式删除或改写已有中文。

该工具会验证冻结输入和 blocks 哈希、未提交边界、JP 全文不变、CN 前缀不变以及 CN 后缀仅按记录的物理段净增量顺延；随后在 `alignment\revisions\source-patch-*` 归档旧输入、旧 blocks、旧状态、清单和被作废的当前作业，更新 `book.json`/`state.json` 哈希并追加活动事件。任一条件不满足时不得手工绕过，保留现场并报告。

#### 11～300 段：本地双语 JSONL 补译稿

大段缺口开始前必须确保工具链已迁移、`current_job_id` 为空，且 JP/CN 游标分别位于缺口首段和旧 `BeforeCnId`。如果范围已经以省略映射提交，先用 `reopen_alignment_from_job.ps1 -Apply` 回退到最早受影响作业；旧省略授权和回退文件保留为历史审计，但替代作业不再使用 `omit_user_approved`。

```powershell
.\new_cn_translation_draft.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JpStartId '<连续缺口首个 JP ID>' `
    -JpEndId '<连续缺口末个 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>'
```

生成位置固定在 `output\<book-id>\tmp\bulk-translation\`。JSONL 每行同时保存只读的 `jp_id`、`jp_index`、`jp_sha256`、`jp_text` 和可填写的 `cn_translation`；执行代理和用户只能修改 `cn_translation`，不得修改日文、ID、哈希、run 元数据、插入边界或 `translation_origin`。应按可控字符量分块翻译，但所有结果保存在同一份文件；完成后检查每行均为单个非空中文物理段落，再报告文件路径和 SHA256，等待用户修改并明确确认该最终哈希。

确认后先 dry-run，再以完全相同的参数增加 `-Apply`：

```powershell
.\apply_cn_source_patch.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -DraftPath '<最终双语 JSONL 绝对路径>' `
    -ApprovedDraftSha256 '<用户明确确认的 64 位 SHA256>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -ApprovalReference '<用户在当前任务确认该路径和 SHA256 的说明>' `
    -Reason '<来源连续缺失正文及采用补译稿的原因>'

# dry-run 成功后原参数重跑，并增加：
# -Apply
```

工具只接受 11～300 段、当前双游标处的单一连续缺口，并逐行核对日文原文及哈希。应用时将经确认的原始 JSONL 原样归档为 `alignment\revisions\source-patch-*\approved-translation-draft.jsonl`，记录其 SHA256，再一次性插入全部译文和顺延旧 CN ID。不得按 10 段拆分、不得在用户确认后继续改稿；文件变化会导致哈希拒绝，必须重新请用户确认新哈希。

#### 11～300 段：一个 CN 段内部的双语补译稿

此分支处理同一未提交 CN 物理段的两端已有译文、中间缺失连续日文正文的情况，范围按涉及的 JP 物理段计数，最多 300 段。可以只缺首个 JP 段的后半部分；其后的 JP 段必须完整缺译，末段不能只有部分缺译。边界必须唯一，原 EPUB 本身缺译，不得用于转换遗漏、普通错译或改写已有中文。发现相邻 JP 也缺译必须一次扩大真实缺口，不得拆成多次小补订。

必须先回退最早受影响的已提交作业并完成工具链迁移，保持 `current_job_id=null`。本分支允许缺口位于当前游标之后的未提交范围，不必先提交不受影响的前缀。生成器只读检查 JP/CN 均未提交、CN 两端精确拼回旧段、首个 JP 前缀精确匹配并留下非空缺失片段：

```powershell
.\new_cn_translation_draft.ps1 `
    -AlignmentDir '<alignment_dir>' `
    -JpStartId '<首个涉及缺译的 JP ID>' `
    -JpEndId '<最后一个完整缺译的 JP ID>' `
    -SplitCnId '<包含缺口的未提交 CN ID>' `
    -ExpectedCnPrefix '<原样保留的中文前缀>' `
    -ExpectedCnSuffix '<原样保留的中文后缀>' `
    -ExpectedJpPrefix '<首个 JP 中已经译出的精确前缀；首段完整缺译时省略>'
```

生成 `cn-internal-translation-draft-jp-*.jsonl` 及其 `.manifest.json`。清单与草稿元数据均只读，清单 SHA256 绑定在每行草稿中。`jp_text` 是完整冻结原文，`jp_excerpt` 才是该行需要补译的原文；首行只译精确前缀之后的片段，其余行译完整物理段。只可填写 `cn_translation`，不得修改任何原文、片段、行数、顺序、边界、元数据或清单。逐行复核后请用户明确确认整份最终 JSONL 及其 SHA256；批准维护或笼统的“补译”不等于批准最终译文。

用户确认后，使用 `apply_cn_source_patch.ps1 -DraftPath <稿件> -ApprovedDraftSha256 <用户确认哈希> -SplitCnId <旧CN> -ExpectedCnPrefix <原前缀> -ExpectedCnSuffix <原后缀> -ApprovalReference <本任务的用户确认> -Reason <真实缺口说明>`，先 dry-run，再以同一参数增加 `-Apply`。

工具必须校验清单、草稿只读字段、原文和片段、全部 JP 不变、CN 两端原样保留及旧 CN 后续内容仅顺延。一次事务插入全部补译，CN 净增量为“稿件行数 + 1”，游标、已提交批次和 job 编号不变。归档草稿、清单、旧来源/blocks/状态，并记录 `internal_bulk_translation_draft` 模式、清单哈希及日文片段哈希；活动事件不得含大段正文。需要撤销时仍使用正式 `-RestoreRevisionDir` 入口。补订后生成同编号替代作业，重新语义对齐；首个 JP 可对应中文前缀与补译片段，末尾中文后缀应留给其真实对应 JP。

### 用户明确放弃冻结来源缺失的正文译文

用户可以明确决定最终成品不收录某个冻结来源缺失的连续正文范围。此决定不是 `drop_non_body`：原文仍是小说正文，必须以精确的 `jp_only` 或 `cn_only` + `omit_user_approved` 留在合并映射和审计记录中，导出时才跳过该映射。不得把笼统的“继续”“自行处理”解释成放弃；用户必须明确表达“丢弃”“省略”或等价决定，并且已确认对应的另一侧冻结来源确实缺失该连续范围。

执行前必须确保范围尚未提交且 `current_job_id` 为空。若当前作业存在，只有在用户批准相关共享工具维护且完整自测通过后，才可先用 `migrate_alignment_toolchain.ps1 -InvalidateCurrentJob -Apply` 归档作废；不得为了登记授权手工删除作业。随后先 dry-run，再应用：

```powershell
.\approve_body_omission.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JpStartId '<连续缺译范围首个 JP ID>' `
    -JpEndId '<连续缺译范围末个 JP ID>' `
    -ApprovalReference '<用户在当前任务明确决定丢弃该范围的说明>' `
    -Reason '<原始中文来源缺失的简短原因>'

# dry-run 核对范围后原参数重跑，并增加：
# -Apply
```

如果缺失的是冻结中文来源中的独立正文段落，改用精确的 CN-only 范围：

```powershell
.\approve_body_omission.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -CnStartId '<连续缺失范围首个 CN ID>' `
    -CnEndId '<连续缺失范围末个 CN ID>' `
    -ApprovalReference '<用户在当前任务明确决定丢弃该范围的说明>' `
    -Reason '<原始日文来源缺失该连续正文范围的原因>'

# dry-run 核对范围后原参数重跑，并增加：
# -Apply
```

授权工具会校验 run ID、blocks 哈希、未提交边界和同侧已有授权不重叠，写入 `alignment\approvals\body-omission-*.json`、追加 `body_omission_approved` 事件并归档旧 `BLOCKED.md`。JP-only 授权范围最多 150 段；之后必须生成一个包含整个授权范围的作业。若默认窗口会在授权范围内部结束，先用 `make_alignment_job.ps1 -MaxJpParagraphs <1～150>` 生成只覆盖授权范围之前不受影响前缀的短窗口，提交后再生成下一扇默认窗口；禁止拆分授权范围或突破 150 段上限。结果中该范围必须精确写成一条 `jp_only` 或 `cn_only` + `omit_user_approved`，不得附加另一侧 ID。提交器会拒绝未授权、范围不完全一致或伪造的省略。最终报告必须单独说明 `user_approved_omission_mappings`、`user_approved_omitted_jp_paragraphs` 和 `user_approved_omitted_cn_paragraphs`；这类省略不计作 `review`，也不计作非正文。

历史回退示例：

```powershell
.\reopen_alignment_from_job.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JobId 'batch-0003-job-000018' `
    -Reason '发现该作业中存在一处分段，后续映射发生偏移。' `
    -Apply
```

回退后必须读取新的 `state.json`，确认 `current_job_id` 为空，再正常运行 `make_alignment_job.ps1`。若旧边界切断真实拆并映射，使用 `-MaxJpParagraphs <1～150>` 缩短前一替代窗口，使其结束在该映射之前；提交该前缀后再由下一扇默认窗口完整覆盖拆并范围。不得使用额外 JP 参数突破 150 段上限。只有无法确定最早受影响作业、单条映射本身超过 150 段、回退工具失败，或涉及输入/共享工具变化时才停止报告。

用户批准共享工具维护后，旧运行不得直接使用新脚本。先确认完整自测通过、当前作业为空，再执行：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -Reason '<用户批准的维护原因>' `
    -Apply
```

迁移会在本书 `alignment\revisions` 归档迁移前 `state.json`、记录新旧工具链并追加 `toolchain_migrated` 事件，不得删除该记录。迁移成功后再生成替代作业；已提交的旧批次保持不变。

如果升级发生时已有尚未提交的 current job，且迁移报告确认唯一变化为 `make_alignment_job.ps1`，不得恢复旧共享脚本。使用：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -Reason '<用户批准的维护原因>' `
    -PreserveCurrentJob `
    -Apply
```

迁移前后必须确认 current job ID、`current_job.json` 哈希和已有 `current_result.jsonl` 哈希不变；随后可直接提交该作业。迁移工具发现 state/job/result 在准备期间变化时会中止，不得绕过。

如果升级发生时已有尚未提交的 current job，且变化包含 `alignment_common.ps1`、提交器、公共校验器或其他核心文件，该 current job 不能保留。用户已批准维护且完整自测通过后，使用：

```powershell
.\migrate_alignment_toolchain.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -Reason '<用户批准的核心工具维护原因>' `
    -InvalidateCurrentJob `
    -Apply
```

`-InvalidateCurrentJob` 只适用于未提交作业：迁移工具会校验并归档 `state.json`、current job/result、`jobs`/`results`/`validated` 中属于该 job 的文件，保持 JP/CN 游标、批次统计和 job 编号不变，清空 `current_job_id`，记录 `invalidated_current_job=true`。应用后重新读取状态与修订清单，确认活动 current job 文件已移除，再运行 `make_alignment_job.ps1` 生成同编号替代作业。不得复用归档的旧结果。

## 内容范围

- `keep`：属于 `book.json` 约定范围且语义对应的内容。
- `drop_non_body`：明确排除的目录、资料、注释、后记、版权或转换残留。
- `review`：正文缺失、疑似错译、无法确认或单边正文。正式提交不接受遗留 `review`。
- `omit_user_approved`：原文属于正文，但一侧冻结来源缺失且用户明确决定最终省略；只能匹配正式授权文件中的精确 JP-only 或 CN-only 范围。
- 作者后记是否保留只由 `book.json.include_afterword` 决定。
- 章节标题属于正文结构，通常随相邻正文保留；目录中的标题列表属于非正文。

## 完成标准

- `state.json.completed=true`
- `merge-report.json.valid=true`
- `review_mappings=0`
- JP/CN ID 覆盖初始化范围
- `book.json.final_output_dir\tmp\export\aligned.tsv` 和 `book.json.final_output_dir\<book-id>_aligned.txt` 存在且非空
- `PROGRESS.md` 为 `export_complete`，或后续审计完成后的 `audit_complete`
- 导出必须绑定当前有效合并、活动批次和成功合并事件哈希；完成判断必须核对成功导出事件及成品哈希。诊断 `-AllowReview` 只写 `tmp\export\diagnostic-*`，不得改正式交付或标记正式导出完成。
- 导出先在 `tmp` 暂存并完成核验，再保存旧版并发布；失败必须保留或回滚旧成品，归档与回滚清单位于 `tmp\export\history`。普通回退必须归档退役正式交付和辅助文件。
- 最终报告包含 run ID、批次数、作业数、映射类型统计、非正文数量、异常/修复情况和输出路径
- 若存在用户批准的正文省略，最终报告必须列出省略映射数、JP 段落数和授权记录路径

结构校验不能证明每句翻译正确。最终可针对 `1:N`、`N:1`、`N:M`、单侧段落、长度异常和章节边界做小规模抽查，不要再次把全书一次性载入模型。

## 共享程序修改

只有用户要求优化或主任务在非正式运行状态下维护程序时，才可修改共享脚本。修改后必须运行：

```powershell
Set-Location '.\TXT对照生成'
.\tests\run_pipeline_tests.ps1
```

保留现有书籍产物；测试使用项目根目录 `_tmp\pipeline-selftest-*`，不得拿正式 `alignment` 做破坏性试验。
