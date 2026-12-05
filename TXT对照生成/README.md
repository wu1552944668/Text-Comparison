# TXT 对照生成

目标是把日文原文和中文译文整理为稳定、可校验的逐段对照文件。AI 只决定 ID 映射，最终正文始终从 `blocks.tsv` 回填。

## 1. 准备输入

根目录 `.bat` 入口统一使用项目便携版 PowerShell 7.4.18 并校验版本，不再回退到 Windows PowerShell 5.1。

把一对 UTF-8 TXT 放入 `input\`：

- 日文：`xxx_jp.txt` 或 `xxx_ja.txt`
- 中文：`xxx_cn.txt` 或 `xxx_zh.txt`

输入应由根目录的 `convert_ebook_to_txt.ps1` 生成。转换器统一删除 ruby 注音、禁用固定宽度折行，并从 NCX/EPUB3 导航恢复正文缺失的匹配 XHTML 标题及导航片段精确指向的纯图片章节标题。图片标题使用导航文字，不对普通插图做 OCR。

### 推荐：为新书创建独立运行目录

```powershell
.\new_alignment_book.ps1 `
    -BookId 'book-02' `
    -JpTxt 'C:\path\book-jp.txt' `
    -CnTxt 'C:\path\book-cn.txt'
```

需要把作者后记也纳入输出时增加 `-IncludeAfterword`。脚本会在 `output\book-02` 下复制输入、生成 blocks、初始化独立 alignment，并生成：

- `tmp\book.json`：本书路径、输入哈希、正文范围和 run ID
- `tmp\START_PROMPT.txt`：备用启动提示词；也可直接发送 `开始处理书籍：<book-id>`

同名 Book ID 已存在时脚本会拒绝运行，不会覆盖旧书。`output\<book-id>` 根目录只保留两本原始电子书和 `<book-id>_aligned.txt`，全部过程文件归入 `tmp`；直接从 TXT 初始化时，TXT 只作为 `tmp` 内的过程来源保存。

根目录 `prepare_new_book.ps1` 是一键准备入口：它从共享 `input` 读取一对 EPUB/AZW3，确认后先按原文件名复制到本书 `output\<book-id>` 根目录并校验哈希，再把转换 TXT 和 Calibre 缓存放入 `output\<book-id>\tmp`，最后初始化本书对齐目录。共享来源不会被移动；同名目标内容不同时拒绝覆盖。输入目录恰好两份电子书时自动使用；多书共存时匹配 `<book-id>_jp/_ja` 与 `<book-id>_cn/_zh`，也可用 `-JpEbook` / `-CnEbook` 或 `-InputDir input\<book-id>` 明确选择。若用户直接发送 `开始处理书籍：<book-id>` 且清单尚不存在，执行代理会先运行该入口，再在同一窗口继续。

## 2. 手工生成稳定段落 ID

```powershell
.\make_blocks.ps1
```

输出 `working\blocks.tsv`。规则是一个非空原始段落对应一个 ID，不按标点或长度拆句。

## 3. 本地对齐流程

正式全书运行由用户创建并授权的一个窗口完成。启动前完整阅读 `RUNBOOK.md`；执行过程中用 `QUICK_CHECKLIST.md` 快速核对主循环和异常分流。

主要脚本：

