# 全书对齐快速清单

本清单用于日常执行，不替代 `AGENTS.md` 和 `RUNBOOK.md`。发生冲突时以前两者为准。

> **最高优先级红线**：严禁调用任何子代理或委派工具（`invoke_subagent`、`define_subagent`、`run_workflow`、`swarm`、任何 `research`/`self` 子代理）。哪怕只是查电子书、读 `current_job.json`、写映射或做复核，都必须在当前主窗口直接同步顺序完成。跑命令一律直接调 `.ps1`（禁 `.bat`），`WaitMsBeforeAsync=10000` 且长命令必设 `NotificationTimeoutSeconds=60`，超时立即查日志并在卡死时 `manage_task(kill)` 重试。

## 启动

1. 完整读取 `AGENTS.md`、`RUNBOOK.md` 和本清单。
2. 从当前工作区根定位 `output\<book-id>\tmp\book.json`；不存在时运行根目录 `prepare_new_book.ps1`。若按文件名未自动配对，先用 `tools\diagnostics\inspect_ebook_metadata.ps1` 只读核查候选文件名、元数据与开头正文，能唯一确认 JP/CN 同一卷就直接传 `-JpEbook`/`-CnEbook` 初始化，不要多余询问用户；仍有歧义才停止请用户指定。
3. 完整读取 `book.json` 和 `tmp\alignment\state.json`。路径失效时先运行 `rebase_alignment_paths.ps1` dry-run；不要手工改 JSON。
4. 只使用清单中的 `blocks_path`、`alignment_dir` 和 `final_output_dir`。已有 alignment 永不重新初始化。

## 正常循环

1. 先运行只读入口 `show_alignment_next_action.ps1 -AlignmentDir <alignment_dir>`，只执行它输出的唯一下一步。
2. `completed=false` 且无 current job：运行 `make_alignment_job.ps1`；新作业默认即为最多 150 个 JP 段的 `holistic` 窗口，并按历史 CN/JP 消耗比主动扩大候选窗口。
3. `new_alignment_candidate_draft.ps1` 仅为可选风险索引，不把 `1:1` 与非 `1:1` 拆成两套流程；`route` 只是兼容的内部结构标签。先看 `risk_index` 定位偏移、极端长度、边界和未配对候选，但不得据此跳读整窗。
4. `materialize_alignment_candidate.ps1` 只是兼容的 ID 草稿工具，固定为 `review`/零置信度，不能直接提交，也不能代替逐段语义阅读。
5. 只完整读取 `current_job.json`：锚点只读；覆盖全部 `jp_required`；CN 只用连续前缀。
6. 优先运行 `new_alignment_result_plan.ps1 -Apply`，保留首行元数据，只写 `zip_1to1`/`mapping`；`zip_1to1` 仅用于已经逐段确认的等长连续范围。填写后先 dry-run，再用 `expand_alignment_result_plan.ps1 -Apply` 展开。也可直接写 `current_result.jsonl`。
7. 展开器会自动运行 `review_alignment_job.ps1`；直接结果需手工运行。结构预检失败先修正计划/结果，不要填写无效复核稿。
8. 按完整窗口顺序检查一次；先处理边界稿中的 `risk_level`/`risk_flags`，再核对上一锚点、首条、末条和下一组最多 4 段上下文。普通 `1:1 + keep` 不填逐行 verdict；拆并、单侧和其他例外必须写 `review_note`。第一遍发现的问题全部填入 `issues`，一次修正后重新生成复核稿并完整复查；结果已变更时设 `recheck_completed=true`。`high` 风险不能提交，`medium` 风险必须在说明中给出边界依据；三个边界检查和 `window_checked` 全部设为 `true`。
9. 完成复核文件后运行 `submit_alignment_job.ps1`，它自动读取最终哈希、批准并提交，避免手工抄写两个 SHA256。
10. 重新读取 `state.json`；只以其中游标和 current job 为准，然后回到第 1 步。

## 异常分流

| 现象 | 唯一动作 |
|---|---|
| 字段、序号、ID、范围、覆盖、顺序、类型错误 | 有计划时修正 `current_result_plan.jsonl` 并重新展开；直接流程修正 `current_result.jsonl` |
| `CN candidate buffer was exhausted` | `make_alignment_job.ps1 -ReplaceCurrent`；继承当前 JP 窗口和复核模式，CN 自动每次扩 25 段，最多 300 段 |
| 同一 job、结果哈希和错误签名失败 3 次 | 保留自动生成的 `BLOCKED.md` 并停止；解决后用 `-ReplaceCurrent` |
| 下一作业边界暴露上一作业错位 | 立即从最早受影响 job 运行 `reopen_alignment_from_job.ps1 -Apply` |
| 映射跨 JP 作业边界 | 回退后用 `-MaxJpParagraphs <1～150>` 缩短前一替代窗口到映射之前，再由下一默认窗口完整处理；不得突破 150 段 |
| 工具链哈希不一致 | 保留现场；共享程序完整自测并获用户批准后才运行迁移工具 |
| 疑似转换遗漏 | **必须先在 `tmp\working\blocks.tsv` 全文精确检索关键词**；若 `blocks.tsv` 中实际存在则严禁写 `BLOCKED.md`，必须回查本窗段落对应关系 |
| 冻结中文来源缺少 1～3 段零星小缺口 | 确认非转换遗漏、单次连续 1～3 段（≤ 300 字）且边界唯一（不设全书累计上限）：拟 3 候选按上下文/人物性格/明快无歧义自主择优，走 `apply_cn_source_patch.ps1 -AutoSmallGap`（先 dry-run 再 Apply）一路续跑至导出 |
| 冻结中文来源连续缺 ≥ 4 段（或单次超 300 字） | 仅连续大段缺译需停止提交，按 `docs\SOURCE_PATCH_AND_OMISSION.md` 走人工确认和受控补订/省略流程 |
| 单侧特典 / 店铺 SS / 宣传页缺失 | 确认具备明确非正文特征（非正编章节）时，AI 自主标 `drop_non_body` 并在最终报告汇总 |
| 日文图片承载正文但 TXT 缺失 | 按 `docs\IMAGE_RECOVERY.md` 做两遍视觉核对和受控来源恢复 |
| 已完成项目需要图片正文维护 | 只用 `maintenance\completed-jp-image-recovery` 的完成态入口 |
| 已完成项目只需交付命名/布局升级 | 用户批准后使用 `maintenance\completed-export-upgrade\upgrade_completed_export.ps1`，先 dry-run 再 Apply，保留批次和完成状态 |

## 完成

1. `state.json.completed=true` 且 `current_job_id=null`。
2. 运行 `merge_alignment_batches.ps1`，确认全局覆盖和报告有效。
3. 运行 `export_aligned_txt.ps1`。
4. 核对 `book.json.final_output_dir\<book-id>_aligned.txt` 和其 `tmp\export` 中的 `aligned.tsv`、`aligned_cn.txt`、`merge-report.json` 均存在且非空。
5. 核对 `PROGRESS.md` 为 `export_complete`，最后事件为 `export_completed` 或完成态交付维护的 `completed_export_upgraded`；`show_alignment_next_action.ps1` 返回 `done`。

## 禁止

- 不手改 `state.json`、`blocks.tsv`、validated、批次映射、活动日志或进度文件。
- 不把正文写入日志、说明文件或聊天总结。
- 不用 `drop_non_body` 掩盖正文缺译，不用 `-AllowReview` 推进正式游标。
- 不重新初始化旧书，不创建一次性修复脚本，严禁使用后台子代理或让第二个任务处理同一本书。
