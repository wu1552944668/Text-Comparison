# Text-Comparison · 高精度日中双语小说对齐工具链

> 面向日轻与文学电子书（`.epub` / `.azw3`）的 **LLM 语义对齐 + 确定性工程强校验** 工具链。  
> **AI 只输出段落 ID 映射，所有正文由脚本从冻结原文逐字回填**——兼顾大模型的文学语义理解能力与工业级“一字不改、一段不漏”的确定性底线。

---

## 为什么做这个项目？

用传统工具或直接让大模型做日轻/小说双语对照，通常会踩到以下坑：

- **传统向量/统计对齐（Bertalign / Lingtrain / hunalign）**：日轻里大量意译、短对话、拆并句、译者漏翻、单侧特典极易引发偏移，一旦错位只能手动改文本，缺乏审计和回滚机制。
- **直接让 LLM 输出双语文本**：模型容易出现幻觉、悄悄改字、吞段、格式漂移，且超长全书无法断点续跑。
- **普通电子书转 TXT**：日文 EPUB 的 `<ruby>` 注音常被混入正文，或者用正则硬删时误伤括号内容；纯图片章节标题丢失。

**Text-Comparison** 把这些问题拆解成了一套可校验、可断点续跑、可精准回滚的本地流水线。

---

## 核心优势

| 能力维度 | 本项目做法 |
|---|---|
| **输入-输出逐字一致（零幻觉）** | AI **永远不直接输出正文**，只提交段落 ID 映射（`1:1`、`1:N`、`N:1`、`N:M`、`jp_only`、`cn_only`）。最终双语 TXT/TSV 全部由脚本从冻结的 `blocks.tsv` 原文逐字回填，并校验 100% 覆盖初始化范围。 |
| **XHTML 结构级无损去注音** | 转换前直接在临时 EPUB 的 XHTML 结构层剥离 `<rt>` / `<rp>` 注音与 `<ruby>` / `<rb>` 标签，保留主干汉字，绝不误伤正文括号；原电子书全程只读。 |
| **纯图片章节标题自动恢复** | 自动从 NCX / EPUB3 导航恢复正文缺失的文件级标题，以及 `#fragment` 精确指向的无文本/无 `alt` 图片章节标题；不做盲目全书 OCR。 |
| **整窗语义复核 + 防错位强门禁** | 每轮最多 150 个 JP 物理段，支持 `current_result_plan.jsonl`（`zip_1to1` / `mapping`）紧凑录入；提交前必须经过结构校验、整窗语义复核、首尾交接边界核对与 SHA256 批准，任何偏移可通过 `reopen_alignment_from_job.ps1` 精准回退到最早受影响 job。 |
| **直面真实电子书“脏数据”** | 内置受控来源修订机制：支持 **1～3 段零星小缺口 AI 拟 3 候选自主择优补译**（`-AutoSmallGap`，不设全书累计上限，审计留痕）、**连续 ≥ 4 段大段缺译人工确认补译 / 大段 JSONL 补译**、**单侧特典/SS 自动识别丢弃**、**日文图片正文视觉补录**、**CN 连续段落乱序重排**、**用户授权正文省略**。 |
| **全链路审计与自动化回归自测** | 所有状态变更原子落盘、版本归档至 `alignment\revisions\`；自带 `run_all_tests.ps1` 一键运行 47 个脚本语法检查与全流程回归测试。 |

### 与常见开源方案对比

| 特性 | 传统向量/统计对齐<br>（Bertalign / Lingtrain / Vecalign） | 普通 LLM 翻译/双语工具 | **Text-Comparison（本项目）** |
|---|---|---|---|
| 保证原文一字不改、零幻觉 | ✅ | ❌ | ✅（脚本从冻结源回填） |
| 处理意译 / 频繁拆并句 / 短对话 | 容易局部漂移 | 较强但易丢段 | ✅（150 段整窗语义复核） |
| 结构级无损清除 EPUB Ruby 注音 | ❌（需自行预处理） | 视工具而定 | ✅（XHTML 层预处理） |
| 漏译补订 / 图片正文 / 特典处理 | ❌ | ❌ | ✅（受控审计 + 大段确认） |
| 断点续跑 & 历史精准回退 | 弱 / 无 | 弱 / 无 | ✅（游标 + Revision 归档） |
| 运行速度与成本 | 极快 / 零 Token | 依赖 API | 中等（适合高质量精校成品） |

---

## 环境要求

- **PowerShell 7.4+**（推荐 PowerShell 7.4 LTS）
  - 支持项目内便携版：`tools\powershell-7.4.18-win-x64\pwsh.exe`
  - 若未放置便携版，`.bat` 入口会自动回退到系统 `PATH` 中的 `pwsh`（要求 `>= 7.4.0`）
- **Calibre**（转换 `.epub` / `.azw3` 时需要 `ebook-convert`；若未加入 PATH，脚本会自动查找默认安装路径）

```powershell
# 示例：使用 winget 安装 PowerShell 7（若尚未安装）
winget install Microsoft.PowerShell
```

---

## 快速上手（3 步跑通）

### 1. 放入源电子书
把同一卷的日文和中文 `.epub` / `.azw3` 放入根目录 `input\`（只读来源池，脚本永远不会移动或改写其中的原文件）。

### 2. 初始化书籍（可选手工，也可交由 AI 自动初始化）
双击 `prepare_new_book.bat` 或运行：

```powershell
# 目录内恰好两份电子书，或命名为 <book-id>_jp/_cn（_ja/_zh）时自动配对
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File '.\prepare_new_book.ps1' -BookId 'my-book-1'

