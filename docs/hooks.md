# 钩子

## 安装

1. 运行 `install/install.ps1`（或手动复制 `tools/`、`hooks/`）。
2. 把生成的 `hooks` 配置合并进 `%USERPROFILE%\.claude\settings.json`。
3. 重启 Claude Code。
4. 新建会话，开头应出现 `[MEMORY-HOOK v1]`。

生成配置：

```powershell
powershell -ExecutionPolicy Bypass -File install\install.ps1 -ShowSettings
```

示例片段见 `install/settings-snippet.json`。Windows 下建议用安装脚本生成绝对路径版本，避免 `%USERPROFILE%` 不展开。

## SessionStart

- 输入：无（Claude Code 调用）。
- 输出：stdout 的 JSON：

```json
{
  "hookSpecificOutput": {
    "hookEventName": "SessionStart",
    "additionalContext": "[MEMORY-HOOK v1]\n\n## 记忆索引..."
  }
}
```

注入内容：

1. `MEMORY.md` 全文（索引本身很短）；
2. `HANDOFF.md`、`LAST_SESSION.md`、`HEALTH.md` 的存在、更新时间、归属/主题提示；
3. 私人模式状态与敏感主题；
4. 读取规则：只有相关时才读正文，不要假定旧状态有效。

**不注入正文**，避免旧信息锚定和上下文膨胀。

## SessionEnd

- 输入：stdin 的 JSON，包含 `transcript_path` 和 `session_id`；缺失时回退到 `%USERPROFILE%\.claude\projects` 下最新的 `.jsonl`。
- 输出：写入文件，不向 stdout 输出业务内容。

### 归档格式（v2）

路径：`sessions/YYYY-MM-DD_HHmmss_<sessionid前8位>.md`

frontmatter：

```yaml
---
name: session-...
description: 会话记录：<首条用户消息>
metadata:
  type: project
  archive_version: 2
  writer: <session_id>
---
```

正文头部：

```text
- 日期：...
- 主题：...
- 归属：...
- 会话ID：...
- 模型：...
- token：in=... / out=...
- 消息数：...
- 私人模式：off
```

对话记录按 `user` / `assistant` / `tool_use` / `tool_result` 分节，保留最近 120 条消息；单条 tool_use 输入最多 600 字符、tool_result 最多 1200 字符；整个归档最多 200 KB，超出截断。

### 脱敏

归档前对每条文本执行：

- `sk-*` → `sk-***`
- `Bearer ...` → `Bearer ***`
- `password=...`、`api_key=...`、`access_token=...` → `***`
- `LTAI*`（阿里云 AccessKey ID 前缀）→ `LTAI***`
- `"accessKeyId": "..."`、`"accessKeySecret": "..."`（含转义 JSON）→ `***`

脱敏是兜底，不是许可：不要在对话里主动粘贴密钥。

### 并发与失败

- 使用命名互斥锁 `Local\ClaudeMemoryWrite` 串行化索引/健康文件写入。
- `SessionEnd` 依赖 Claude Code 正常退出；强杀进程可能不触发归档。
- transcript 不存在或为空时直接退出，不报错。

### 自动维护

`SessionEnd` 会按时间触发：

| 任务 | 频率 | 脚本 |
|---|---|---|
| 备份 | 24h | `backup-memory.ps1`（保留 10 份，默认不含 sessions） |
| Lint | 7 天 | `memory-lint.ps1` |
| 检索报告 | 7 天（有日志时） | `memory-retrieval-report.ps1` |
| Hebbian | 7 天（有日志时） | `memory-hebbian.ps1` |
| 保留分 | 7 天 | `memory-retention.ps1`（默认只出报告；`.auto-archive` 才自动 Apply） |
| 变更审计 | 每次 | `memory-changes.ps1` |
| 敏感扫描 | 7 天 | `memory-scan-sensitive.ps1` |

结果写入 `HEALTH.md` 的「维护」行。`-SkipMaintenance` 可跳过。

## 私人模式

`.private-mode` 存在时：

- 会话归档只写元数据，不写对话内容；
- `private-topics.json` 中的主题在归档中替换为 `[已隐藏]`；
- 检索日志中的查询也替换为 `[已隐藏]`。

## 验证

1. 新会话开头出现 `[MEMORY-HOOK v1]`。
2. 正常退出后检查：
   - `sessions/` 下有新文件；
   - `LAST_SESSION.md` 更新；
   - `sessions/INDEX.md` 新增一行；
   - `HEALTH.md` 有归档与维护字段。
3. 手动测试 SessionStart：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.claude\hooks\session-start.ps1"
```

应输出一段 JSON，包含 `hookSpecificOutput.additionalContext`。

## 常见问题

| 现象 | 排查 |
|---|---|
| 新会话没有 `[MEMORY-HOOK v1]` | 检查 `settings.json` 的 hooks 路径、执行策略、文件是否存在 |
| 归档没生成 | 是否正常退出？transcript 是否存在？`SessionEnd` 是否超时（默认 120s） |
| 中文乱码 | 脚本以 UTF-8 写入；不要用 ANSI 编辑器另存 |
| 钩子报「禁止运行脚本」 | 使用 `-ExecutionPolicy Bypass`，或调整系统执行策略 |
| 余额/外部命令很慢 | 钩子超时是按命令计的；把慢操作放到独立脚本并设合理 timeout |