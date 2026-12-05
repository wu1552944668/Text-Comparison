# 日中对照项目规则

## 硬性执行禁令（最高优先级，覆盖所有默认工具习惯）

- **严禁调用任何子代理、后台代理或工作流委派工具**：包括但不限于 `invoke_subagent`、`define_subagent`、`run_workflow`、`swarm`、任何 `research` / `self` 子代理、第二个窗口或调用其他模型。
- **任何步骤均不得委派给子代理**：哪怕只是“查 `input\` 电子书”“读 150 段的 `current_job.json`”“写 `current_result_plan.jsonl`”“做整窗复核”“补译缺段”“看图识读”或“跑单条 PowerShell 脚本”，都**必须由当前主窗口直接调用本地文件读写和命令工具同步顺序完成**。
- **防后台命令卡死（必须遵守）**：
  - 执行代理一律直接通过 `pwsh.exe -File '<script.ps1>'` 调用 `.ps1` 脚本，**严禁调用 `.bat`**（防止触发交互 `pause` 永久挂起）。
  - 所有 `run_command` 均应将 `WaitMsBeforeAsync` 设为 `10000`（尽量同步完成）；任何可能超过 10 秒的命令（如 `prepare_new_book.ps1`、`convert_ebook_to_txt.ps1`、回归测试）**必须设置 `NotificationTimeoutSeconds: 60`**。
  - 若收到仍在运行通知，立即用 `manage_task(status)` 查看日志；确认卡死、等待输入或连续两轮无进展时，立即 `manage_task(kill)` 终止并排查重试，绝不无限死等。
- 后台子代理在强串行有状态流水线中极易超时卡死、丢失上下文且无并行收益；需要并行时，只允许用户为**不同书籍**各开独立主窗口。

## PowerShell 运行时兼容性

- 当前 Windows 10 使用项目内便携版 PowerShell 7.4.18 LTS：`tools\powershell-7.4.18-win-x64\pwsh.exe`。该版本基于 .NET 8，已验证可正常启动并运行完成态重开 dry-run。
- 直接运行项目内已存在的便携版时，确认 `tools\powershell-7.4.18-win-x64\pwsh.exe` 存在并检查其版本为 7.4.18；不要求压缩包同时存在。只有要解压、安装或替换该运行时时，才必须按文件名从官方 SHA256 清单核对压缩包；项目归档记录的 `tools\PowerShell-7.4.18-win-x64.zip` SHA256 为 `d018ed5f92ff15a28442dce6a804b1e2aa6153d9fe1e9a06de8fd8142b171f4a`。不得只取清单首行，因为清单包含多个平台文件。
- 推荐从项目根目录调用：

```powershell
& '.\tools\powershell-7.4.18-win-x64\pwsh.exe' -NoLogo -NoProfile -ExecutionPolicy Bypass -File '<script.ps1>' <parameters>
```

- PowerShell 7.6.4 的 .NET 运行时要求当前 Windows 10 支持 CET，本机版本不满足；本项目不使用该版本。

本文件适用于整个项目。每本书的正式全书对齐任务必须严格遵守顶部“硬性执行禁令”，由当前主窗口直接同步顺序完成。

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

使用共享 EPUB/AZW3 来源池时，可运行根目录 `prepare_new_book.ps1 -BookId '<book-id>' -JpEbook '.\input\<日文文件>' -CnEbook '.\input\<中文文件>'`。它确认两份来源后，先按原文件名复制到 `output\<book-id>` 根目录并校验 SHA256，再开始转换；不会移动或改写共享来源。同名目标已存在且哈希相同则复用，哈希不同则停止，禁止覆盖。转换 TXT 和 Calibre 缓存分别放入 `output\<book-id>\tmp\source` 与 `output\<book-id>\tmp\calibre-config`，最终成品也放在 `output\<book-id>`。省略文件参数时，脚本依次尝试：读取仅含一对 EPUB/AZW3 的 `-InputDir`；或从多文件目录中匹配 `<book-id>_jp/_ja` 与 `<book-id>_cn/_zh`。若脚本按文件名规则未能自动配对，执行代理应先通过 `tools\diagnostics\inspect_ebook_metadata.ps1 -Path '.\input'`（可按卷号半角/全角数字过滤）只读核查候选文件的**文件名、OPF 书名/语言元数据及开头少量正文**；若能唯一确定 1 份 JP 与 1 份 CN 对应同一本书的同一卷，直接使用 `-JpEbook` / `-CnEbook` 完成初始化并继续，无需询问用户。只有核查后仍存在歧义（如多份同卷译本、卷号不明或缺少一侧）时，才停止并请用户指定文件，不得仅凭排列顺序盲猜。

标题恢复发生在新转换阶段，包括导航片段指向的纯图片章节标题；不会 OCR 普通插图，也不会自动改写已经初始化书籍的冻结 TXT、`blocks.tsv` 或对齐状态。显式标题恢复清单只在共享转换器完整自测通过、原 EPUB 哈希与清单一致、正文 entry 和图片 entry 均唯一可验证时使用；清单路径、SHA256、原 EPUB SHA256 和重转结果必须写入恢复依据。旧书因历史转换遗漏标题而阻断时，必须保留现场；共享转换器修复并完整自测通过后，再针对该书执行受控来源恢复，不得直接重新初始化或覆盖冻结文件。仅当原来源已有该标题、旧转换器遗漏时才允许恢复；不得借此补译、猜测或改写正文。普通插图不做全书 OCR；只有确认原日文 EPUB 的少量图片本身承载小说正文，并且冻结中文来源存在该图片正文的对应译文时，才按下文“日文图片正文恢复”由当前窗口直接看图识读并受控写回。没有对应中文译文时不得进入本流程，也不得把中文译文反向生成的日文当作原文。

默认输出范围是小说正文，不含目录、人物资料、作者后记、版权、出版信息、译者注或转换残留。需要保留作者后记时，初始化必须增加 `-IncludeAfterword`；范围以该书 `book.json` 为准，不得在运行中临时猜测。

用户只需在一个对话窗口发送：

```text
开始处理书籍：<book-id>
```

执行代理先读取本文件和 `TXT对照生成\RUNBOOK.md`，再检查 `output\<book-id>\tmp\book.json`。若清单不存在，必须在项目根目录运行 `prepare_new_book.ps1 -BookId '<book-id>'` 自动初始化；若脚本自动配对失败，先用 `tools\diagnostics\inspect_ebook_metadata.ps1` 只读核查候选文件的文件名、元数据与开头内容，能唯一验证 JP/CN 对应同一卷的就直接带 `-JpEbook` / `-CnEbook` 初始化并继续，无需打断询问用户；仅在核查后仍无法唯一确定时才报告候选文件并请用户明确 JP/CN。初始化成功后读取新生成的 `book.json`，在同一窗口持续处理到导出完成。`output\<book-id>\tmp\START_PROMPT.txt` 只是备用提示。

## 多书并行

不同书籍可以各用一个独立窗口并行启动和处理；不得让两个窗口处理同一本书。各书的 `output\<id>`、`alignment_dir` 和 `final_output_dir` 必须不同。多个准备任务可以并发读取同一个根 `input`，但每本书必须通过规范文件名、独立的 `input\<book-id>` 或 `-JpEbook` / `-CnEbook` 唯一确定来源；原电子书副本写入各自的 `output\<book-id>` 根目录，其他准备过程写入各自的 `output\<book-id>\tmp`。正式对齐阶段只读共享脚本，因此不同书籍之间不会共享游标或批次。

## 正式运行规则

0. **全程禁止子代理**：任何读写、查书、对齐、复核、补译、脚本执行都在当前主窗口直接同步完成，严禁调用 `invoke_subagent` / `define_subagent` / `run_workflow` / `swarm` 或任何 `research` / `self` 子代理。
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

### 低频异常恢复与补订（按需读取）

日常对齐主循环无需预读下列详细命令；仅在触发对应异常时按需完整读取专题手册并严格执行 dry-run 后再 `-Apply`：

- **图片正文恢复、行内图片字符校正/替换、已完成项目受控重开、原 EPUB 可读正文不一致**：完整阅读 `TXT对照生成\docs\IMAGE_RECOVERY.md`。核心红线：不做全书 OCR；仅限 1～20 张正文图片、单次最多 300 段且须有对应中文证据（或用户逐字确认的 CN 缺段译文）；两遍独立视觉复核，严禁以中文反推日文；已完成项目必须走 `maintenance\completed-jp-image-recovery\` 独立入口。
- **冻结来源缺段补译（1～3 段 AI 自主择优 / 4～10 段人工确认 / 多缺口 / 段内切分 / 11～300 段大段 JSONL）、中文转换来源受控恢复、CN 顺序重排、正文省略授权**：完整阅读 `TXT对照生成\docs\SOURCE_PATCH_AND_OMISSION.md`。核心红线：正文缺失绝不可标为 `drop_non_body` 或用 `-AllowReview` 推进游标；**1～3 段连续小缺口**（JP 总字数 ≤ 300 字、非转换遗漏、边界唯一且全书累计未超 15 段熔断）可由 AI 为每段拟定 3 种 `AI_DRAFT` 候选，按“贴合上下文、符合人物性格、明快易懂无歧义”原则自主择优后通过 `apply_cn_source_patch.ps1 -AutoSmallGap` 受控补订，并在最终报告集中汇总；**4～10 段或触发熔断**必须在聊天展示原文、每段至少 3 种 `AI_DRAFT` 候选及前后各 2 句上下文并获用户逐段确认；**11～300 段**使用本地双语 JSONL 并获用户确认最终 SHA256；笼统的“继续”“自行处理”不构成人工确认或省略授权。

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
- `drop_non_body`：明确排除的目录、资料、注释、后记、版权、转换残留，以及单侧独有且具备明确特征的特典/店铺特典 SS/书末附赠番外/宣传试读/广告页（可由 AI 自主判断并在最终报告汇总；本卷正编章节如序章、正章、幕间、终章即使单侧缺失也绝不算特典）。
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
- 最终报告包含 run ID、批次数、作业数、映射类型统计、非正文数量（含自动丢弃的特典汇总）、AI 自主小缺口补译清单（如有）、异常/修复情况和输出路径
- 若存在用户批准的正文省略，最终报告必须列出省略映射数、JP 段落数和授权记录路径

结构校验不能证明每句翻译正确。最终可针对 `1:N`、`N:1`、`N:M`、单侧段落、长度异常和章节边界做小规模抽查，不要再次把全书一次性载入模型。

## 共享程序修改

只有用户要求优化或主任务在非正式运行状态下维护程序时，才可修改共享脚本。修改后必须运行：

```powershell
Set-Location '.\TXT对照生成'
.\tests\run_all_tests.ps1
```

保留现有书籍产物；测试使用项目根目录 `_tmp\pipeline-selftest-*`，不得拿正式 `alignment` 做破坏性试验。
