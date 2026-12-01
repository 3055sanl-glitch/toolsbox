# 从备份恢复 · Runbook（M3）

> 恢复前提：拿到一个 `workbench-backup-YYYYMMDD-HHMMSS.zip`（或分卷 `.001/.002…`）。
> 核心原则：**先读 format_version 再决定怎么解**；`SHA256SUMS` 必须在解包前校验；恢复前自动先快照当前数据。

## 手动恢复步骤（命令行演练，用于验收记录 RTO）

1. **准备干净目录**
   ```bash
   mkdir -p /tmp/wb-restore && cd /tmp/wb-restore
   cp ~/Workbench/Backups/workbench-backup-YYYYMMDD-HHMMSS.zip .
   ```

2. **分卷拼接**（仅当有多个 `.001/.002…`）
   ```bash
   cat workbench-backup-*.zip.* > workbench-backup-merged.zip
   # 用 manifest.json 的 parts 数组核对顺序与每卷 sha256
   ```

3. **校验 SHA256SUMS**（解包前）
   ```bash
   unzip -p workbench-backup-*.zip SHA256SUMS | shasum -a 256 -c -
   ```

4. **解包**
   ```bash
   unzip workbench-backup-*.zip -d unpacked
   ```

5. **恢复数据**（先备份当前数据！）
   ```bash
   mv ~/Workbench ~/Workbench.before-restore-$(date +%Y%m%d%H%M%S)
   mkdir -p ~/Workbench
   cp -R unpacked/files ~/Workbench/Files
   cp unpacked/db/workbench.sqlite ~/Workbench/workbench.sqlite
   # 迁移文件在 unpacked/migrations/，重放：
   for f in unpacked/migrations/*.sql; do sqlite3 ~/Workbench/workbench.sqlite < "$f"; done
   ```

6. **核对**（恢复后必须与备份前一致）
   ```bash
   sqlite3 ~/Workbench/workbench.sqlite "SELECT COUNT(*) FROM todos WHERE deleted_at IS NULL;"
   sqlite3 ~/Workbench/workbench.sqlite "SELECT COUNT(*) FROM files;"
   sqlite3 ~/Workbench/workbench.sqlite "SELECT created_at FROM messages ORDER BY seq DESC LIMIT 1;"
   ```
   三项分别与 `manifest.json` 的 `files.count`、`db` 条目数与备份前记录的值比对。

7. **记录 RTO**：从开始解包到服务恢复的时间，写入验收记录。

## 失败处理

- `SHA256SUMS` 校验失败：包损坏，停止恢复，重新从坚果云下载。
- `format_version` 高于本 App 支持：升级 App 后再恢复，不要强行解包。
- 加密包（`.zip.age`）：需要口令；口令不存本地，丢失即不可恢复。
