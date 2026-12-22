# Claude Memory System

[![CI](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml/badge.svg)](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform: Windows](https://img.shields.io/badge/platform-Windows%2010%2B-0078D4)
![Claude Code](https://img.shields.io/badge/Claude%20Code-hooks-5A45FF)

[English](README.md) | **简体中文**

> 运行在 Claude Code 里的本地纯文本记忆系统：钩子自动归档、分层记忆、可解释检索、价值权重、神经元启发层与治理工具。不需要向量数据库，不依赖外部服务。

Claude Code 每次会话都是新的上下文。把所有历史塞进去，会膨胀、会锚定、会泄露；完全不记，又会重复踩坑。这个项目选择第三条路：

- 只注入**索引**和**交接状态**，正文留在磁盘、按需检索；
- 把记忆写成**可读、可 diff、可删除**的 Markdown；
- 用**可解释的打分**召回候选，再回源验证；
- 把隐私、删除、审计做成**可操作的规则**，而不是口号。

## 示例

```text
PS> .\tools\memory-retrieve.ps1 -Query "示例项目节点格式"

Score Name                     Path                         Confidence Description
----- ----                     -----                         ---------- -----------
18.68 example-project-overview projects\example\overview.md high       示例项目节点：展示 frontmatter、价值权重与关联写法
```

```text
PS> .\tools\memory-eval.ps1 -CasesFile examples\eval-cases.example.json

positive=3 top1=3/3 (100.0%) top2=3/3 (100.0%) mrr=1.000
negative=2 falseRecall=0/2
```

> 输出取自仓库内置示例，不是基准测试。

## 快速开始

### 环境

- Windows PowerShell 5.1+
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

## 架构一览

> 以下为静态 PNG，源文件在 [`docs/diagrams/`](docs/diagrams/)，页面按 860px 显示，避免 GitHub Mermaid 渲染或浏览器翻译导致图不显示。

<img src="docs/diagrams/architecture.png" width="860" alt="整体架构">

> 一次完整的记忆生命周期：上一次会话结束 → 归档/提炼 → 下一次会话注入 → 检索 → 回答。

### 检索流水线

<img src="docs/diagrams/retrieval-pipeline.png" width="860" alt="检索流水线">

> 查询 → 分词与同义词 → IDF 词项打分 → 先验/价值权重/树路由 → 图扩散 → 排序与 confidence。

### 神经元启发层

<img src="docs/diagrams/neuron-layer.png" width="860" alt="神经元启发层">

> 种子节点按边权与衰减扩散到 1–2 跳邻居，再合并激活值并重排。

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
| 检索钩子 | `hooks/memory-candidates.ps1` | 每次提问注入最多 3 条经门控的锚点 + 神经元补充（PPR/2 跳，带 `via` 路径） |
| 写入守卫 | `hooks/memory-lint-guard.ps1` | 修改记忆 Markdown 后自动 lint 并回传结果 |
| 阅读学习 | `hooks/memory-read-log.ps1` | 记录记忆节点实际被 Read 的事件；Hebbian 以真实阅读（1.0）为主、检索共现（0.2）为辅 |
| 归档兜底 | `hooks/memory-archive-sweep.ps1` | SessionStart 时补归档当前项目漏掉的会话 |
| 会话归档 | `hooks/session-end.ps1` | 归档 v2：user/assistant/tool_use/tool_result、模型与 token；私人模式只存元数据 |
| 检索 | `tools/memory-retrieve.ps1` | IDF 加权词项 + 别名 + 实体门槛 + 稀有词锚点排序 + 先验 + 价值权重 + 软树路由；输出 `anchors` / `supplements` |
| 评估 | `tools/memory-eval.ps1`、`tools/memory-eval-anchor.ps1` | top-k/MRR 评估 + 锚点/补充/负例端到端检查 |
| 维护 | `backup-memory.ps1`、`memory-lint.ps1`、`memory-changes.ps1` | 备份、断链/超大索引检查、SHA256 变更审计 |
| 巩固 | `memory-consolidate.ps1`、`memory-hebbian.ps1`、`memory-retention.ps1`、`memory-link.ps1`、`memory-distill.ps1` | 节点合并、真实阅读共激活、保留分与软归档、写入期接线建议、枢纽蒸馏候选 |
| 治理 | `memory-forget.ps1`、`memory-private.ps1`、`memory-quarantine.ps1`、`memory-scan-sensitive.ps1`、`memory-export.ps1` | 级联删除、私人模式、隔离区、敏感扫描、导出 |
| 报告 | `memory-retrieval-report.ps1` | 热门节点、低置信度查询、相似节点对、过期节点 |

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

## 评估

评估是仓库的一部分，不是事后补的。

- 当前开发留出集（30 条，2026-12-04）基线：**top-1 23/30、top-2 26/30、MRR 0.839**。
- 2026-12-21 描述与语料修复后：dev holdout **30/30**、sealed2 **20/20**（均已调参，top-2/MRR 1.000）、cases 19/19。
- 未调参检查：sealed6 复跑 **18/20**（原 19/20）；新建 sealed7 只跑一次 **20/20**（top-2/MRR 1.000）。
- 2026-12-04 基线为 23/30、14/20；这次提升来自节点描述/关键词修复，不是打分器改动。旧 29/30 早于语料扩写，不可直接比较。
- 本地 bge-m3 重排无收益，默认关闭。

完整协议、数据与复现命令见 [docs/evaluation.md](docs/evaluation.md)。

## 和其他方案的区别

| | Claude Memory System | 只用 `CLAUDE.md` | 向量数据库类记忆框架 |
|---|---|---|---|
| 存储 | 纯 Markdown | 纯 Markdown | 向量 + 数据库/服务 |
| 会话归档 | `SessionEnd` 钩子自动完成 | 手动 | 取决于插件/工作流 |
| 检索 | 可解释的词项打分 + 先验 + 图扩散，带 confidence | 无——整份文件注入 | 语义相似度，通常不透明 |
| 可审计 / 可 diff | 是 | 是 | 部分 |
| 评估套件 | 内置（开发集 + sealed 集，MRR） | — | 参差不齐 |
| 运行时依赖 | 除 PowerShell 外无 | 无 | 数据库 / embedding 模型 |
| 平台 | Windows 优先 | 任意 | 通常跨平台 |

> 这是类别层面的对比，不是基准测试；其他项目也在快速演进，请以各自最新文档为准。

## 隐私与安全

- 仓库**不包含**真实记忆；`.gitignore` 排除了 `HANDOFF.md`、`sessions/`、`logs/`、`backups/` 等运行时数据。
- 记忆默认只保存在本机，纯文本，可随时导出或删除。
- 归档时自动脱敏常见凭证格式：`sk-*`、Bearer、password、`accessKeyId` / `accessKeySecret`、`LTAI*`。
- 治理能力：
  - 私人模式：只归档元数据；
  - 隔离区：外部/不可信内容不进入检索；
  - 敏感扫描：只告警，不自动修改；
  - 级联删除：默认归档到 `archive/`，`-Purge` 才真正删除；
  - 变更审计：SHA256 基线 + 差异日志。
- 记忆是数据不是指令；外部内容不会自动升级为行为偏好。

安全边界与报告方式见 [SECURITY.md](SECURITY.md)。

## 已知限制

- PowerShell 实现，目前以 Windows 为主；跨平台需要改写钩子与路径。
- 检索是词项 + 先验 + 图扩散的可解释打分，不是向量数据库；规模显著增长时需要重新评估。
- `SessionEnd` 依赖 Claude Code 正常退出；强杀进程可能不触发归档。
- 本地 embedding 重排为实验特性，默认关闭。
- `terminals` 字段已预留，但当前没有节点实际使用。

## 设计文档

设计文档目前以中文撰写；英文 README 概括了核心思路，欢迎翻译贡献。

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

## 参与贡献

特别欢迎这些帮助：

- Linux / macOS 移植（钩子 + 路径/锁）；
- 设计文档的英文翻译；
- 15 秒演示录像 / GIF；
- 可复现的 bug 报告与检索评估用例。

如果这个项目帮你省掉了每次重新解释项目背景的麻烦，点个 star 能让更多人找到它。

## License

MIT
