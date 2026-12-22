# 检索

## 流程

```text
查询
 │ 1. 归一化，拆词；同义词 + 领域别名扩展（tools/memory-synonyms.json）
 │ 2. 扫描记忆节点（排除 index/meta/private/quarantine/archive）
 │ 3. 计算词项相关性（IDF 加权）+ 先验 + 价值权重 + 软树路由
 │ 4. 实体门槛：查询命中领域别名键时，候选必须命中主题词
 │ 5. 锚点排序：LatinTitleMatches → TitleDescMatches → SpecificMatches → Score 优先
 │ 6. 神经元补充：从锚点做 PPR/2 跳扩散（只补充，不参与锚点排名）
 ▼
锚点 top-k（name / path / score / match / confidence）
+ 神经元补充（name / path / activation / via / confidence）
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

`scopeBoost` 仅在传入 `-ContextPath` 且节点 `归属` 路径匹配时生效；查询含项目别名时走强门控（默认 6.0，其他具体项目 -3，overview/report 由 RolePrior 3.0 调整），无别名时只加 `WeakScopeBoost 3.5`；不传 context 时为 0。别名来自节点 `aliases:` 字段。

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
| `-Graph` | 开 | 图扩散 / 神经元补充通道 |
| `-NeuronV3` | 开 | 启用锚点 + 补充双通道 |
| `-EntityGate` | 开 | 领域别名主题词实体门槛 |
| `-AnchorTop` | 2 | PPR 种子取前几个锚点 |
| `-SupplementTop` | 4 | 补充候选上限 |
| `-SupplementMinActivation` | 0.05 | 补充激活下限 |
| `-PPRRestart` | 0.5 | PPR 重启概率 |
| `-PPRIterations` | 30 | PPR 迭代次数 |
| `-GraphSeeds` | 8 | 作为扩散起点的 top 节点数 |
| `-GraphHops` | 1 | 扩散跳数（1–2） |
| `-GraphFanout` | 8 | 每个节点最多取多少条出边 |
| `-GraphMinActivation` | 0.02 | 低于该激活值不扩散 |
| `-GraphDecay` | 0.3 | 每跳衰减 |
| `-GraphFanPenalty` | 0.05 | 扇出惩罚系数（`1 − λ·ln(fan)`） |
| `-GraphCombine` | `max` | 扇入聚合：`max` / `noisyor` / `sum`（对照用） |
| `-ValueWeights` | 开 | 价值权重 |
| `-ValueScale` | 0.3 | 价值分缩放 |
| `-TreeBoost` | 开 | 软树路由 |
| `-TreeBoostScale` | 0.3 | 索引描述加成缩放 |
| `-IndexCandidates` | 开 | INDEX 行描述可直接产生候选节点 |
| `-ContextPath` | 空 | 当前工作目录/项目路径；用于作用域先验 |
| `-ScopeBoost` | 6.0 | 查询提到项目别名时的强加成分 |
| `-WeakScopeBoost` | 3.5 | 只有 context、没有别名时的弱加成分 |
| `-ScopePenalty` | 3.0 | 强门控下对其他具体项目的减分 |
| `-RolePrior` | 3.0 | overview +3 / report/test -3 |
| `-UseAliases` | 关 | 启用领域/双语别名扩展（默认只开真同义词） |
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
3. 边按类型处理：`related`/`same_as` 自动补反向边；`parent`/`contains`/`derived_from`/`leads_to`/`supersedes` 按写入方向；`contradicts` 不参与正激活。未写类型的链接按 `related`。
4. 每跳按边权 × `GraphDecay` × 扇出系数传播，低于 `GraphMinActivation` 停止。
5. 扇出系数为 `max(0, 1 − GraphFanPenalty·ln(outdegree))`；多来源扇入默认取 `max`，可选 `noisyor`（`1 − ∏(1 − pᵢ)`）或 `sum`（对照）。
6. 每个节点最多保留 `GraphFanout` 条最强出边；Hebbian sidecar 在检索时补成双向。

图扩散让关联节点参与召回，但不改变「必须回源验证」的规则。v2 的对称/类型化/聚合修正在开发留出集与 sealed2 上没有可测的排序变化，属于语义正确性改进。

## 软树路由

`-TreeBoost` 解析各 `INDEX.md` 的行级描述：如果查询词命中某行的描述，就给该行链接的目标节点加分（scale 0.3）。这是**软路由**，不做硬剪枝——硬剪枝有召回损失风险。

`-IndexCandidates`（默认开）进一步允许索引行**直接产生候选**：如果索引描述命中查询、但目标节点本身没有词项命中，就按索引匹配度给一个低分候选（`confidence=low`）。这是 RAPTOR collapsed tree 的工程版，避免「摘要里有、正文里没有」的节点完全进不了候选池。已命中节点不重复添加。

## 上下文作用域先验

多项目记忆里，同一个问题（「后端端口」「登录凭证」「框架版本号」）可能同时命中多个项目。检索支持两档作用域门控：

- **强门控**：查询里出现项目别名（如「轻客管家」「静阅」「社区互助」）时，匹配项目加 `-ScopeBoost`（默认 6.0），其他具体项目减 `-ScopePenalty`（3.0），`overview` 加 `-RolePrior`、`report/test` 减 `-RolePrior`（3.0）。
- **弱门控**：查询没有别名、但传了 `-ContextPath` 时，只给匹配项目加 `-WeakScopeBoost`（3.5），不做惩罚。

宽路径（如用户主目录）只允许精确匹配，避免把所有项目都加上；不传 context、查询也没有别名时行为不变。节点可用 `aliases:` 声明别名，`role:` 声明角色（overview / report / test / runbook / design / implementation），`variant:` 标记版本。

评估：sealed3 20/20、sealed4 20/20、sealed5（独立 held-out）19/20；sealed2 无 context 13/20。调用方应只在有明确项目上下文时传 `-ContextPath`。

## 同义词

`tools/memory-synonyms.json` v2 分两层：

- `synonyms`：真同义词/近义词（跑→启动/运行、文件夹→目录/路径、接口→api），默认启用；
- `aliases`：领域/双语别名（缓存→Redis、页面→前端、凭证→账号/密码），默认关闭，传 `-UseAliases` 才启用。

拆开是因为查询扩展会引入 query drift：领域别名能提召回，但也容易把不相关项目拉进来。评估与来源见 [synonyms.md](synonyms.md)。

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