# Claude Memory System

[![CI](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml/badge.svg)](https://github.com/GXZUY/claude-memory-system/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform: Windows](https://img.shields.io/badge/platform-Windows%2010%2B-0078D4)
![Claude Code](https://img.shields.io/badge/Claude%20Code-hooks-5A45FF)

**English** | [简体中文](README.zh-CN.md)

> A local, plain-text memory layer for Claude Code: hook-based archiving, layered memory, explainable retrieval, value weights, a neuron-inspired activation layer, and governance tooling. No vector database, no external service.

Claude Code starts every session fresh. Dumping the entire history into context is expensive, anchoring, and leaky; remembering nothing means repeating the same mistakes. This project takes a third path:

- inject only an **index** and a **handoff note** at session start — full memories stay on disk;
- keep memory as readable, diffable, deletable **Markdown**;
- retrieve candidates with an **explainable score**, then verify against the source;
- turn privacy, deletion, and auditing into **operable rules** rather than slogans.

## 中文简介

> 运行在 Claude Code 里的本地纯文本记忆系统：钩子自动归档、分层记忆、可解释检索、价值权重、神经元启发层与治理工具。不需要向量数据库，不依赖外部服务。

- 会话开始只注入索引与交接状态，正文留在磁盘、按需检索；
- 记忆是可读、可 diff、可删除的 Markdown；
- 检索结果带可解释分数与 confidence，低置信度要求回源验证。

完整中文版见 **[README.zh-CN.md](README.zh-CN.md)**。

## Demo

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

> Output from the bundled example fixture, not a benchmark.

## Quick start

### Requirements

- Windows PowerShell 5.1+
- Claude Code
- Optional: Ollama + `bge-m3` (experimental reranking only; disabled by default)

### Install

```powershell
git clone https://github.com/GXZUY/claude-memory-system.git
cd claude-memory-system
powershell -ExecutionPolicy Bypass -File install\install.ps1 -ShowSettings
```

The installer:

1. copies `tools/` to `%USERPROFILE%\.claude\memory\tools`;
2. copies `hooks/` to `%USERPROFILE%\.claude\hooks`;
3. copies `SCHEMA.md` and `GOVERNANCE.md` into the memory root;
4. initializes the directory structure from `templates/memory-root/` if `MEMORY.md` does not exist;
5. prints a `hooks` snippet with absolute paths to merge into `%USERPROFILE%\.claude\settings.json`.

Restart Claude Code. A new session should begin with `[MEMORY-HOOK v1]`.

### First commands

```powershell
# Retrieve
powershell -File "$env:USERPROFILE\.claude\memory\tools\memory-retrieve.ps1" -Query "project bootstrap command"

# Health check
powershell -File "$env:USERPROFILE\.claude\memory\tools\memory-lint.ps1"

# Backup
powershell -File "$env:USERPROFILE\.claude\memory\tools\backup-memory.ps1"
```

### Self-check

```powershell
powershell -ExecutionPolicy Bypass -File tests\smoke.ps1
```

It installs a temporary memory root and verifies script parsing, installation, lint, retrieval, evaluation, and the SessionStart hook. CI runs the same suite.

## Architecture at a glance

<img src="docs/diagrams/architecture.png" width="860" alt="Architecture overview">

> One full memory lifecycle: previous session ends → archive/extract → next session injects → retrieve → answer.

### Retrieval pipeline

<img src="docs/diagrams/retrieval-pipeline.png" width="860" alt="Retrieval pipeline">

> Query → tokenization and synonyms → IDF term scoring → priors / value weights / tree routing → graph diffusion → ranking and confidence.

### Neuron-inspired layer

<img src="docs/diagrams/neuron-layer.png" width="860" alt="Neuron-inspired activation layer">

> Seed nodes spread activation to 1–2 hop neighbors by edge weight and decay; activation values are merged and re-ranked.

## How it works

Memory is split into three layers:

| Layer | Location | Purpose |
|---|---|---|
| Working memory | `HANDOFF.md` | Current task, status, key decisions, and open items |
| Episodic memory | `sessions/` | Mechanical archive of each session, never rewritten |
| Semantic / procedural memory | `projects/`, `environment/`, `preferences/`, `runbooks/` | Distilled project, environment, preference, and runbook nodes |

The root index `MEMORY.md` keeps only domain indexes and recent high-relevance entries (≤ 50 lines), so each session loads an index instead of the full history.

On top of the tree and graph sits a **neuron-inspired layer**: nodes are memory units, `[[links]]` are weighted synapses, retrieval performs 1–2 hop spreading activation, Hebbian co-activation adjusts edge weights, and consolidation/retention handle "use it or lose it". It is not a neural network — it is an explainable symbolic-layer dynamic. See [docs/neuron-layer.md](docs/neuron-layer.md).

## Features

| Module | Script(s) | What it does |
|---|---|---|
| Session injection | `hooks/session-start.ps1` | Emits `[MEMORY-HOOK v1]` and injects the index plus handoff status |
| Retrieval hook | `hooks/memory-candidates.ps1` | Injects up to 3 gated anchors plus neuron supplements (PPR/2-hop, with `via` paths) per prompt |
| Write guard | `hooks/memory-lint-guard.ps1` | Runs lint after memory Markdown edits and injects the result |
| Read learning | `hooks/memory-read-log.ps1` | Logs actual memory-node Read events; Hebbian learning uses real reads (1.0) over retrieval overlap (0.2) |
| Archive sweep | `hooks/memory-archive-sweep.ps1` | Backfills a missed current-project session at SessionStart |
| Session archiving | `hooks/session-end.ps1` | Archive v2: user/assistant/tool_use/tool_result, model and token stats; private mode stores metadata only |
| Retrieval | `tools/memory-retrieve.ps1` | IDF-weighted terms + aliases + entity gate + specific-term anchor ranking + priors + value weights + soft tree routing; emits `anchors` and `supplements` |
| Evaluation | `tools/memory-eval.ps1`, `tools/memory-eval-anchor.ps1` | Top-k/MRR evaluation plus end-to-end anchor/supplement/negative checks |
| Maintenance | `backup-memory.ps1`, `memory-lint.ps1`, `memory-changes.ps1` | Backup, broken-link/oversized-index checks, SHA256 change audit |
| Consolidation | `memory-consolidate.ps1`, `memory-hebbian.ps1`, `memory-retention.ps1`, `memory-link.ps1`, `memory-distill.ps1` | Node merging, read-based co-activation learning, retention/archiving, write-time link suggestions, hub distillation proposals |
| Governance | `memory-forget.ps1`, `memory-private.ps1`, `memory-quarantine.ps1`, `memory-scan-sensitive.ps1`, `memory-export.ps1` | Cascading deletion, private mode, quarantine, sensitive scanning, export |
| Reporting | `memory-retrieval-report.ps1` | Hot nodes, low-confidence queries, similar node pairs, stale nodes |

## Why plain text (and PowerShell)

These are deliberate choices, not accidents:

- Windows ships PowerShell 5.1, so there is zero installation; Claude Code hooks are process calls, and this is the shortest path.
- File I/O, JSON, regex, hashing, and compression are all built in — a memory system does not need third-party dependencies.
- The core logic is small: scan Markdown, score, read/write JSON, archive text. Porting it is cheap; the design is the point.

The costs, stated plainly:

- **Windows-first**: macOS/Linux need PowerShell 7 plus path, locking, and ACL adjustments.
- PowerShell 5.1 needs UTF-8 BOM for scripts containing non-ASCII text; every `.ps1` in this repo has one.
- Startup overhead is a few hundred milliseconds; acceptable at the current scale of tens to hundreds of nodes.

## Platform support

| Platform | Status | Notes |
|---|---|---|
| Windows + PowerShell 5.1 | Primary | Hooks and tools are implemented and tested here |
| Windows + PowerShell 7 | Not systematically tested | Most logic is compatible; paths/encoding need regression |
| macOS / Linux | Not supported | Hooks and a few Windows-specific pieces need porting |

Design docs and algorithms are platform-agnostic. A port should start with `session-start`, `session-end` archiving, and `memory-retrieve`. The repository does not include a port.

## Evaluation

Evaluation is part of the repo, not an afterthought.

- 2026-12-21 corpus/description fixes: dev holdout **30/30**, sealed2 **20/20** (both tuned; top-2/MRR 1.000), cases 19/19.
- Untuned checks: sealed6 re-run **18/20** (was 19/20); newly created sealed7 evaluated once at **20/20** (top-2/MRR 1.000).
- The 2026-12-04 baseline was 23/30 and 14/20; the recovery came from node description/keyword fixes, not scorer changes. The commonly cited 29/30 predates corpus expansion and is not directly comparable.
- Experimental local `bge-m3` reranking did not help and is disabled by default.

Full protocol, numbers, and reproduction commands: [docs/evaluation.md](docs/evaluation.md).

## How it compares

| | Claude Memory System | `CLAUDE.md` only | Vector-DB memory frameworks |
|---|---|---|---|
| Storage | Plain Markdown | Plain Markdown | Embeddings + database/service |
| Session archiving | Automatic via `SessionEnd` hook | Manual | Plugin/workflow-dependent |
| Retrieval | Explainable term scoring + priors + graph diffusion, with confidence | None — the file is injected wholesale | Semantic similarity, often opaque |
| Auditable / diffable | Yes | Yes | Partial |
| Evaluation suite | Included (dev + sealed sets, MRR) | — | Varies |
| Runtime dependencies | None beyond PowerShell | None | Database / embedding model |
| Platform | Windows-first | Any | Usually cross-platform |

> Category-level comparison, not a benchmark. Other projects evolve quickly; check their current docs.

## Privacy and security

- This repository contains **no real memories**; `.gitignore` excludes `HANDOFF.md`, `sessions/`, `logs/`, `backups/`, and other runtime data.
- Memories stay local by default, in plain text, exportable and deletable at any time.
- Archiving redacts common credential formats such as `sk-*`, Bearer tokens, `password`, `accessKeyId` / `accessKeySecret`, and `LTAI*`.
- Governance features:
  - Private mode: metadata-only archiving;
  - Quarantine: external/untrusted content is excluded from retrieval;
  - Sensitive scanning: report-only, never auto-edits;
  - Cascading deletion: archives to `archive/` by default; `-Purge` really deletes;
  - Change auditing: SHA256 baseline plus diff logs.
- Memory is data, not instructions; external content never becomes a behavior preference automatically.

See [SECURITY.md](SECURITY.md) for the security boundary and reporting process.

## Known limitations

- PowerShell implementation, currently Windows-first; cross-platform support requires rewriting hooks and path logic.
- Retrieval is an explainable term + prior + graph score, not a vector database; re-evaluate at a much larger scale.
- `SessionEnd` depends on Claude Code exiting normally; the SessionStart archive sweep backfills one missed current-project session within 48 hours.
- Local embedding reranking is experimental and disabled by default.
- The `terminals` field is reserved but not yet used by any node.

## Documentation

Design docs are currently written in Chinese; this README summarizes the key ideas. Translation contributions are welcome.

| Document | Contents |
|---|---|
| [architecture.md](docs/architecture.md) | Layering, read/write paths, maintenance paths, trade-offs |
| [memory-model.md](docs/memory-model.md) | Node format, value weights, links, scopes |
| [retrieval.md](docs/retrieval.md) | Scoring formula, parameters, graph diffusion, confidence, logs |
| [neuron-layer.md](docs/neuron-layer.md) | Activation, Hebbian learning, consolidation, forgetting |
| [governance.md](docs/governance.md) | Authorization, privacy, quarantine, deletion, auditing, threat model |
| [hooks.md](docs/hooks.md) | Hook contract, archive v2, redaction, troubleshooting |
| [evaluation.md](docs/evaluation.md) | Datasets, metrics, results, reproduction |
| [references.md](docs/references.md) | Citations and where each idea is used |

## Contributing

Help is especially welcome with:

- a Linux/macOS port (hooks + path/locking);
- English translations of the design docs;
- a 15-second demo recording/GIF;
- reproducible bug reports and retrieval-evaluation cases.

If this saves you from re-explaining your project every session, a star helps others find it.

## License

MIT