| 文件 | 作用 |
|---|---|
| `init_alignment.ps1` | 初始化来源哈希、范围、JP/CN 游标和批次状态 |
| `rebase_alignment_paths.ps1` | 项目移动到新工作区后，dry-run/Apply 受控重定位 `book.json`、`state.json` 和工具链路径；不改写来源、blocks、映射或游标 |
| `new_alignment_book.ps1` | 安全创建每本书独立目录、清单、初始状态和启动提示词 |
| `new_cn_translation_draft.ps1` | 为 11～300 段连续缺译生成带日文原文和逐段哈希的本地双语 JSONL 草稿 |
| `new_jp_image_transcription_draft.ps1` | 对确认承载正文且已有中文译文的日文图片，冻结页序、哈希、插入边界和连续 CN 证据，生成仅允许填写 `jp_paragraphs` 的识读稿 |
| `apply_cn_source_patch.ps1` | 对 1～10 段做边界插入或受控 CN 段内切分补订，或按用户确认的 JSONL SHA256 原子导入 11～300 段补译 |
| `recover_jp_source_revision.ps1` | 校验视觉识读稿及 EPUB/图片证据，受控恢复日文来源，并归档作废现有未提交作业 |
| `maintenance\completed-jp-image-recovery\new_bilingual_image_transcription_draft.ps1` | 完成态重开后，为中日两侧均为正文图片的页面生成双语图片证据和 JSONL 草稿 |
| `maintenance\completed-jp-image-recovery\recover_bilingual_image_source_revision.ps1` | 用户确认双语草稿后，同时受控恢复 JP/CN 来源、blocks 和审计归档 |
| `make_alignment_job.ps1` | 生成带只读锚点、JP 窗口和 CN 候选缓冲的当前作业；新作业默认最多 150 个 JP 段并使用 `holistic` 复核，会按历史 CN/JP 消耗比扩张候选窗口；`-ReplaceCurrent` 继承当前 JP 窗口和复核模式，候选耗尽后自动按 25 段扩张 CN（最多 300 段）；`-MaxJpParagraphs 1..150` 可用于受控缩短 JP 窗口，`-MaxCnTailParagraphs 1..1000` 可用于按完整 CN-only 授权边界缩短 `cn_tail` 窗口；`-ExtraJpParagraphs` 仅保留给冻结的旧式 `max_jp_paragraphs=0` 作业且仍受 150 段硬上限约束 |
| `new_alignment_result_plan.ps1` | 创建绑定当前 run/state/job/blocks 哈希的 `current_result_plan.jsonl` 首行元数据；用于以 `zip_1to1` 和 `mapping` 压缩重复 ID 录入，不判断语义 |
| `expand_alignment_result_plan.ps1` | 校验计划覆盖、顺序、类型、等长 zip 和 CN 连续前缀，确定性展开标准 `current_result.jsonl`，绑定 plan/result/expander 哈希并自动生成整窗复核稿；不批准、不提交 |
| `new_alignment_candidate_draft.ps1` | 只读分析当前 normal 作业，生成带 `risk_index`/`risk_summary` 的 `current_candidate_draft.json`；标出局部偏移、极端长度、句末形状、低结构分数、未配对候选和候选尾部，风险索引不能授权跳读 |
| `materialize_alignment_candidate.ps1` | 在候选草稿哈希仍匹配且窗口低风险时，生成独立的 `current_candidate_result.jsonl`；记录保持 `disposition=review`、`confidence=0`，不能直接提交 |
| `show_alignment_next_action.ps1` | 只读检查状态、紧凑计划/展开绑定、当前作业和复核文件，输出当前唯一下一步，减少手工判断和误操作 |
| `submit_alignment_job.ps1` | 完整窗口复核完成后自动计算最终哈希、批准并提交；高风险边界、未清空问题或遗漏的纠正后复查会被拒绝 |
| `commit_alignment_job.ps1` | 校验 JSONL；通过后原子提交映射并推进游标 |
| `reopen_alignment_from_job.ps1` | 归档目标作业及后续产物，恢复游标后允许自主重做 |
| `migrate_alignment_toolchain.ps1` | 用户批准维护后归档旧状态、记录新旧哈希并迁移未完成运行 |
| `merge_alignment_batches.ps1` | 合并所有逻辑批次并检查全局覆盖、顺序和来源哈希 |
| `export_aligned_txt.ps1` | 从 `blocks.tsv` 回填正文并导出 TSV/TXT |
| `alignment_config.json` | 单窗口与单逻辑批次上限 |
| `tests\run_pipeline_tests.ps1` | 不调用 AI 的端到端流程自测 |

为兼容冻结的旧运行配置文件仍保留 50 段基础值；生成器的新作业默认直接使用 `MaxJpParagraphs=150` 和 `ReviewMode=holistic`，最多读取 150 个 JP 物理段，并按窗口规模自动扩展 CN 候选区。旧作业缺少这些字段或明确使用旧值时仍走兼容校验，裸 `-ReplaceCurrent` 会继承原设置而不会无意切换流程。每 6 个作业、300 个 JP 段或约 90,000 输入字符关闭一个磁盘逻辑批次；同一个对齐窗口随后继续下一批。

