# 已完成项目的日文图片正文补录

本目录只用于把一个已经完成、合并并导出的项目受控重开，以便随后使用正式的日文图片识读流程。它不参与普通新书或未完成项目，也不直接识读、补写或恢复正文。

当同一正文页在中日 EPUB 中均为图片且两侧冻结 TXT 均缺失时，重开后可使用 `new_bilingual_image_transcription_draft.ps1` 与 `recover_bilingual_image_source_revision.ps1` 同时恢复两侧。执行代理必须分别查看两侧图片并完成第二遍视觉复核，再将草稿 SHA256 与复核说明传给恢复器 dry-run/apply。该分支最多 20 个图片对、两侧各 300 个物理段，普通插图或单侧图片不得进入。

入口：`reopen_completed_alignment.ps1`

执行条件：

- 已确认日文 EPUB 图片承载正文，且冻结中文来源存在对应译文。
- 已确定图片缺失最早影响的已提交 job ID。
- `state.json.completed=true`，没有 current job，冻结 blocks/config 未变化。
- `output\<book-id>` 中现有 `<book-id>_aligned.txt` 和 `tmp\export` 中的 `aligned.tsv`、`aligned_cn.txt`、`merge-report.json` 完整存在。

如果清单指定的 `output\<book-id>` 不存在，但旧的完整输出目录被保存在其他位置，必须显式提供 `-RestoreOutputFrom`。脚本只复制该目录，不移动或修改来源；目标目录已存在但缺少成品时不会自动拼接。

先 dry-run：

```powershell
.\maintenance\completed-jp-image-recovery\reopen_completed_alignment.ps1 `
    -AlignmentDir '<book.json 中的 alignment_dir>' `
    -JobId '<最早受影响的已提交 job ID>' `
    -ApprovalReference '<用户明确批准重开已完成项目的说明>' `
    -Reason '<日文图片正文缺失及重开原因>' `
    -RestoreOutputFrom '<旧 output\<book-id> 目录；目标 output 不存在时必填>'
```

dry-run 会把 alignment 的当前活动文件复制到项目根 `_tmp\completed-reopen-preflight-*`，不复制既有 `revisions`；随后在影子副本中迁移工具链并执行真实回退校验，再删除影子副本。正式项目和最终成品不变。确认目标 job、恢复游标和成品归档清单正确后，以相同参数增加 `-Apply`。

正式应用会：

1. 如果目标 `output\<book-id>` 不存在，先按哈希复制 `-RestoreOutputFrom` 的完整目录；随后在 `alignment\revisions\completed-reopen-*` 归档旧状态、清单、活动快照和双语交付文件及导出辅助文件。
2. 记录本维护脚本哈希以及新旧工具链，受控更新冻结工具链。
3. 调用正式 `reopen_alignment_from_job.ps1`，从指定 job 前恢复 JP/CN 游标并归档受影响作业、批次和合并产物。
4. 成功后删除 `output\<book-id>` 中已经过期的交付及导出辅助文件；原电子书和 `tmp` 不动。
5. 保持 `current_job_id=null`，等待日文图片识读，不提前生成替代作业。

随后按 `AGENTS.md` 和 `RUNBOOK.md` 的“日文图片正文恢复”执行：生成带连续 CN 证据的识读稿、完成两遍视觉复核、dry-run/apply 来源恢复，再生成同编号替代作业并重新合并导出。

本目录可以保留供其他已完成项目复用。删除它不会改变已经完成的补录结果，但会失去相同维护操作的正式入口；审计记录和已归档文件始终保留在各书 `alignment\revisions`。
