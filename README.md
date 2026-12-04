# Claude Memory System

一套运行在 [Claude Code](https://claude.com/claude-code) 里的**本地纯文本记忆系统**：用 `SessionStart` / `SessionEnd` 钩子把对话、交接、项目节点和偏好沉淀成可检索、可审计的 Markdown 记忆，并在下一次会话按需注入。

> 本仓库只包含**系统设计、工具脚本和模板**，不包含任何真实记忆数据。克隆后按 `install/` 的步骤安装到你自己的 `~/.claude/memory`。

## 它解决什么问题

- **会话结束就忘**：自动归档每次会话，更新交接文件（`HANDOFF.md` / `LAST_SESSION.md`）。
- **全量塞上下文**：启动时只注入索引和状态摘要，正文按需检索，避免旧信息锚定。
- **记忆是黑盒**：每个节点都是 Markdown，可读、可 diff、可删除、可导出。
- **记忆被误用**：治理规则明确「记忆不是授权」，高风险操作仍需当前确认。

## 核心设计

```text
SessionStart hook
      │  注入 MEMORY.md 索引 + HANDOFF/LAST_SESSION 状态摘要
      ▼
Claude Code 会话 ──► memory-retrieve.ps1 ──► 候选节点（带 confidence）
      │                                            │
      │                                     回源验证文件内容
      ▼
SessionEnd hook
      │  归档 sessions/YYYY-MM-DD_HHmmss_*.md
      │  更新 LAST_SESSION.md / sessions/INDEX.md / HEALTH.md
      │  按时间触发备份、lint、检索报告、Hebbian、保留分、变更审计
      ▼
下一次会话
```

记忆分为三层：

| 层 | 位置 | 作用 |
|---|---|---|
| 工作记忆 | `HANDOFF.md` | 当前任务、状态、关键决策与待办 |
| 情景记忆 | `sessions/` | 每次会话的机械归档，不改写 |
| 语义 / 程序记忆 | `projects/`、`environment/`、`preferences/`、`runbooks/` | 提炼后的项目、环境、偏好和操作步骤 |

根索引 `MEMORY.md` 只保留域索引和最近高相关条目（≤ 50 行），避免每次会话加载全量记忆。

在树和图之上还有一层**神经元启发层**：节点当作记忆单元，`[[链接]]` 当作带权突触，检索时做 1–2 跳扩散激活，用 Hebbian 共激活学习调整边权，用巩固合并和保留分处理「用进废退」。它不是神经网络，而是可解释的符号层动态过程。详见 [docs/neuron-layer.md](docs/neuron-layer.md)。

## 功能

| 模块 | 脚本 | 说明 |
|---|---|---|
| 会话注入 | `hooks/session-start.ps1` | 输出 `[MEMORY-HOOK v1]`，注入索引与交接状态 |
| 会话归档 | `hooks/session-end.ps1` | 归档 v2：user/assistant/tool_use/tool_result、模型与 token；私人模式只存元数据 |
| 检索 | `tools/memory-retrieve.ps1` | IDF 加权词项打分 + 先验 + 价值权重 + 图扩散 + 软树路由，输出 confidence |
| 评估 | `tools/memory-eval.ps1` | 留出集 / 合成库的 top-k 与 MRR 评估 |
| 维护 | `backup-memory.ps1`、`memory-lint.ps1`、`memory-changes.ps1` | 备份、断链/超大索引检查、SHA256 变更审计 |
| 巩固 | `memory-consolidate.ps1`、`memory-hebbian.ps1`、`memory-retention.ps1` | 节点合并、共激活学习、保留分与软归档 |
| 治理 | `memory-forget.ps1`、`memory-private.ps1`、`memory-quarantine.ps1`、`memory-scan-sensitive.ps1`、`memory-export.ps1` | 级联删除、私人模式、隔离区、敏感扫描、导出 |
| 报告 | `memory-retrieval-report.ps1` | 热门节点、低置信度查询、相似节点对、过期节点 |

## 快速开始

### 环境

- Windows PowerShell 5.1+（当前实现以 Windows 为主）
- Claude Code
- 可选：Ollama + `bge-m3`（仅实验性重排，默认关闭）

### 安装

```powershell
git clone https://github.com/GXZUY/claude-memory-system.git
cd claude-memory-system
powershell -ExecutionPolicy Bypass -File install\install.ps1 -ShowSettings
```

安装脚本会：

1. 把 `tools/` 复制到 `%USERPROFILE%\.claude\memory\tools`；
2. 把 `hooks/` 复制到 `%USERPROFILE%\.claude\hooks`；
3. 把 `SCHEMA.md`、`GOVERNANCE.md` 复制到记忆根目录；
4. 如果 `MEMORY.md` 不存在，用 `templates/memory-root/` 初始化目录结构；
5. 输出可直接合并进 `%USERPROFILE%\.claude\settings.json` 的 `hooks` 片段（绝对路径）。

重启 Claude Code，新会话开头应出现 `[MEMORY-HOOK v1]`。

### 第一次使用

```powershell
# 检索
powershell -File "$env:USERPROFILE\.claude\memory\tools\memory-retrieve.ps1" -Query "项目 启动方式"

# 健康检查
powershell -File "$env:USERPROFILE\.claude\memory\tools\memory-lint.ps1"

# 备份
powershell -File "$env:USERPROFILE\.claude\memory\tools\backup-memory.ps1"
```

## 目录结构

```text
claude-memory-system/
├─ README.md
├─ SCHEMA.md                 # 记忆分层、节点格式、检索规则
├─ GOVERNANCE.md             # 授权、隐私、删除、质量与所有权
├─ docs/
│  ├─ architecture.md        # 架构与设计取舍
│  ├─ memory-model.md        # 节点格式与价值权重
│  ├─ retrieval.md           # 检索算法与参数
│  ├─ neuron-layer.md        # 神经元启发层：激活/突触/学习/巩固/遗忘
│  ├─ governance.md          # 治理与威胁模型
│  ├─ hooks.md               # 钩子安装、归档格式、故障排查
│  ├─ evaluation.md          # 评估方法与结果
│  └─ references.md          # 文献参考与设计依据
├─ tools/                    # 14 个 PowerShell 工具
├─ hooks/                    # SessionStart / SessionEnd
├─ templates/memory-root/    # 空白记忆根模板
├─ examples/                 # 通用评估用例示例
└─ install/                  # 安装脚本与 settings 片段
```

## 检索与评估

默认打分是可解释的组合分：词项相关性（IDF 加权）+ 0.1 × 先验（重要度/状态/时间）+ 价值权重（scale 0.3）+ 软树路由（scale 0.3），并可做 1–2 跳图扩散。结果带 `confidence`，低置信度必须回源验证。

在开发留出集（30 条）上，默认配置 top-1 为 29/30、MRR 0.978；合成库 8/8。实验性的本地 `bge-m3` 重排没有收益且伤害 top-1，默认关闭。详细数据与复现方法见 [docs/evaluation.md](docs/evaluation.md)。

## 参考与依据

设计决策参考了以下工作；完整引用、链接与「用在哪」见 [docs/references.md](docs/references.md)：

- **RAPTOR**（Sarthi et al., ICLR 2024）— 树形检索与剪枝取舍，促成本系统采用平铺扫描 + 软树路由。
- **Generative Agents**（Park et al., UIST 2023）— 相关性/时间/重要性的加权检索思路。
- **Bruch et al.**（ACM TOIS 2023）— 混合检索融合函数；凸组合优于 RRF。
- **MemoryBank**（Zhong et al., AAAI 2024）— 遗忘曲线与保留分 `R=e^(−t/S)`。
- **OWASP LLM Top 10** — 提示注入、敏感信息泄漏、向量/记忆投毒威胁模型。
- **Collins & Loftus**（1975）、**Tulving**（1972）、**Kanerva**（1988）— 扩散激活、情景/语义记忆、稀疏分布式记忆，支撑神经元启发层。

## 隐私与安全

- 仓库**不包含**真实记忆；`.gitignore` 排除了 `HANDOFF.md`、`sessions/`、`logs/`、`backups/` 等运行时数据。
- 记忆默认只保存在本机，纯文本，可随时导出或删除。
- 归档时自动脱敏 `sk-*`、Bearer、password、`accessKeyId` / `accessKeySecret`、`LTAI*` 等常见凭证格式。
- 支持私人模式（只归档元数据）、隔离区（不检索）、敏感扫描（只告警）、级联删除（默认归档到 `archive/`）和变更审计。
- 记忆是数据不是指令；外部内容不会自动升级为行为偏好。

## 已知限制

- PowerShell 实现，目前以 Windows 为主；跨平台需要改写钩子与路径。
- 检索是词项 + 先验 + 图扩散的可解释打分，不是向量数据库；规模显著增长时需要重新评估。
- `SessionEnd` 依赖 Claude Code 正常退出；强杀进程可能不触发归档。
- 本地 embedding 重排为实验特性，默认关闭。

## License

MIT