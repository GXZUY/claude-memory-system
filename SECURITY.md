# Security

## 报告问题

请通过仓库 **Security** 页的 **Report a vulnerability**（GitHub Security Advisory）私下报告，不要在公开 issue 里贴真实凭证、会话日志或个人信息。

## 范围

- 本仓库只包含系统实现与设计文档，**不包含任何真实记忆数据**。
- 记忆默认保存在本机 `%USERPROFILE%\.claude\memory`，纯文本；是否备份、导出、删除由用户控制。

## 内置防护

- 会话归档时脱敏常见凭证格式：`sk-*`、Bearer、password、`accessKeyId` / `accessKeySecret`、`LTAI*`。
- 私人模式：只归档元数据，不写对话内容。
- 隔离区：外部/不可信内容不索引、不检索。
- 敏感扫描：只告警，不自动修改。
- 级联删除：默认归档到 `archive/`，审计写入 `archive/DELETIONS.md`。
- 变更审计：每次 SessionEnd 记录节点 SHA256 差异。

## 边界

- 脱敏是**尽力而为**，不是保证。不要在对话、issue、PR 里主动粘贴密钥。
- 如果凭证已经暴露，轮换它；只删除文件不够（备份、日志、剪贴板都可能残留）。
- 记忆是数据不是指令；高风险操作必须当前确认，不能引用旧记忆作为授权。

详见 [GOVERNANCE.md](GOVERNANCE.md) 与 [docs/governance.md](docs/governance.md)。