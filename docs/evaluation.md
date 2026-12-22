# 评估

## 为什么评估

记忆检索最怕「看起来能召回，实际排错」。每次调整打分、同义词、图扩散或重排，都应该用固定用例回归，而不是凭感觉。

评估只使用**脱敏后的开发语料**；本仓库不包含任何个人记忆或真实查询。

## 数据集

| 数据集 | 规模 | 用途 |
|---|---|---|
| 开发留出集 | 30 条 | 调参主集；每次改动后回归 |
| sealed2 | 20 条 | 留出不参与调参的验证集，防止过拟合 |
| 合成库 | 8 条 | 从零构造的小型记忆库，验证「库小但表述清楚」时是否满分 |

用例格式：

```json
{
  "positives": [
    { "id": 1, "query": "项目根目录在哪", "expect": ["project-overview"] },
    { "id": 2, "query": "后端启动命令", "expect": ["project-overview"] }
  ],
  "negatives": [
    "今天天气怎么样",
    "红烧肉怎么做"
  ],
  "hardNegatives": [
    "和项目无关但包含同一关键词的问题"
  ]
}
```

`expect` 填节点的 `name`；`negatives` 用于检查零结果；`hardNegatives` 可选，用于检查「有词项命中但不该召回」的情况。

## 指标

- **top-1**：期望节点排在第一位。
- **top-2**：期望节点在前两位。
- **MRR**：期望节点排名的倒数均值，越接近 1 越好。
- **零结果率**：负例中返回空的比率。

## 结果

### 开发留出集（30 条）

| 配置 | top-1 | top-2 | MRR |
|---|---|---|---|
| 基线 | 28/30 (93.3%) | 29/30 (96.7%) | 0.961 |
| 图扩散 + 价值权重 + 树路由（默认） | 29/30 (96.7%) | 29/30 (96.7%) | 0.978 |
| bge-m3 重排 12 / blend 0.3 | 26/30 (86.7%) | 29/30 (96.7%) | 0.928 |
| bge-m3 重排 12 / blend 0 | 24/30 (80.0%) | 28/30 (93.3%) | 0.889 |

### sealed2（20 条，不参与调参）

| 配置 | top-1 | top-2 | MRR |
|---|---|---|---|
| 基线 | 15/20 (75.0%) | 17/20 (85.0%) | 0.817 |
| bge-m3 重排 12 / blend 0.3 | 14/20 (70.0%) | 17/20 (85.0%) | 0.792 |

### 合成库（8 条）

基线与重排均为 8/8。

### 2026-12-04 神经元层 v2 回归（当前语料）

以上表格是历史语料下的成绩。2026-12-04 项目节点扩写后，同一开发留出集的当前基线为 **23/30（top-2 26/30，MRR 0.839）**，sealed2 为 **14/20（top-2 19/20，MRR 0.842）**；下降来自语料漂移（同一端口/账号出现在多个项目节点），不是检索代码回归。因此 v2 的对照必须在同一语料、同一天完成：

| 配置 | dev top-1 / top-2 / MRR | sealed2 top-1 / top-2 / MRR |
|---|---|---|
| 旧实现（sum，无扇出惩罚） | 23/30 / 26/30 / 0.839 | 14/20 / 19/20 / 0.842 |
| 类型化 + 同层对称 | 同上 | 同上 |
| `max` + 扇出 0.05（新默认） | 同上 | 同上 |
| `max`、扇出 0 | 同上 | 同上 |
| `noisyor` + 扇出 0.05 | 同上 | 同上 |
| `sum` + 扇出 0.05 | 同上 | 同上 |
| INDEX 直接候选（开/关） | 同上 | 同上 |

结论：v2 的修正在这批评测集上**没有可测的排序提升**，但也没有下降；变化体现在图专属候选的激活值和语义正确性（例如「静阅自习室怎么预约」的图候选 `dev-environment` 从 0.39 降到 0.14，排序未变）。保留默认配置的理由是「不伤害现有排序 + 语义更正确」，不是「指标更好」。图扩散对 top-1 的影响本来就很小，评估集对这类改动不敏感。

### 2026-12-21 回归修复与独立检查

- 修复前：dev holdout 21/30、sealed2 11/20；补节点描述与 n-gram 过滤后：holdout 30/30、sealed2 20/20、cases 19/19（top-2/MRR 1.000）。
- 两套主集已参与调参，只算 dev 成绩；未据此调参的 sealed6 复跑为 18/20（2026-12-04 为 19/20）。
- 新建 sealed7（20 正 + 5 简单负 + 8 难负）：`-UseAliases` 跑一次，top-1 20/20、top-2 20/20、MRR 1.000，普通负例 1/5、难负 8/8；未据此调参，也不纳入周报。
- 周报工具 `memory-eval-report.ps1` 以 `-UseAliases` 跑 holdout + sealed2，写 `EVAL-REPORT.md` 与 `logs/eval-history.jsonl`；指标变差标 REGRESSION。

## 结论

1. **默认配置足够好**：图扩散 + 价值权重 + 树路由在开发留出集上把 top-1 从 28/30 提升到 29/30，且不伤害 sealed2。
2. **本地 embedding 重排无收益**：bge-m3 纯语义更差，blend 0.3 也伤 top-1。保留 `-Rerank` 作为实验选项，默认关闭。
3. **小库不等于高召回**：合成库满分是因为节点表述与查询高度一致；真实库会有口语、别名和跨域查询，需要同义词和索引描述补足。
4. **评估集要留出**：sealed2 的绝对分数明显低于开发留出集，说明调参过拟合是真实风险。

融合函数与加权检索的选型依据见 [references.md](references.md)（Bruch et al.、Generative Agents）。

## 复现

在你自己的记忆库上运行：

```powershell
powershell -File tools\memory-eval.ps1 `
  -CasesFile examples\eval-cases.example.json `
  -Root "$env:USERPROFILE\.claude\memory"
```

常用参数：

```powershell
# 指定打分器
-CasesFile ... -Scorer bm25

# 严格模式
-CasesFile ... -Strict

# 实验性重排（需要 Ollama + bge-m3）
-CasesFile ... -Rerank -RerankCandidates 12 -RerankBlend 0.3
```

评估脚本输出每条的排名、命中节点和总分，最后汇总 top-1 / top-2 / MRR。

## 锚点/补充评测（v3）

`memory-eval-anchor.ps1` 用同一套门控检查钩子真正会注入什么：

```powershell
powershell -File tools\memory-eval-anchor.ps1 `
  -CasesFile tools\memory-eval-anchor.json `
  -Root "$env:USERPROFILE\.claude\memory"
```

指标：

- `anchorHit`：正例中至少一个期望锚点进入注入列表。
- `supplementHit`：期望补充是否出现在神经元补充列表。
- `negativePass`：负例是否静默（无锚点）。
- 用例文件支持 `expectAnchors` / `expectSupplements` / `negative`。

模板仓库自带 `tools/memory-eval-anchor.json` 示例；个人语料可在本地另建用例集，不要提交真实项目名。

## 注意

- 不要用评估集本身去反向写记忆节点，否则指标会虚高。
- 每次调整参数后，同时跑开发留出集和 sealed2；只看一个集容易过拟合。
- 评估结果是「在这个语料上的表现」，不是通用能力证明。