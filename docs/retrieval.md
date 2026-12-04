# 检索

## 流程

```text
查询
 │ 1. 归一化，拆词；同义词扩展（tools/memory-synonyms.json）
 │ 2. 扫描记忆节点（排除 index/meta/private/quarantine/archive）
 │ 3. 计算词项相关性（IDF 加权）
 │ 4. 加入先验、价值权重、软树路由
 │ 5. 可选：1–2 跳图扩散
 │ 6. 排序，输出 top-k + confidence
 ▼
候选节点（name / path / score / confidence）
```

检索默认只给**候选**，不直接注入正文。低置信度结果必须回到文件验证；不确定就弃权。

## 打分公式（当前实现）

> 加权检索的整体思路参考 Generative Agents（[参考](references.md#generative-agents)）；选择凸组合而不是 RRF，依据 Bruch et al.（[参考](references.md#bruch)）。

### custom（默认）

```text
semantic = Σ (词项权重 × IDF)
词项权重：出现于正文 1.0，出现于名称 2.0，出现于 description 1.0
IDF     = ln((N + 1) / (df + 1)) + 1

prior   = 重要度 / 10
        + 0.3（状态 active）
        + exp(−days / 90) × 0.5

valueBoost = value × 0.3
treeBoost  = 索引行描述命中 × 0.3

score = semantic + 0.1 × prior + valueBoost + treeBoost + scopeBoost
```

`scopeBoost` 仅在传入 `-ContextPath` 且节点 `归属` 路径匹配时生效，默认 4.0；不传时为 0。

`value` 的定义见 [memory-model.md](memory-model.md#价值权重)。

### bm25（可选）

以 BM25（k1=1.5，b=0.75）替代 `semantic`，其余部分相同。适合长节点较多、词频差异大的记忆库。

## 参数

| 参数 | 默认 | 说明 |
|---|---|---|
| `-Top` | 5 | 返回条数 |
| `-Scorer` | `custom` | `custom` 或 `bm25` |
| `-Strict` | 关 | 多词查询要求至少 2 个词项在同一行共现 |
| `-NoLineGate` | 关 | 关闭上述门控 |
| `-MinRelevance` | 0 | custom 模式的语义分下限 |
| `-Graph` | 开 | 图扩散 |
| `-GraphSeeds` | 8 | 作为扩散起点的 top 节点数 |
| `-GraphHops` | 1 | 扩散跳数（1–2） |
| `-GraphFanout` | 8 | 每个节点最多取多少条出边 |
| `-GraphMinActivation` | 0.02 | 低于该激活值不扩散 |
| `-GraphDecay` | 0.3 | 每跳衰减 |
| `-ValueWeights` | 开 | 价值权重 |
| `-ValueScale` | 0.3 | 价值分缩放 |
| `-TreeBoost` | 开 | 软树路由 |
| `-TreeBoostScale` | 0.3 | 索引描述加成缩放 |
| `-ContextPath` | 空 | 当前工作目录/项目路径；用于作用域先验 |
| `-ScopeBoost` | 4.0 | 节点归属路径匹配时的加成分 |
| `-NoLog` | 关 | 不写检索日志 |

## 置信度

| 条件 | confidence |
|---|---|
| 查询少于 3 个词项，或同一行命中 ≥ 2 个词项 | high |
| 命中 ≥ 3 个不同词项 | medium |
| 其他 | low |

置信度只描述「词项匹配的形态」，不代表事实正确。`low` 必须回源验证。

## 图扩散

> 种子、突触、激活、学习、巩固、遗忘的完整设计见 [neuron-layer.md](neuron-layer.md)。

1. 取排序前 `GraphSeeds` 个节点作为种子。
2. 解析 `[[链接]]`、`synapses` 和 `synapses-learned.json`（Hebbian sidecar）。
3. 每跳按边权 × `GraphDecay` 传播，低于 `GraphMinActivation` 停止。
4. 每个节点最多保留 `GraphFanout` 条最强出边。

图扩散让关联节点参与召回，但不改变「必须回源验证」的规则。

## 软树路由

`-TreeBoost` 解析各 `INDEX.md` 的行级描述：如果查询词命中某行的描述，就给该行链接的目标节点加分（scale 0.3）。这是**软路由**，不做硬剪枝——硬剪枝有召回损失风险。

## 上下文作用域先验

多项目记忆里，同一个问题（「后端端口」「登录凭证」「框架版本号」）可能同时命中多个项目。传入 `-ContextPath`（当前工作目录或正在讨论的项目路径）时：

- 节点 `归属` 路径与上下文相等，或上下文位于其下，加 `-ScopeBoost`（默认 4.0）；
- 宽路径（如用户主目录）只允许精确匹配，避免把所有项目都加上；
- 不传 `-ContextPath` 时行为不变。

在 sealed3（20 条带 context 的查询）上，top1 从 11/20 提升到 17/20；无 context 的 sealed2 保持 11/20。调用方应只在有明确项目上下文时传这个参数。

## 同义词

`tools/memory-synonyms.json` 维护单字和短语的同义词，例如「跑 → 启动/运行」「文件夹 → 目录/路径」。检索前会做扩展；扩展词只增加召回，不改变原始词项。

## 检索日志

每次检索写入 `logs/retrieval-YYYY-MM-DD.jsonl`（脱敏；私人模式只记 `[已隐藏]`；保留 30 天）。字段包括查询、命中节点、分数、置信度、耗时。`memory-retrieval-report.ps1` 汇总为 `RETRIEVAL-REPORT.md`：

- 热门命中节点；
- 低置信度查询（建议补充节点表述或同义词）；
- 相似节点对（Jaccard ≥ 0.55，建议人工确认合并）；
- 90 天未验证的过期节点。

## 本地 embedding 重排（实验，默认关闭）

`-Rerank` 通过 Ollama 调用 `bge-m3`，对 top-N 候选做语义重排，再与词项分按 `-RerankBlend` 混合。实验结论：

- 开发留出集 30 条：基线 top-1 28/30；重排 12 候选、blend 0.3 时降到 26/30。
- sealed2 20 条：基线 15/20；重排后 14/20。
- 纯语义（blend 0）更差。

因此 `-Rerank` 保留但默认关闭。只有在出现新的真实失败模式、且有新的评估数据时再重开。

## 检索不是授权

检索结果只是资料。涉及删除、推送、发布、付款、修改他人数据等高风险操作时，仍必须获得当前明确授权。过去允许过不等于现在允许。