# 多书共存且文件名不规范时，显式指定文件（或先用 inspect_ebook_metadata.ps1 只读核验）
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File '.\prepare_new_book.ps1' `
    -BookId 'my-book-1' `
    -JpEbook '.\input\jp.epub' `
    -CnEbook '.\input\cn.epub'
```

初始化完成后，目录结构自动隔离在 `output\<book-id>\`：
- 根目录仅保留两份校验后的原电子书副本，以及最终交付的 `<book-id>_aligned.txt`；
- 转换 TXT、冻结输入、`blocks.tsv`、对齐状态 `state.json`、批次、修订归档和导出辅助文件统一放在 `output\<book-id>\tmp\`。

### 3. 在 AI 对话窗口启动全书对齐
在支持读取本仓库 `AGENTS.md` 的 AI 编程/代理窗口中发送：

```text
开始处理书籍：my-book-1
```

代理会自动读取 `AGENTS.md`、`TXT对照生成\RUNBOOK.md` 和 `TXT对照生成\QUICK_CHECKLIST.md`，按窗口循环执行“生成作业 → 语义对齐 → 整窗复核 → 提交推进 → 合并导出”，直至产出最终双语成品。

> 多本书可分别开独立主窗口并行处理，目录与游标完全隔离；单本书内严格同步顺序执行，禁止后台子代理以防超时卡死与状态割裂。

---

## 独立电子书转 TXT 工具

如果你只需要“无损去注音 + 标题恢复 + 防折行”的纯文本转换功能，也可以单独使用根目录的统一转换入口 `convert_ebook_to_txt.bat` / `convert_ebook_to_txt.ps1`：

- **拖入单个文件**到 `convert_ebook_to_txt.bat`：在源文件旁生成同名 `.txt`
- **拖入多个文件 / 文件夹**或**直接双击**：批量输出到 `output\` 并生成 `_all_merged.txt`
- **命令行调用**：

```powershell
# 单文件转换
.\convert_ebook_to_txt.ps1 -InputPath '.\book.epub' -OutputFile '.\book.txt'

# 批量转换目录（不生成合并文件）
.\convert_ebook_to_txt.ps1 -InputPath '.\input' -OutputDir '.\output' -NoMerge
```

---

## 项目目录结构

```text
.
├── AGENTS.md                         # 项目核心规则与红线（Agent 启动必读）
├── convert_ebook_to_txt.ps1 / .bat   # 统一电子书转 TXT 入口（去注音、恢复标题、禁折行）
├── prepare_new_book.ps1 / .bat       # 一键新书初始化入口（校验复制、转换、建块、建态）
├── tools/
│   ├── diagnostics/
│   │   ├── inspect_ebook_metadata.ps1 # 只读核查 EPUB 元数据与开头正文（自动配对核验）
│   │   └── inspect_epub_text.ps1      # 只读检索 EPUB 内文片段
│   └── read_completed_backup.ps1      # 已完成书籍审计备份只读核验
└── TXT对照生成/
    ├── QUICK_CHECKLIST.md             # 一页日常执行清单与异常分流
    ├── RUNBOOK.md                     # 完整对齐运行手册
    ├── README.md                      # 管线脚本详细说明
    ├── alignment_config.json          # 窗口/批次/置信度配置
    ├── alignment_common.ps1           # 公共校验、哈希、原子写入与导出布局
    ├── *.ps1                          # 建块、作业生成、紧凑计划、复核、提交、回退、补订、合并、导出脚本
    ├── docs/                          # 按需读取的低频异常专题手册（节省上下文）
    │   ├── IMAGE_RECOVERY.md          # 图片正文恢复、行内单字校正、完成态重开
    │   └── SOURCE_PATCH_AND_OMISSION.md # 1~3 段自主补译 / 大段补译 / 来源恢复 / CN 重排 / 正文省略
    ├── maintenance/                   # 已完成项目的受控维护入口（图片补录、交付布局升级）
    └── tests/
        ├── run_all_tests.ps1          # 一键全量语法检查 + 全部回归测试总入口
        ├── run_helper_tests.ps1
        ├── run_cn_source_reorder_tests.ps1
        ├── run_auto_small_gap_tests.ps1
        └── run_pipeline_tests.ps1
```

---

## 运行全量回归测试

修改共享脚本前或克隆仓库验证环境时，可一键运行全部自测（测试产物全部隔离在根目录 `_tmp\`，绝不触碰任何正式书籍目录）：

```powershell
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File '.\TXT对照生成\tests\run_all_tests.ps1'
```

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
