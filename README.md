# 使用说明

## 推荐的新书流程

1. 把日文和中文 EPUB/AZW3 放入共享的根目录 `input`。
2. 可先双击 `prepare_new_book.bat` 或运行准备脚本；也可跳过手工准备，直接在对话窗口中发送 `开始处理书籍：<book-id>`，由代理自动初始化。
3. 确认来源后，两份原电子书按原文件名复制到 `output\<book-id>`；转换 TXT 写入 `output\<book-id>\tmp\source`，对齐状态写入 `output\<book-id>\tmp\alignment`。
4. 在一个对话窗口发送 `开始处理书籍：<book-id>`。
5. 最终目录 `output\<book-id>` 根层只保留两份原电子书和 `<book-id>_aligned.txt` 双语交付文件；全部过程文件放入该书的 `tmp`。

根 `input` 是共享只读来源池，可以反复共用。目录中恰好两份电子书时会自动配对；多书共存时可命名为 `<book-id>_jp/_ja` 与 `<book-id>_cn/_zh`，或用 `-JpEbook` / `-CnEbook` 明确选择。也可以按书整理到 `input\<book-id>`，再用 `-InputDir`。准备脚本先复制并校验原电子书，再开始转换；不会移动共享来源，也不会覆盖输出目录中同名但内容不同的文件。每本书的转换 TXT 和 Calibre 缓存分别隔离在 `output\<book-id>\tmp`。

## 1. 统一电子书转 TXT 入口

主入口：`convert_ebook_to_txt.bat`

支持格式：

- `.epub`
- `.azw3`

所有输入统一使用以下转换规则：

- UTF-8 TXT
- 纯文本格式
- Windows 换行
- 禁用 Calibre 的固定宽度自动折行，避免词语和句子从中间断开
- EPUB 的 NCX 或 EPUB3 导航标题与目标 XHTML `<title>` 一致、但正文 `<body>` 未包含该标题时，先在临时 EPUB 中恢复标题再转换
- 导航链接带 `#fragment`，并精确指向仅含图片/SVG、没有可读文本或 `alt` 的唯一正文锚点时，用导航文字在该位置恢复图片章节标题
- 删除 EPUB 中的 `rt` / `rp` 注音内容和 `ruby` / `rb` 标签

标题恢复只依据 EPUB 结构，与中日文语言无关；内部占位 `<title>` 若不匹配导航标题，不会写入 TXT。图片标题恢复要求片段目标和规范化后的导航标题唯一，且正文中尚不存在同名标题；它不会 OCR 普通插图。没有 ruby 注音标签的中文 EPUB 也可以使用同一入口，清理规则不会改变普通正文。原 EPUB 始终只读，预处理副本位于 Calibre 临时目录并在转换完成后删除。

少量普通插图本身承载日文正文、但转换 TXT 未收录时，不对整本书启用 OCR。只有确认图片承载正文且冻结中文来源存在对应译文，正式对齐窗口才会按 `TXT对照生成\RUNBOOK.md` 使用 `new_jp_image_transcription_draft.ps1` 提取指定图片，并冻结页序、插入点和连续中文证据，由对齐代理逐图识读并做第二遍视觉复核，再用 `recover_jp_source_revision.ps1` 按最终 JSONL 哈希受控恢复。该流程保留已提交前缀和游标；中文对应内容只用于证明已有译文并核对覆盖范围与顺序，不用于反向生成日文。

已完成并导出的旧项目需要恢复图片正文时，先通过 `TXT对照生成\maintenance\completed-jp-image-recovery` 的独立维护入口重开。它会在影子副本验证回退，归档现有双语交付文件及导出辅助文件并迁移冻结工具链，然后只重做最早受影响 job 及其后缀；不会重新初始化整本书，也不会改动保存的原电子书。

已完成项目仅需升级交付命名、导出布局或导出工具时，使用 `TXT对照生成\maintenance\completed-export-upgrade\upgrade_completed_export.ps1`。用户批准维护后先 dry-run，再以相同参数增加 `-Apply`；它保留完成状态、全部批次文件和游标。旧交付及被替换的导出文件归档到书籍 `tmp\export\history`，成功发布后退役旧版根目录输出。

导出先验证成功合并记录、映射完整性和文件哈希，再在 `tmp\export` 暂存并校验新文件。发布前备份旧成品；发布失败时回滚，并保留恢复备份。`-AllowReview` 只在 `tmp\export` 生成隔离的诊断文件。完成检查会验证正式导出记录及文件哈希。

输出目录中已有同名 TXT 或 `_all_merged.txt` 时会覆盖旧文件，行为与原转换脚本一致。

### 拖入一个文件

把 EPUB/AZW3 拖到 `convert_ebook_to_txt.bat`：

