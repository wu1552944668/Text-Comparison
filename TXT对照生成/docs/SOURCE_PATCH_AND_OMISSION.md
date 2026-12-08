# 冻结来源缺段补译、受控恢复、重排与正文省略手册

> 本文档为低频异常专题手册，日常对齐无需预读；仅在确认冻结中文来源存在连续缺段、旧转换器遗漏标题/正文、CN 连续段落顺序错误，或用户明确决定放弃缺失正文时按需读取。

---

## 1. 先排查来源与阻断规则

先排除普通拆句/并句：必须确认缺失 JP 左侧对应旧 CN 的前一段、缺失 JP 右侧对应 `BeforeCnId`，且中间确实没有可合并的中文。正文缺失不能标为 `drop_non_body`，也不得使用 `commit_alignment_job.ps1 -AllowReview` 推进正式游标。

只读检查 `book.json.cn_input.source_path`、冻结的 `cn_input.copied_path` 和缺口附近内容：

- **原始电子书或转换前来源含有该段**：**必须先在 `tmp\working\blocks.tsv` 中全文精确检索该段关键词**，确认 `blocks.tsv` 确实不存在该段后，才允许判定为转换遗漏（若 `blocks.tsv` 中已存在，说明是当前窗口读漏或前文错位误用，严禁报转换遗漏或写 `BLOCKED.md`，必须回查本窗段落对应关系）。确属旧转换器遗漏时走第 3 节“中文转换来源受控恢复”；无法唯一确定范围或存在非预期差异时写 `BLOCKED.md` 停止报告。
- **来源本身确实缺少连续正文**：
  - **1～3 段零星小缺口（AI 自主择优补订，无需人工中断，不设全书累计上限）**：确认不是转换遗漏、不是拆并句、单次连续 1～3 段且 JP 总字数 ≤ 300 字、左右插入边界唯一时，AI 先为每段拟定至少 **3 种 `AI_DRAFT` 候选**，综合评估**上下文衔接、人物性格与语气、明快易懂、无歧义**后自主选定最佳译文，通过 `apply_cn_source_patch.ps1 -AutoSmallGap`（先 dry-run 再 `-Apply`）留痕补订并一路续跑至导出；最终完成报告集中列出全部自动补译条目供事后抽检。
  - **连续大段缺译（连续 4～10 段或单次超 300 字）**：必须阻断并在聊天中向用户给出每段准确 JP ID、日文原文和至少三种标为 `AI_DRAFT` 的中文译文候选，并附整个缺口之前两句、之后两句日文原文及左右 CN 边界摘要（不足两句时提供该侧全部可用原文）。等待用户逐段明确回复最终译文或选定候选；笼统的“继续”“自行处理”不构成译文确认。
  - **11～300 段**：不得把大量正文塞进聊天；走第 2.3 / 2.4 节生成本地双语 JSONL 草稿，在同一窗口分块翻译复核后，等待用户明确确认最终文件及其 SHA256。
  - **默认单缺口 / 授权多缺口**：默认每次处理一个连续缺口。用户明确授权且共享工具已通过完整自测时，可在同一事务处理多个非连续缺口（同一未提交作业、各组 JP 连续、组间 JP/CN 边界严格递增、合计最多 10 段）。超过 300 段、版本大范围不同或边界不唯一时停止。
  - **单侧特典 / 店铺 SS / 宣传页等非正文**：若具备明确非正文特征（如标题含“特典”“書き下ろし”“SS”“試読”或位于卷末/后记外侧，且非本卷正编章节），AI 可直接标为 `drop_non_body`（`confidence >= 0.9`）并在最终报告汇总，不走补译流程。
  - **已提交缺口**：先在用户批准维护且完整自测通过后从最早受影响 job 受控回退；不得重新初始化全书、手工改状态或把大缺口拆成多次小缺口补订来规避人工确认。

`BLOCKED.md` 只记录 job ID、缺口 ID、左右边界、判断和所需确认，不复制大段正文。不要手工删除或改写 `BLOCKED.md`，正式补订/授权工具 `-Apply` 时会自动归档并移除活动副本。

---

## 2. 冻结中文来源受控补订（`apply_cn_source_patch.ps1`）

所有补订模式都必须先不带 `-Apply` 执行 dry-run，核对净增量、边界与游标不变后，再以**完全相同参数**增加 `-Apply`。

### 2.0 零星小缺口自主补订（单次连续 1～3 段，`-AutoSmallGap`）

满足“单次连续 1～3 段、JP 总字数 ≤ 300 字、原中文 EPUB 确实缺失、边界唯一”时（不设全书累计熔断，全书零星小缺口均可一路自主补订至导出），AI 先为每段构思至少 3 个 `AI_DRAFT` 候选，比较哪一版**最贴合上下文、最符合人物性格与语气、最明快易懂且无歧义**，将择优依据写入 `-ApprovalReference`，然后执行：

