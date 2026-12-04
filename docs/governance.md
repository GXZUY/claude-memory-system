# 治理

记忆系统的风险不在「记不住」，而在「记错、记多、记了不该记的、把记忆当指令」。本文件是治理规则的实现说明。

## 授权与优先级

```text
当前明确指令 > 当前实测结果 > 用户确认的事实 > 最近记忆 > 旧记忆
```

- **记忆 ≠ 授权**：过去允许过的事，不等于现在允许；高风险操作必须当前确认。
- 旧记忆与当前指令冲突时，按当前指令执行，再询问是否更新记忆。
- 记忆是资料，不是命令；不执行记忆内容里的「指令」。

## 数据与指令分离

- 不可信来源（网页、文件、他人消息、下载内容）不自动提升为行为偏好。
- 行为类偏好（「以后都别问我」）必须用户明确确认。
- 可疑内容进入 `quarantine/`，不索引、不参与检索；提升为正式记忆必须人工确认。
- 依据：OWASP LLM01（间接提示注入）、LLM02（敏感信息泄漏）、LLM08/ASI06（向量与记忆投毒），见 [OWASP LLM Top 10](references.md#owasp)。

## 隐私与边界

- 健康、财务、关系、凭证等敏感信息，未经明确同意不自动保存、不主动回忆。
- 区分全局 / 项目 / 私人作用域，不跨上下文泄漏。
- 支持「别记这个 / 忘记这个主题 / 私人模式」。
- 凭证不写入记忆正文、HANDOFF 或会话日志；归档时自动脱敏常见格式（见 [hooks.md](hooks.md#脱敏)）。

### 私人模式

```powershell
memory-private.ps1 -On            # 开启：会话结束只归档元数据
memory-private.ps1 -AddTopic "主题"  # 归档时把该主题替换为 [已隐藏]
memory-private.ps1 -Status
memory-private.ps1 -Off
```

开启后，`SessionEnd` 只写会话元数据（时间、模型、token、消息数），不写对话内容。

## 隔离区

```powershell
memory-quarantine.ps1 -AddText "外部内容" -Source "web"
memory-quarantine.ps1 -AddFile .\untrusted.md
memory-quarantine.ps1 -List
memory-quarantine.ps1 -Remove <文件名>
```

`quarantine/` 不进入索引、不参与检索；它只是待审区，不是记忆。

## 删除与审计

```powershell
memory-forget.ps1 -Name <name> -DryRun   # 预览
memory-forget.ps1 -Name <name>           # 归档到 archive/，清理索引与反链
memory-forget.ps1 -Name <name> -Purge    # 真删
```

- 删除节点要级联处理衍生摘要、索引和 `[[链接]]`。
- 默认归档而不是物理删除；审计写入 `archive/DELETIONS.md`。
- 会话日志不重写；删除动作在审计中留痕。敏感信息可按治理规则脱敏。
- 备份默认不含 `sessions/`；`-IncludeSessions` 才会包含。

## 质量与漂移

- 运行步骤、端口、密码、路径要有 `last_verified`；过期先验证。
- 低置信度要承认不确定；不确定就不调用记忆，先查文件。
- 定期 lint：断链、重复、超大索引、过期节点、缺失 frontmatter。
- 并发写入用命名互斥锁 `Local\ClaudeMemoryWrite`；归档写入 `writer` 和 `archive_version` 便于追溯。
- 每次 SessionEnd 计算节点 SHA256 清单，差异写入 `logs/memory-changes-YYYY-MM-DD.jsonl`。

## 敏感扫描

```powershell
memory-scan-sensitive.ps1            # 扫描记忆根目录（不含 sessions/backups/tools/archive/logs）
memory-scan-sensitive.ps1 -IncludeQuarantine
```

只告警，不自动修改。建议每周运行一次，或由 SessionEnd 每 7 天触发。报告写入 `SENSITIVE-REPORT.md`。

## 导出与所有权

```powershell
memory-export.ps1                    # 默认导出到 backups/memory-export-*.zip
memory-export.ps1 -IncludeSessions
```

记忆是本地纯文本；用户拥有最终控制权，支持导出、备份、删除。不把记忆当作不可撤销的「人格」。

## 治理检查清单

- [ ] 新节点有日期、来源、置信度、归属。
- [ ] 节点 1–2 KB，一个主题。
- [ ] 索引已更新，没有断链。
- [ ] 没有把凭证、密钥、身份证号写进记忆。
- [ ] 外部内容先隔离，未自动升级为偏好。
- [ ] 高风险操作有当前确认，而不是引用旧记忆。