生成 `current_job.json` 后，`new_alignment_candidate_draft.ps1` 可作为可选风险索引。它把局部偏移、极端长度比、句末形状不一致、低结构分数、未配对 JP/CN 和候选尾部写入 `risk_index`，用来决定优先检查位置。现有 `one_to_one_fast`、`mixed_review`、`manual` 只保留为兼容的内部结构分组标签，不构成两套窗口流程，也不能授权跳读；草稿中的分数和位置配对不代表语义正确。

风险索引会对每个位置尝试前后两段中文候选；邻近位置结构分数明显更高时标记 `local_offset_risk`。窗口默认每 8 段保留一个兼容保护点。`materialize_alignment_candidate.ps1` 仍可生成独立候选结果，但该文件始终是 `review`/零置信度记录，只是机械录入辅助，必须完整阅读窗口后再写入正式计划/结果。

正式结果推荐使用紧凑计划：先由 `new_alignment_result_plan.ps1 -Apply` 创建只读元数据行，再填写 `zip_1to1`（已经逐段确认的等长连续范围）和 `mapping`（拆并/单侧等显式范围）。`expand_alignment_result_plan.ps1 -Apply` 只按 ID 确定性展开，不推断语义，并立即生成原有整窗复核稿。发现问题时修改计划并重新展开；提交器会验证并归档计划、展开清单和最终结果的哈希。直接写 `current_result.jsonl` 的旧流程继续兼容。

## 4. 映射格式

每行 JSONL：

```json
{"job_id":"batch-0001-job-000001","seq":1,"jp_start":"xxx_jp-0001","jp_end":"xxx_jp-0001","cn_start":"xxx_cn-0001","cn_end":"xxx_cn-0002","type":"1:N","disposition":"keep","confidence":0.99,"note":"中文拆为两段"}
```

`type`：`1:1`、`1:N`、`N:1`、`N:M`、`jp_only`、`cn_only`、`unresolved`。

`disposition`：

- `keep`：正文映射，参与导出。
- `drop_non_body`：目录、版权、人物资料、作者后记、注释或转换残留。本项目的“正文”指小说正文；如需保留后记，应在运行前明确改变该口径。
- `review`：正文疑似缺失或不能确认；正式提交默认拒绝。
- `omit_user_approved`：原文属于正文，但一侧冻结来源缺失且用户明确决定最终省略；只能由 `approve_body_omission.ps1` 登记精确 JP-only 或 CN-only 范围后使用，导出时跳过并在合并报告单独统计。

语义复核稿生成前会先做结构预检，提前检查字段、ID、连续区间、顺序、重复、核心覆盖、类型一致性、置信度和候选边界；预检失败不会生成可编辑的复核稿。`holistic` 模式先检查完整窗口，发现问题后集中修改全部 ID/范围问题并重新生成复核稿；结果哈希变化后必须完成第二次完整窗口复查。拆并、单侧和其他例外记录仍须有逐项说明。提交器仍会再次检查这些条件作为最终防线。失败时游标不变；同一作业、同一结果哈希和同一错误签名连续失败三次会自动写入 `alignment\BLOCKED.md` 并拒绝继续重试。修正后用 `make_alignment_job.ps1 -ReplaceCurrent` 生成替代作业，旧阻断记录会自动归档。
新初始化的任务还会冻结核心工具链哈希；正式运行期间共享脚本发生变化时，作业生成、提交、合并和导出都会拒绝继续。

若后来发现错误已经进入历史作业，应使用 `reopen_alignment_from_job.ps1 -Apply` 从最早受影响 job 回退并重做。旧 JP 边界切断 `N:1` / `N:M` 时，用 `-MaxJpParagraphs 1..150` 缩短前一替代窗口，使它结束在真实映射之前；提交该前缀后，由下一扇默认窗口完整处理拆并范围。任何正式窗口和单条 JP 映射都不能超过 150 段。回退是可恢复操作：被替代的文件保存在本书 `alignment\revisions`，原活动事件不会删除。禁止直接修改历史映射或临时编写偏移脚本。

未完成运行遇到经用户批准的共享工具升级时，使用 `migrate_alignment_toolchain.ps1 -Apply`，归档迁移前状态并追加审计事件。通常要求没有当前作业；若唯一变化是 `make_alignment_job.ps1`，且不存在绑定旧 state 哈希的 `current_result_plan*`/`current_candidate*` 辅助文件，可用 `-PreserveCurrentJob` 原样保留已经落盘的 job/result。辅助文件存在、提交器或公共校验器变化时都会拒绝保留，必须用受控作废分支；不能用恢复旧共享脚本或手工改哈希代替。