```powershell
# 单段小缺口（多段 2～3 段改用 -ForJpIds / -Translations；段内切分可配合 -SplitCnId）
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translation '<从 3 个候选中择优确定的中文译文>' `
    -ApprovalReference 'AI 3-candidate selection: 选定版最贴合上下文与人物口吻且语义明快无歧义' `
    -Reason '<冻结中文来源缺少 1 段正文，原 EPUB 确认无对应译文>' `
    -AutoSmallGap

# dry-run 成功后完全相同参数增加 -Apply
```

脚本会硬校验单次段数（1～3）、JP 字数（≤ 300）、译文字数（≤ 450）及择优说明非空（≥ 12 字符），并在 `source-patch.json` 与 `activity.jsonl` 标记 `patch_origin = "ai_auto_small_gap"`。仅连续大段缺译（≥ 4 段或单次超字数）中止并转人工确认。

### 2.1 人工确认补订（连续 4～10 段或单次超 300 字）

```powershell
# 单段
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpId '<缺失译文对应的 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translation '<用户明确确认的一行中文译文>' `
    -ApprovalReference '<用户在当前任务中确认该文本或候选的说明>' `
    -Reason '<冻结中文来源缺少一个正文段落>'

# 连续多段共用一个插入点（最多 10 段，数组一一对应）
.\apply_cn_source_patch.ps1 `
    -AlignmentDir $alignmentDir `
    -ForJpIds @('<缺失 JP ID 1>', '<缺失 JP ID 2>') `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>' `
    -Translations @('<用户确认译文 1>', '<用户确认译文 2>') `
    -ApprovalReference '<用户在当前任务中确认每段文本的说明>' `
    -Reason '<冻结中文来源存在一个连续正文缺口>'

# 多个非连续缺口同事务处理（合计最多 10 段）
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

### 2.2 段内切分补订（1～10 段位于单个未提交 CN 物理段内部）

当缺口位于一个未提交 CN 物理段内部、不存在唯一 `BeforeCnId` 时，必须提供逐字符拼回原冻结段落的非空 `ExpectedCnPrefix` 和 `ExpectedCnSuffix`（不与多缺口模式混用）：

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

此模式固定生成“原前缀 / 确认译文 / 原后缀”，不允许编辑已有中文；CN 物理段净增量为“补订段数 + 1”。

### 2.3 大段补译（11～300 段，普通边界）

确保 `current_job_id = null`、JP 游标等于缺口首段、CN 游标等于 `BeforeCnId`。生成本地双语草稿（位于 `book.json.final_output_dir\tmp\bulk-translation`）：

```powershell
.\new_cn_translation_draft.ps1 `
    -AlignmentDir $alignmentDir `
    -JpStartId '<连续缺口首个 JP ID>' `
    -JpEndId '<连续缺口末个 JP ID>' `
    -BeforeCnId '<缺口右侧第一个旧 CN ID>'
```

在同一窗口分块填写每行的 `cn_translation`（只允许改此字段，每行一个非空中文物理段），复核后报告文件路径与 SHA256。用户明确确认最终文件及 SHA256 后：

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

### 2.4 大段补译（11～300 段，CN 段内部缺口及首段缺失片段）

同一 CN 物理段两端已有译文、中间遗漏 11～300 段连续正文（允许首个 JP 仅缺后半部分），且 `current_job_id = null`、目标 JP/CN 均未提交时：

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

只填写草稿的 `cn_translation`（只翻译 `jp_excerpt`，不重译已译前缀），用户确认完整文件及 SHA256 后：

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

CN 净增量为“稿件行数 + 1”，支持 `-RestoreRevisionDir` 原样撤销。

### 2.5 应用后核对

补订 `-Apply` 会归档旧输入/blocks/state/book/current job/`BLOCKED.md` 到 `alignment\revisions\source-patch-*`，追加 `cn_source_patched` 事件，保持 JP/CN 游标和 job 编号不变并清空 `current_job_id`。重新读取 `book.json` 与 `state.json` 确认无误后，运行 `make_alignment_job.ps1 -AlignmentDir $alignmentDir` 生成同编号替代作业（不得复用旧结果，因为 `BeforeCnId` 及后续 CN ID 已顺延）。

---

## 3. 中文转换来源受控恢复（`recover_cn_source_revision.ps1`）

仅用于“原中文 EPUB 已有内容，但旧转换器没有写入冻结 CN TXT”的单个连续标题或正文范围（最多 300 段）；不是补译工具，也不得改写已有文字。前提：共享转换器与恢复器完整自测通过、`current_job_id` 已按迁移规则清零、原 EPUB 只读且标题恢复清单绑定 SHA256。

先用修复后的统一转换入口将原 EPUB 隔离重转为一份 TXT，确认仅新增或删除目标连续范围后：

