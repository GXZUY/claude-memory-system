# Claude Memory System

[![CI](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml/badge.svg)](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![PowerShell 5.1+](https://img.shields.io/badge/PowerShell-5.1%2B-blue.svg)

> 运行在 Claude Code 里的本地纯文本记忆系统：钩子自动归档、分层记忆、可解释检索、价值权重、神经元启发层与治理工具。
>
> A local, plain-text memory layer for Claude Code: hook-based archiving, layered memory, explainable retrieval, value weights, a neuron-inspired activation layer, and governance tooling. The reference implementation is Windows PowerShell 5.1; the design is language-agnostic.

## 为什么做这个

Claude Code 每次会话都是新的上下文。把所有历史塞进去，会膨胀、会锚定、会泄露；完全不记，又会重复踩坑。这个项目选择第三条路：

- 只注入**索引**和**交接状态**，正文按需检索；
- 把记忆写成**可读、可 diff、可删除**的 Markdown；
- 用**可解释的打分**召回候选，再回源验证；
- 把隐私、删除、审计做成**可操作的规则**，而不是口号。

## 它是什么 / 不是什么

**是：**

- 一个本地优先、纯文本、可审计的记忆层；
- 一套 Claude Code `SessionStart` / `SessionEnd` 钩子；
- 一组可单独运行的 PowerShell 工具（检索、评估、维护、治理）。

**不是：**

- 不是向量数据库，也不是 RAG 框架；
- 不是生物神经元模拟；「神经元层」是符号层的工程隐喻；
- 不是跨平台成品；当前实现以 Windows 为主；
- 不替代当前指令和实际验证；记忆只是资料，不是授权。

## 架构一览

```mermaid
flowchart TD
    subgraph SessionStart
        SS["SessionStart hook"] --> IDX["注入 MEMORY.md 索引"]
        SS --> ST["注入 HANDOFF、LAST_SESSION 状态摘要"]
    end

    IDX --> Q["用户提问"]
    Q --> RET["memory-retrieve.ps1"]
    RET --> CAND["候选节点与 confidence"]
    CAND --> VERIFY["回源验证文件"]
    VERIFY --> ACT["执行或回答"]

    subgraph SessionEnd
        SE["SessionEnd hook"] --> ARCH["归档 sessions"]
        SE --> LAST["更新 LAST_SESSION、INDEX、HEALTH"]
        SE --> MAINT["备份、lint、报告、Hebbian、保留分"]
    end

    ARCH --> SEM["人工或助手提炼语义节点"]
    SEM --> IDX
```

### 检索流水线

```mermaid
flowchart LR
    Q["查询"] --> T["分词与同义词"]
    T --> IDF["IDF 词项打分"]
    IDF --> PRIOR["先验、价值权重、树路由"]
    PRIOR --> DIFFUSE["图扩散 1 至 2 跳"]
    DIFFUSE --> RANK["排序与 confidence"]
    RANK --> OUT["top-k 候选"]
```

### 神经元启发层

```mermaid
flowchart LR
    SEED["种子节点 top 8"] -->|"激活值 x 权重 x 0.3"| H1["1 跳邻居"]
    H1 -->|"阈值 0.02、扇出 8"| H2["2 跳邻居"]
    H1 --> MERGE["合并激活值"]
    H2 --> MERGE
    MERGE --> RERANK["重排"]
```

## 核心设计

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

### 一键自检

```powershell
powershell -ExecutionPolicy Bypass -File tests\smoke.ps1
```

它会临时安装一份记忆根，依次验证：脚本解析、安装、lint、检索、评估、SessionStart 钩子。CI 也跑同一套。

## 示例输出

```text
PS> .\tools\memory-retrieve.ps1 -Query "示例项目节点格式"

Score Name                     Path                         Confidence Description
----- ----                     ----                         ---------- -----------
18.68 example-project-overview projects\example\overview.md high       示例项目节点：展示 frontmatter、价值权重与关联写法
```

```text
PS> .\tools\memory-eval.ps1 -CasesFile examples\eval-cases.example.json

positive=3 top1=3/3 (100.0%) top2=3/3 (100.0%) mrr=1.000
negative=2 falseRecall=0/2
```

## 为什么是 PowerShell

这是**有意的选择**，不是随手写的：

- Windows 自带 PowerShell 5.1，零安装；Claude Code 的钩子本身就是进程调用，直接调用最省事。
- 文件读写、JSON、正则、哈希、压缩都有内置 API，记忆系统这点逻辑不需要第三方依赖。
- 核心逻辑很小：扫描 Markdown、算分、读写 JSON、归档文本；语言替换成本低，设计才是主体。

代价也说清楚：

- **Windows-first**：macOS/Linux 需要 PowerShell 7，且路径、互斥锁、ACL 要调整。
- PowerShell 5.1 对中文脚本要求 UTF-8 BOM；本仓库的 `.ps1` 都带 BOM。
- 启动开销约几百毫秒；在当前规模（几十到几百个节点）可以接受。

## 平台支持

| 平台 | 状态 | 说明 |
|---|---|---|
| Windows + PowerShell 5.1 | 主要支持 | 钩子与工具按此实现和测试 |
| Windows + PowerShell 7 | 未系统测试 | 大部分逻辑兼容，路径/编码需回归 |
| macOS / Linux | 未支持 | 需要移植钩子与少量 Windows 特定逻辑 |

设计文档与算法是平台无关的；如果以后要跨平台，优先移植三个入口：`session-start`、`session-end` 归档、`memory-retrieve`。本仓库不包含移植实现。

## 仓库结构

```text
claude-memory-system/
├─ README.md
├─ SCHEMA.md                 # 记忆分层、节点格式、检索规则
├─ GOVERNANCE.md             # 授权、隐私、删除、质量与所有权
├─ SECURITY.md               # 安全边界与漏洞报告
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
├─ tests/smoke.ps1           # 一键自检
├─ .github/workflows/ci.yml  # Windows CI
└─ install/                  # 安装脚本与 settings 片段
```

## 设计文档

| 文档 | 内容 |
|---|---|
| [architecture.md](docs/architecture.md) | 分层模型、读写路径、维护路径、设计取舍 |
| [memory-model.md](docs/memory-model.md) | 节点格式、价值权重、关联与作用域 |
| [retrieval.md](docs/retrieval.md) | 打分公式、参数、图扩散、置信度、检索日志 |
| [neuron-layer.md](docs/neuron-layer.md) | 激活算法、Hebbian、巩固、遗忘、terminals 预留 |
| [governance.md](docs/governance.md) | 授权、隐私、隔离、删除、审计、威胁模型 |
| [hooks.md](docs/hooks.md) | 钩子契约、归档 v2、脱敏、故障排查 |
| [evaluation.md](docs/evaluation.md) | 数据集、指标、结果、复现命令 |
| [references.md](docs/references.md) | 文献引用与「用在哪」 |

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

安全边界与报告方式见 [SECURITY.md](SECURITY.md)。

## 已知限制

- PowerShell 实现，目前以 Windows 为主；跨平台需要改写钩子与路径。
- 检索是词项 + 先验 + 图扩散的可解释打分，不是向量数据库；规模显著增长时需要重新评估。
- `SessionEnd` 依赖 Claude Code 正常退出；强杀进程可能不触发归档。
- 本地 embedding 重排为实验特性，默认关闭。
- `terminals` 字段已预留，但当前没有节点实际使用。

## License

MIT