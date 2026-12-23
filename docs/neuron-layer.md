# 神经元启发层

> 这不是生物神经元模拟，也不是神经网络。它是一个**工程隐喻**：把记忆节点当作可激活的单元，把关联当作带权突触，用扩散激活召回相关节点，用共激活学习调整权重，用巩固与遗忘维护网络。

## 在整体架构中的位置

```text
树（INDEX.md）         → 导航骨架：域 → 项目/主题 → 节点
图（[[链接]]/synapses） → 检索底层：谁和谁相连、边有多强
神经元启发层            → 动态过程：激活、扩散、学习、巩固、遗忘
时间线（sessions/）     → 情景记忆：什么时候发生了什么
工作记忆（HANDOFF.md）  → 当前任务状态
```

树负责「找得到」，图负责「连得上」，神经元层负责「激活谁、强化谁、忘掉谁」。

## 概念映射

| 生物/认知概念 | 本系统实现 | 位置 |
|---|---|---|
| 神经元 | 记忆节点（一个主题一个文件） | `projects/`、`environment/`、`preferences/`、`runbooks/` |
| 突触 | 带权关联边 | 正文 `[[name]]`、frontmatter `synapses:` |
| 突触权重 | 0–1 的边权 | `[[name]] 0.8`；缺省 0.5 |
| 边类型 | parent/contains 有向；related/same_as 对称；derived_from/leads_to 有向；contradicts 只标记 | 关联行或 `- type: [[name]]` |
| 刺激 | 查询词 / 种子节点 | 检索结果 top `GraphSeeds` |
| 激活值 | 节点分数 / 扩散值 | `memory-retrieve.ps1` |
| 阈值 | 低于阈值不传播 | `GraphMinActivation`，默认 0.02 |
| 扇出限制 | 每个节点最多取几条出边 | `GraphFanout`，默认 8 |
| 扇出惩罚 | 按出度对数降低单条边有效强度（ACT-R `S − ln(fan)` 的工程版） | `GraphFanPenalty`，默认 0.05 |
| 扇入聚合 | 多来源激活取 max；证据独立时可选 noisy-OR | `GraphCombine`，默认 `max` |
| 父级摘要候选 | INDEX 行描述可直接产生候选节点 | `IndexCandidates`，默认开 |
| 逐跳衰减 | 每跳乘一个系数 | `GraphDecay`，默认 0.3 |
| 扩散跳数 | 1–2 跳 | `GraphHops`，默认 1 |
| 长时程增强（LTP） | 共激活学习 | `memory-hebbian.ps1` |
| 巩固 | 相似节点合并 | `memory-consolidate.ps1` |
| 遗忘 | 保留分与软归档 | `memory-retention.ps1` |
| 细节属性 | terminals（预留） | frontmatter 可选字段 |

## v3（2026-12-22）：锚点 + 补充双通道

v3 把“图扩散”从检索加分拆成独立补充通道：

1. 先用词面/别名 + 实体门槛 + 锚点排序（`LatinTitleMatches → TitleDescMatches → SpecificMatches → Score`）确定 1–3 个**锚点**；锚点负责精度。
2. 再从锚点做 Personalized PageRank（`-PPRRestart 0.5`，30 次迭代）或 2 跳扩散，按边类型加权（`same_as` 0.9、`parent/contains` 0.8、`related` 0.6、`derived_from/leads_to` 0.5、`supersedes` 0.2、`contradicts` 0）；补充负责召回。
3. 补充不参与锚点评分，只输出 `name/path/activation/via`；项目锚点会强制带同项目 `overview`，sibling 补充跨锚点合计最多 2 个。
4. 真实 Read 事件写入 `logs/read-*.jsonl`，Hebbian 以真实阅读共激活为主（1.0），检索共现仅 0.2；边权按天衰减。
5. 写入期可用 `tools/memory-link.ps1` 生成 parent/related 建议；巩固期可用 `tools/memory-distill.ps1` 找枢纽并出摘要/合并候选（均 DryRun）。

旧的 1–2 跳加分逻辑仍保留在 `-Graph` 兼容路径中，但钩子注入使用 v3 的 `anchors` / `supplements`。

## v3.1（2026-12-23）：时效 / 冲突

- 节点写 `- supersedes: [[旧节点]]` 后：旧节点不进入锚点与补充，results 里降权（×0.35）并带 `supersededBy` 字段。
- 节点写 `- contradicts: [[另一节点]]` 后：视为双向，results 里带 `contradicts` 字段；不改变排名、不做自动裁决。
- 写入期 `memory-link.ps1` 在旧节点已标 `superseded/archived`、日期更早且相似 ≥0.35 时给出 `supersedes` 建议（DryRun，人工确认）；PostToolUse 钩子自动附最多 3 条建议。

## 激活算法

### 1. 种子

先做普通词项检索，得到每个节点的基础分 `Score`。取前 `GraphSeeds`（默认 8）个节点作为种子：

```text
activation(seed) = Score(seed) / max(Score)
```

