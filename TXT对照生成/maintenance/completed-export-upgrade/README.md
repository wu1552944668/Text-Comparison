# 已完成书籍的交付升级

`upgrade_completed_export.ps1` 用于用户批准的交付命名、导出布局和导出工具维护。它要求书籍已完成、无当前作业、冻结来源和 blocks/config 哈希有效、历史成功合并的映射与活动批次一致。它不会重开对齐或改变正文映射，也不能用于修复缺段或语义问题。

先使用项目内 PowerShell 7.4.18 运行 dry-run：

```powershell
& '.\tools\powershell-7.4.18-win-x64\pwsh.exe' -NoLogo -NoProfile -ExecutionPolicy Bypass `
  -File '.\TXT对照生成\maintenance\completed-export-upgrade\upgrade_completed_export.ps1' `
  -AlignmentDir '<book.json 中的 alignment_dir>' `
  -ApprovalReference '<用户明确批准交付升级的说明>' `
  -Reason '<升级原因>'
```

dry-run 会在项目 `_tmp` 的影子副本中迁移工具链、重新全局校验并导出，验证映射哈希保持不变；不修改正式文件。检查通过后，以完全相同的参数增加 `-Apply`。如需沿用非默认的段落连接符，同时显式传入 `-JoinText`。

应用会在 `alignment\revisions\completed-export-upgrade-*` 归档状态、清单、活动日志快照、旧合并结果以及新旧工具链哈希，然后保留 `completed=true`、全部批次文件和游标，重新合并导出。旧版根目录输出和被替换的新布局输出保存于 `final_output_dir\tmp\export\history`，成功发布后退役旧版根目录输出。

成功记录 `completed_export_upgraded`，进度状态仍为 `export_complete`。失败保留修订清单和发布回滚备份；状态与合并结果恢复到升级前，活动日志只追加失败和恢复记录。不要把它用于路径搬迁、来源恢复、修改批次或绕过缺失的历史合并证据。