- 在源文件旁生成同名 `.txt`
- 不生成合并文件

### 拖入多个文件

同时把多个 EPUB/AZW3 拖到 `convert_ebook_to_txt.bat`：

- 单本 TXT 输出到根目录的 `output` 文件夹
- 自动生成 `output\_all_merged.txt`

### 拖入一个文件夹

把包含 EPUB/AZW3 的文件夹拖到 `convert_ebook_to_txt.bat`：

- 单本 TXT 输出到该文件夹的 `output` 子目录
- 自动生成 `_all_merged.txt`
- 只读取该文件夹第一层，不递归扫描子目录

### 双击运行

直接双击 `convert_ebook_to_txt.bat`：

1. 从根目录的 `input` 文件夹读取 EPUB/AZW3
2. 单本 TXT 输出到根目录的 `output`
3. 自动生成 `output\_all_merged.txt`

首次运行时如果 `input` 不存在，脚本会自动创建；放入文件后重新运行即可。

## 2. PowerShell 参数

也可以直接调用 `convert_ebook_to_txt.ps1`：

```powershell
# 单文件，TXT 输出到源文件旁
.\convert_ebook_to_txt.ps1 -InputPath '.\book.epub'

# 指定单文件输出名
.\convert_ebook_to_txt.ps1 -InputPath '.\book.epub' -OutputFile '.\book.txt'

# 批量转换目录
.\convert_ebook_to_txt.ps1 -InputPath '.\input' -OutputDir '.\output'

# 批量转换但不生成合并文件
.\convert_ebook_to_txt.ps1 -InputPath '.\input' -OutputDir '.\output' -NoMerge
```

## 3. 依赖与首次环境配置

- PowerShell 7.4+（推荐使用 PowerShell 7.4 LTS；支持项目内便携版 `tools\powershell-7.4.18-win-x64\pwsh.exe` 或系统 `PATH` 中的 `pwsh`）
- Calibre 的 `ebook-convert`（转换 `.epub` / `.azw3` 时需要）

两个 `.bat` 入口会**优先**使用项目 `tools\powershell-7.4.18-win-x64\pwsh.exe`（并校验版本为 `7.4.18`）；如果克隆仓库后尚未放置便携版，会自动回退到系统 `PATH` 中的 `pwsh`（要求 `>= 7.4.0`）。

克隆仓库后的首次配置方式（二选一）：

1. 直接安装系统级 PowerShell 7.4+（如 `winget install Microsoft.PowerShell`），并安装 Calibre。
2. 或从 PowerShell 官方 Release 下载 `PowerShell-7.4.18-win-x64.zip`，核对官方 SHA256 后解压至 `tools\powershell-7.4.18-win-x64\`，然后可从项目根目录直接调用：

```powershell
& '.\tools\powershell-7.4.18-win-x64\pwsh.exe' -NoLogo -NoProfile -ExecutionPolicy Bypass -File '.\prepare_new_book.ps1' -BookId 'book-id'
```

运行全套回归自测：

```powershell
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File '.\TXT对照生成\tests\run_all_tests.ps1'
```

如 Calibre 未加入 PATH，脚本会自动尝试：

- `C:\Program Files\Calibre2\ebook-convert.exe`
- `C:\Program Files (x86)\Calibre2\ebook-convert.exe`

## 4. TXT 对照生成

`TXT对照生成` 已实现“稳定段落编号、输出 ID 映射、本地强校验、断点续跑、逻辑批次合并、源正文回填”的完整流程。

完整操作说明见：

- `TXT对照生成\README.md`
- `TXT对照生成\RUNBOOK.md`

正式全书运行使用一个由用户创建并授权的独立对齐窗口。磁盘逻辑批次只用于限制单次读取量和断点恢复，不需要为每批创建新窗口。

更换书籍时不要覆盖旧 `alignment`。使用 `prepare_new_book.ps1` 或 `TXT对照生成\new_alignment_book.ps1` 创建 `output\<book-id>` 独立目录，然后在对齐窗口发送 `开始处理书籍：<book-id>`。项目级操作约束见根目录 `AGENTS.md`。

不同书籍可以各用一个独立窗口并行处理，但同一本书只能有一个窗口。根 `input` 可以由并行准备任务共享读取，但必须显式指定每本书的两个来源文件。每本书的最终成品位于 `output\<book-id>`，可恢复的对齐状态位于 `output\<book-id>\tmp\alignment`，书级可重建中间文件也位于 `output\<book-id>\tmp`。`tmp` 内的冻结输入、状态和审计必须保留，不可把整个目录当作缓存删除。

项目测试产物以及临时、一次性脚本统一放在根目录 `_tmp`，不要放入源码目录或具体书籍目录。
