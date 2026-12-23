# 记忆 Schema v1

## 存储分层

- `MEMORY.md`：根索引，≤50 行，只放域索引、HANDOFF 和最近高相关记忆。
- `HANDOFF.md`：工作记忆，当前任务/项目状态。
- `sessions/`：情景记忆，按时间归档，不改写。
- `quarantine/`：隔离区，存放外部/不可信内容；不索引、不参与检索，提升为正式记忆需人工确认。
- `projects/<project>/INDEX.md`：项目索引。
- `projects/<project>/*.md`：项目语义节点。
- `environment/INDEX.md`、`preferences/INDEX.md`、`reference/INDEX.md`：域索引。
- `runbooks/`：程序记忆（可验证的操作步骤）。

## 节点格式

```markdown
---
name: kebab-case-id
description: 一句话说明
metadata:
  type: project | reference | feedback | user
---

- 日期：YYYY-MM-DD
- 主题：...
- 归属：项目路径/工作目录/全局
- 状态：active | provisional | archived
- 置信度：high | medium | low
- 重要度：1–10
- 来源：user | code | tool | web | session
- 有效时间：valid_from / valid_to / last_verified
- 关联：
  - parent: [[...]]
  - related: [[...]]
  - derived_from: [[...]]
  - supersedes: [[...]]
  - contradicts: [[...]]
  - same_as: [[...]]
- 价值权重（可选）：salience 0–1 / valence -1–1 / arousal 0–1 / stakes 0–1 / confidence 0–1 / user_pin true|false
- terminals（可选）：细节键值列表（字段、值、来源、置信度）
- synapses（可选）：[[目标]] 权重 0–1（关系类型）
- 作用域（可选）：scope: global | project | private；sensitivity: normal | high；private: true
- 内容：...
```

## 规则

- 一个文件只写一个连贯主题，1–2 KB；超过就拆分。
- 每个节点强关联 ≤ 7±2 条；不要为了链接而链接。
- 索引扇出 ≤ 20，树深 ≤ 4；超过就建子索引。
- 会话日志是情景记录，不进入语义记忆索引。
- 事实必须有来源和日期；未验证的标 `provisional`。
- 记忆之间用 `[[name]]` 关联；支持中英文别名。
- 关系类型：`parent`/`contains`/`derived_from`/`leads_to`/`supersedes` 有向；`related`/`same_as` 对称（检索时自动补反向边）；`contradicts` 只标记、不参与正激活。未写类型的 `[[name]]` 按 `related` 处理。
- `scope: private` 或 `sensitivity: high` 的节点默认不参与检索（`-IncludePrivate` 可显式包含）。
- 删除/归档用 `tools/memory-forget.ps1`：默认移动到 `archive/`，同步清理索引和 `[[链接]]`，审计写入 `archive/DELETIONS.md`；`-Purge` 才真正删除。

## 检索

1. 提取线索：项目、关键词、实体、当前 HANDOFF。
2. 树形剪枝：根索引 → 域 → 项目/主题。
3. 打分：相关性 0.45 + 层级匹配 0.25 + 时间 0.15 + 重要度 0.10 + 链接距离 0.05。
4. 只加载前 1–2 个节点，必要时沿最强关联走 1 跳。
5. 回到实际文件/命令验证；低 confidence 必须验证，不确定就弃权。

当前实现（`tools/memory-retrieve.ps1`）：默认候选模式，`-Scorer custom`（IDF 加权语义分 + 0.1×先验）或 `-Scorer bm25`；结果带 confidence（high/medium/low）；`-Strict` 启用“多词查询至少 2 个词项同行共现”门控；口语同义词从 `tools/memory-synonyms.json` 读取；无词项命中返回空。评估/报告类元节点用 `retrieval: exclude` 隔离；私人/高敏感节点默认排除。`-Graph` 默认开启：解析 synapses/关联 + Hebbian sidecar，做 1–2 跳扩散激活（阈值、扇出、逐跳衰减；`-Graph:$false` 可关闭）。`-TreeBoost` 默认开启（scale 0.3）：用 INDEX.md 行级描述给目标节点加分，做软树路由，不剪枝。`tools/memory-consolidate.ps1` 可把相似节点合并；支持手动（`-Primary/-Secondary -Apply`）和自动（`-AutoMerge -MinSimilarity 0.75 -MaxPairs 3 -Apply`），默认 DryRun、先备份、被合并节点归档。价值权重默认参与打分（`-ValueWeights` 默认 true，scale 0.3；`salience + 0.5×stakes + 0.3×confidence + 0.2×arousal + 0.2×|valence| + user_pin`）。

会话归档 v2（`hooks/session-end.ps1`）：记录 user/assistant/tool_use/tool_result、模型与 token 统计；私人模式下只归档元数据；写入使用命名互斥锁；每 24h 自动备份、每 7 天自动 lint、每 7 天自动生成检索报告（备份保留 10 份）。每次 SessionEnd 运行变更审计：`logs/memory-manifest.json` 存 SHA256 基线，差异写 `logs/memory-changes-YYYY-MM-DD.jsonl`。

检索日志：`logs/retrieval-YYYY-MM-DD.jsonl`（脱敏、私人模式隐藏查询、保留 30 天）；`tools/memory-retrieval-report.ps1` 汇总为 `RETRIEVAL-REPORT.md`，包含热门节点、低置信度查询、相似节点对、过期节点等巩固候选。`tools/memory-hebbian.ps1` 从日志学习共激活权重，写入 `synapses-learned.json`；`-Graph` 会合并该 sidecar（默认开启）。`tools/memory-retention.ps1` 按 `R=e^(−t/S)` 计算保留分，写入 `retention.json` 并输出 `RETENTION-REPORT.md`；`-Apply` 才软归档，安全条件下跳过 pin/environment/runbooks。


2026-12-23 时效/冲突：`supersedes` 指向的旧节点不进锚点/补充，results 乘 0.35 降权并输出 `supersededBy`；`contradicts` 视为双向、输出 `contradicts` 字段，不参与正激活、不自动裁决；`memory-link.ps1` 在旧节点已标 superseded/archived、日期更早且相似 ≥0.35 时建议 `supersedes`；PostToolUse lint 钩子随后附最多 3 条 DryRun 接线建议。