只有带出边的种子才参与扩散；种子本身不会被其他种子再次激活。

### 2. 边解析

`memory-retrieve.ps1` 解析以下两类行：

```markdown
- 关联：[[node-a]]、related: [[node-b]] 0.8
- 突触：parent: [[node-c]] 0.6；derived_from: [[node-d]] 0.7
- 关系：same_as: [[node-e]] 0.9
- 关联：
  - parent: [[node-f]]
  - contradicts: [[node-g]]
```

- `[[name]]` 后面的数字是边权；缺省 0.5，限制在 0–1。
- 链接前可写类型前缀；未写类型的 `[[name]]` 按 `related` 处理。
- `related` / `same_as` 对称：解析时自动补反向同权边（仅当目标节点存在）。
- `parent` / `contains` / `derived_from` / `leads_to` / `supersedes` 按写入方向传播。
- `contradicts` 只标记、不参与正激活，避免冲突关系反而抬高分数。
- 同一目标重复出现时保留最大权重。
- 然后合并 `synapses-learned.json`（Hebbian 学习结果）。sidecar 只存一个方向，检索时按对称关系补成双向。
- 链接指向不存在的节点时忽略。

> 注意：只有「关联 / synapses / 突触 / 关系」标签行里的 `[[...]]` 会进入图；正文其他位置的链接不会。这是为了避免叙述性链接把图弄乱。

### 3. 扩散

```text
frontier = 种子及其激活值
for hop in 1..GraphHops:
    next = {}
    for src in frontier:
        if activation(src) < GraphMinActivation: continue
        fanFactor = max(0, 1 − GraphFanPenalty × ln(max(1, outdegree(src))))
        for edge in top(GraphFanout) edges of src:
            add = activation(src) × edge.weight × GraphDecay × fanFactor
            if add < GraphMinActivation: continue
            if edge.type == contradicts: continue
            next[edge.target] = combine(next[edge.target], add)
    activation += next
    frontier = next
```

`combine` 默认取 `max`：关联边不是独立证据，noisy-OR 会高估多来源节点的激活。若边来源确实独立，可传 `-GraphCombine noisyor`（`1 − ∏(1 − pᵢ)`）；`-GraphCombine sum` 仅用于对照旧行为。

扇出惩罚是 ACT-R 扇出效应的工程版：`S − ln(fan)` 在 ACT-R 中作用于对数尺度的关联强度；本系统边权是 0–1，因此用 `1 − λ·ln(fan)` 做有界缩放，`λ` 由 `-GraphFanPenalty` 控制（默认 0.05）。

defaults：`GraphHops=1`、`GraphFanout=8`、`GraphMinActivation=0.02`、`GraphDecay=0.3`、`GraphFanPenalty=0.05`、`GraphCombine=max`、`IndexCandidates=on`。

### 4. 重排

- 已有词项命中的节点：`Score += activation`。
- 只通过图激活、没有词项命中的节点：以 `activation` 作为分数加入候选，`confidence=low`。
- 重新排序，取 top-k。

图激活**不会替代**词项匹配，只是给关联节点一次进入候选池的机会。低置信度候选仍然必须回源验证。

## Hebbian 学习

`memory-hebbian.ps1` 从检索日志学习「经常被同时召回」的节点对：

1. 取最近 `Days=30` 天的非私人检索日志；
2. 每次检索取结果前 5 个节点，两两配对；
3. 旧权重按天衰减：`w × 0.95^days`；
4. 新共激活累加，归一化到 0–1；
5. 只保留 top `MaxPairs=200`，写入 `synapses-learned.json`（sidecar，不修改节点文件）。

检索时，学习到的边与手写关联合并，取较大权重。这是「用进废退」的工程版：常一起被召回的节点连接增强，长期不用的边衰减。

**边界：** 这是离线批处理，不是对话中的在线学习；日志不足时效果很弱；学习结果可随时删除，不会改坏原节点。

## 巩固

`memory-consolidate.ps1` 把相似节点合并：

- 手动：`-Primary <a> -Secondary <b> -Apply`；
- 自动：`-AutoMerge -MinSimilarity 0.75 -MaxPairs 3 -Apply`；
- 默认 DryRun、先备份；跳过 meta/index/private；
- 被合并节点移入 `archive/`，重写索引和反链。

对应「回放/巩固」：把重复或高度相似的记忆痕迹合并成一个更稳定的节点。

## 遗忘

`memory-retention.ps1` 用 Ebbinghaus 式保留分：

```text
R = e^(−t / S)
```

- `t`：距上次活动的时间；
- `S`：由价值权重和回忆次数增强；
- 只有同时满足「日志 ≥ 20、R < 0.2、≥ 180 天未活动、非 pin、stakes < 0.7、且不属于 environment/runbooks」才列为候选；
- 默认只出 `RETENTION-REPORT.md`，`-Apply` 才软归档到 `archive/`。

对应「降权/遗忘」：不是直接删除，而是先降权、再软归档，保留可恢复性。

## terminals（预留）