所有脚本操作自动写入：

- `alignment\activity.jsonl`：机器可审计事件，包括游标、作业、错误、重试、类型统计和文件哈希。
- `alignment\PROGRESS.md`：方便用户或后续检查任务快速查看的当前进度快照。
- `alignment\PROGRESS_INDEX.json`：可重建的 mapping 统计索引；按批次文件指纹复用未变化统计，只重新扫描新增或变化文件。

这些文件不保存正文，也不应手工修改。增量索引损坏或缺失时会自动重建，不是游标或映射的权威来源。对于用户明确放弃的冻结正文缺口，不得伪装成 `drop_non_body`；应先完成正文省略授权，再由提交器和导出器按审计规则处理。

少量普通转换无法提取的日文图片正文不启用全书 OCR。只有图片确认承载正文且冻结中文来源存在对应译文，执行代理才使用 `new_jp_image_transcription_draft.ps1` 固定 EPUB 图片、页序、唯一 `BeforeJpId` 和连续 CN 证据范围，只填写 JSONL 的 `jp_paragraphs`，并在第二遍逐图视觉复核后冻结草稿 SHA256。中文只能作为“已有译文”、覆盖和顺序证据，不能反向生成日文。`recover_jp_source_revision.ps1` dry-run 通过后才可 `-Apply`；它会逐哈希复核证据、保持旧 JP/CN 内容与游标不变、归档未提交 current job，再允许生成同编号替代作业。详细限制和命令见 `RUNBOOK.md`。

已经完成并导出的项目不能直接调用上述工具。独立目录 `maintenance\completed-jp-image-recovery` 提供完成态重开入口：先在根 `_tmp` 的影子副本中验证，再归档双语交付文件及导出辅助文件、迁移旧工具链并回退到最早受影响 job。它成功后保持 `current_job_id=null`，供图片识读流程继续；日常脚本没有增加完成态旁路。该维护目录建议长期保留，详细边界见其 `README.md`。

## 5. 输出

完成后运行：

```powershell
.\merge_alignment_batches.ps1
.\export_aligned_txt.ps1
```

生成：

- `alignment\merged\alignment.jsonl`：全书 ID 映射
- `alignment\merged\merge-report.json`：全局结构报告
- `book.json.final_output_dir\tmp\export\aligned.tsv`：`原文<TAB>译文`，一组一行
- `book.json.final_output_dir\<book-id>_aligned.txt`：原文、译文交替行
- `book.json.final_output_dir\tmp\export\aligned_cn.txt`：中文单语辅助文件
- `book.json.final_output_dir\tmp\export\merge-report.json`：最终结构校验报告
- `book.json.final_output_dir\tmp\export\history`：导出发布前的旧成品、旧布局文件及可恢复的发布清单

导出和完成检查会校验成功合并的哈希、活动批次和导出哈希。已完成书籍的交付升级使用 `maintenance\completed-export-upgrade\upgrade_completed_export.ps1`：用户批准后先 dry-run，再 Apply；不重开对齐，不改变批次或游标。详见该维护目录的 README。

## 6. 自测

```powershell
.\tests\run_pipeline_tests.ps1
```

自测覆盖多个逻辑批次、只读锚点、`1:N`、错误拒绝、游标保持、结果重建、JP/CN 单侧尾批、日文多图片正文识读恢复、证据篡改拒绝、当前作业归档作废、同编号替代作业、已完成项目影子回退/成品归档/旧工具链迁移、合并和导出。
同时检查成功、失败、重试、合并和导出事件是否完整留痕。
所有自测产物统一写入项目根目录 `_tmp\pipeline-selftest-*`。临时或一次性诊断脚本也只能放在 `_tmp`，不得放入源码目录或书籍目录。

正式运行后如发生对已提交映射的修复，不得改写旧活动事件。应保留原始结果，在 `alignment\POST_RUN_AUDIT.md` 中记录原哈希、当前哈希、修复原因和修复后的全局校验结果。
完成 post-run 审计后，进度状态可以从 `export_complete` 更新为 `audit_complete`，活动日志最后一项应为 `post_run_audit_completed`。