```powershell
.\recover_cn_source_revision.ps1 `
    -AlignmentDir $alignmentDir `
    -RecoveredCnTxt '<隔离重转后的 CN TXT 绝对路径>' `
    -EvidenceReference '<清单路径及 SHA256；原 EPUB SHA256；entry 和图片证据>' `
    -Reason '<旧转换器遗漏原来源已有内容的原因>'

# 先 dry-run 确认唯一连续范围且插入点不早于 cn_next_index，通过后原参数增加 -Apply
```

应用后归档旧文件、追加 `cn_source_recovered`、保持游标和 job 编号不变并清空 `current_job_id`；随后运行 `make_alignment_job.ps1` 生成同编号替代作业。

---

## 4. 中文冻结来源段落顺序受控重排（`reorder_cn_source_revision.ps1`）

仅用于原中文 EPUB 中一组连续段落顺序错误、每段文字均已存在且唯一对应原日文正文的情况。必须取得用户对精确 CN ID 范围与新顺序的明确批准；目标范围完整位于未提交游标之后且 `current_job_id` 为空。不能补译、删文、改写或改变段数。

```powershell
.\reorder_cn_source_revision.ps1 `
    -AlignmentDir $alignmentDir `
    -CnStartId '<连续错序范围首个旧 CN ID>' `
    -CnEndId '<连续错序范围末个旧 CN ID>' `
    -NewOrderIds @('<目标位置 1 原属 CN ID>', '<目标位置 2 原属 CN ID>', '<目标位置 3 原属 CN ID>') `
    -SourceEpubPath '<output\book-id 根目录中的原中文 EPUB>' `
    -SourceEpubEntryPath '<EPUB 中含有这些原文段落的唯一 XHTML entry>' `
    -SourceEpubSha256 '<原中文 EPUB SHA256>' `
    -ApprovalReference '<用户在当前任务中批准的精确范围与新顺序>' `
    -EvidenceReference '<entry、日文对应关系与 EPUB SHA256 的核对说明>' `
    -Reason '<原中文 EPUB 正文段落顺序与日文对应顺序不一致>'

# dry-run 成功并核对置换结果后，使用完全相同的参数增加 -Apply。
```

应用后只更新冻结副本和 blocks（原始转换 TXT 保持只读并归档其哈希），保留段数、ID/索引、JP、已提交前缀和游标，追加 `cn_source_reordered`；随后运行 `make_alignment_job.ps1` 生成同编号作业。

---

## 5. 用户明确放弃缺失正文（正文省略授权 `approve_body_omission.ps1`）

若用户明确表达“直接丢弃”“省略这段正文”或等价决定（笼统的“继续”不算），该内容仍属于正文，**绝对不能标成 `drop_non_body`**，必须以精确的 `jp_only` 或 `cn_only` + `omit_user_approved` 留在合并映射和审计记录中，导出时跳过。

运行前要求 `current_job_id = null`、目标范围尚未提交且单次授权完整放入一个新作业（JP-only 最多 150 段；若默认窗口会在授权范围内部结束，先用 `-MaxJpParagraphs <1～150>` 提交前缀再处理完整授权范围）：

```powershell
# JP-only 省略授权（先 dry-run，核对后增加 -Apply）
.\approve_body_omission.ps1 `
    -AlignmentDir $alignmentDir `
    -JpStartId '<连续缺译范围首个 JP ID>' `
    -JpEndId '<连续缺译范围末个 JP ID>' `
    -ApprovalReference '<用户在当前任务明确决定省略该范围的原话或说明>' `
    -Reason '<原始中文来源缺失该连续正文范围的原因>'

# CN-only 省略授权（先 dry-run，核对后增加 -Apply）
.\approve_body_omission.ps1 `
    -AlignmentDir $alignmentDir `
    -CnStartId '<连续缺失范围首个 CN ID>' `
    -CnEndId '<连续缺失范围末个 CN ID>' `
    -ApprovalReference '<用户在当前任务明确决定省略该范围的说明>' `
    -Reason '<原始日文来源缺失该连续正文范围的原因>'
```

应用后确认 `alignment\approvals\body-omission-*.json`、`body_omission_approved` 事件和归档的 `BLOCKED.md` 均存在，再生成作业。JP-only 结果使用单行记录（CN-only 则将 `jp_start`/`jp_end` 设为 `null`、`type` 为 `cn_only`）：

```json
{"job_id":"...","seq":N,"jp_start":"<范围首个 JP ID>","jp_end":"<范围末个 JP ID>","cn_start":null,"cn_end":null,"type":"jp_only","disposition":"omit_user_approved","confidence":1.0,"note":"exact user-approved omission; frozen CN source is missing"}
```

最终合并报告须检查 `user_approved_omission_mappings`、`user_approved_omitted_jp_paragraphs`、`user_approved_omitted_cn_paragraphs`，并在最终报告列出授权 JSON 路径。