设计里预留了 `terminals` 字段，用来存细节属性（字段/值/来源/置信度），类似「神经元末端」上的局部特征。

当前状态：**没有节点实际使用 terminals**。细节都在正文中，且正文已参与检索，所以暂不单独加检索特征。等真实节点开始使用 terminals，再启用对应打分。

## 为什么不做真正的神经网络

- **可解释**：每个分数都能拆成词项、先验、价值、图激活；出问题能定位。
- **可审计**：节点是 Markdown，边是 `[[链接]]`，学习结果是 JSON sidecar。
- **规模匹配**：个人记忆通常几十到几百个节点，符号层扩散足够。
- **可关闭**：`-Graph:$false`、`-ValueWeights:$false` 可逐层退化为纯词项检索。
- **实验结论**：本地 `bge-m3` 重排（向量语义）在留出集上无收益，默认关闭（见 [evaluation.md](evaluation.md)）。

## 参数

| 参数 | 默认 | 作用 |
|---|---|---|
| `-Graph` | 开 | 是否启用图扩散 |
| `-GraphSeeds` | 8 | 种子数量 |
| `-GraphHops` | 1 | 扩散跳数（1–2） |
| `-GraphFanout` | 8 | 每个节点的最大出边数 |
| `-GraphMinActivation` | 0.02 | 激活阈值 |
| `-GraphDecay` | 0.3 | 每跳衰减 |
| `-ValueWeights` | 开 | 价值权重 |
| `-ValueScale` | 0.3 | 价值分缩放 |
| `-TreeBoost` | 开 | 软树路由 |

调参建议：

- 图激活引入噪声时，先降 `GraphHops` 到 1，再降 `GraphFanout`，最后提高 `GraphMinActivation`；
- 不要同时大幅提高 `GraphDecay` 和 `GraphFanout`，否则一度节点会淹没词项匹配；
- 每次调参后用 `memory-eval.ps1` 同时跑开发留出集和 sealed2。

## 实现状态与局限

| 能力 | 状态 |
|---|---|
| 图扩散激活 | 已实现，默认开启 |
| 边类型与同层对称 | 已实现：related/same_as 自动补反向边 |
| 扇出惩罚 | 已实现，`GraphFanPenalty=0.05` |
| 扇入 max / noisy-OR | 已实现，默认 max |
| 父级摘要候选 | 已实现：INDEX 行可直接产生候选（`IndexCandidates`） |
| Hebbian 共激活学习 | 已实现，SessionEnd 每 7 天更新；检索时补成双向 |
| 巩固合并 | 已实现，默认 DryRun |
| 保留分/软归档 | 已实现，默认只出报告 |
| terminals 检索特征 | 预留，未启用 |
| 在线学习（对话中实时改边） | 未实现 |
| 生物真实性 | 不追求；只是工程隐喻 |

**诚实结论：** 在开发留出集与 sealed2 上，v2 的四组对照（max/noisy-OR × 扇出惩罚开关）top-1/MRR 均与旧实现持平，没有可测的排序提升；主要收益是语义正确性（对称边、类型化、避免裸 sum 高估）和可解释性。图扩散目前仍只是「给关联节点一次召回机会」，不要把它宣传成「神经网络记忆」。

## 参考

- Collins, A. M., & Quillian, M. R. (1969). *Retrieval time from semantic memory.* Journal of Verbal Learning and Verbal Behavior, 8(2), 240–247. — 层级语义网络。
- Collins, A. M., & Loftus, E. F. (1975). *A spreading-activation theory of semantic processing.* Psychological Review, 82(6), 407–428. — 扩散激活。
- Anderson, J. R. (1974). *Retrieval of propositional information from long-term memory.* Cognitive Psychology, 6(4), 451–474. — 扇出效应（fan effect）。
- Anderson, J. R., & Lebiere, C. (1998). *The Atomic Components of Thought.* Lawrence Erlbaum. — ACT-R 的关联强度 `S − ln(fan)`。
- Pearl, J. (1988). *Probabilistic Reasoning in Intelligent Systems: Networks of Plausible Inference.* Morgan Kaufmann. — noisy-OR 聚合。
- Tulving, E. (1972). *Episodic and semantic memory.* In E. Tulving & W. Donaldson (Eds.), Organization of Memory (pp. 381–403). Academic Press. — 情景/语义记忆区分。
- Kanerva, P. (1988). *Sparse Distributed Memory.* MIT Press. — 稀疏分布式记忆。
- McClelland, J. L., McNaughton, B. L., & O'Reilly, R. C. (1995). *Why there are complementary learning systems in the hippocampus and neocortex.* Psychological Review, 102(3), 419–457. — 互补学习系统（CLS）。
- Sumers, T. R., Yao, S., Narasimhan, K., & Griffiths, T. L. (2023). *Cognitive Architectures for Language Agents.* arXiv:2309.02427. — CoALA 认知架构。
- 以及 [references.md](references.md) 中的 RAPTOR、Generative Agents、MemoryBank、MemGPT、A-MEM、GraphRAG。