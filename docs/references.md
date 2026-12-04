# 参考与依据

> 说明：以下文献用于设计决策与参数取舍。本系统不是其中任何一篇的实现复刻；具体公式与默认值以 [SCHEMA.md](../SCHEMA.md) 和 `tools/` 代码为准。

## 直接影响设计的文献

<a id="raptor"></a>
### RAPTOR：树形检索与剪枝取舍

Sarthi, P., Abdullah, S., Tuli, A., Khot, S., Goldie, A., & Manning, C. D. (2024). *RAPTOR: Recursive Abstractive Processing for Tree-Organized Retrieval.* International Conference on Learning Representations (ICLR 2024). arXiv:2401.18059. <https://arxiv.org/abs/2401.18059>

**用在哪：** 树形记忆的剪枝决策。RAPTOR 的实验显示 collapsed tree（把所有层级的摘要放在一起检索）通常优于逐层 tree traversal；硬剪枝有召回损失风险。因此本系统采用**平铺扫描 + 软树路由**（`-TreeBoost`），只按索引行描述加分，不物理剪枝。

<a id="generative-agents"></a>
### Generative Agents：加权检索与重要性

Park, J. S., O'Brien, J. C., Cai, C. J., Morris, M. R., Liang, P., & Bernstein, M. S. (2023). *Generative Agents: Interactive Simulacra of Human Behavior.* Proceedings of the 36th Annual ACM Symposium on User Interface Software and Technology (UIST '23). arXiv:2304.03442. <https://arxiv.org/abs/2304.03442>

**用在哪：** 检索加权的整体思路：相关性、时间、重要性分别归一化后加权，而不是只按单一分数排序。本系统的 `salience / stakes / confidence / arousal / valence` 是自定义维度，不直接复制其公式；对应实现见 `memory-retrieve.ps1` 的 `Get-ValuePrior`。

<a id="bruch"></a>
### Bruch et al.：混合检索的融合函数

Bruch, S., Gai, S., & Ingber, A. (2023). *An Analysis of Fusion Functions for Hybrid Retrieval.* ACM Transactions on Information Systems (TOIS), 42(1). arXiv:2210.11934. <https://arxiv.org/abs/2210.11934>

**用在哪：** 打分公式的选型。该文比较了凸组合（convex combination）与 RRF（reciprocal rank fusion），结论是调好权重的凸组合通常优于 RRF。因此本系统保留可调权重的 `custom` 打分，而不是退回纯 RRF；`-Scorer bm25` 也仍是「BM25 + 先验 + 价值 + 树路由」的凸组合。

<a id="memorybank"></a>
### MemoryBank / 遗忘曲线：保留分与软归档

Zhong, W., Guo, L., Gao, Q., Ye, H., & Wang, Y. (2024). *MemoryBank: Enhancing Large Language Models with Long-Term Memory.* Proceedings of the AAAI Conference on Artificial Intelligence, 38(17), 19724–19731. arXiv:2305.10250. <https://arxiv.org/abs/2305.10250>

Ebbinghaus, H. (1885). *Über das Gedächtnis: Untersuchungen zur experimentellen Psychologie.* Duncker & Humblot.（英译：*Memory: A Contribution to Experimental Psychology*, 1913）

**用在哪：** 保留分 `R = e^(−t/S)` 与软归档。`S` 由价值权重和回忆次数增强；只有日志 ≥ 20、R < 0.2、≥ 180 天未活动、非 pin、stakes < 0.7、且不属于 environment/runbooks 时才列为候选。默认只出报告，`-Apply` 才软归档。

<a id="owasp"></a>
### OWASP LLM Top 10：治理与威胁模型

OWASP. *OWASP Top 10 for Large Language Model Applications* (2025). <https://genai.owasp.org/llm-top-10/>

**用在哪：**

- **LLM01 Prompt Injection**：记忆是数据不是指令；外部内容先进入 `quarantine/`，不自动升级为行为偏好。
- **LLM02 Sensitive Information Disclosure**：私人模式、敏感主题隐藏、归档脱敏、敏感扫描。
- **LLM08 Vector and Embedding Weaknesses**：把记忆投毒/污染视为真实威胁；隔离区、来源标注、SHA256 变更审计。

## 检索与排序基础

### BM25

Robertson, S., & Zaragoza, H. (2009). *The Probabilistic Relevance Framework: BM25 and Beyond.* Foundations and Trends in Information Retrieval, 3(4), 333–389.

**用在哪：** `-Scorer bm25` 的 `k1=1.5`、`b=0.75`，名称/描述/正文使用不同词频权重。

### IDF（逆文档频率）

Spärck Jones, K. (1972). *A Statistical Interpretation of Term Specificity and Its Application in Retrieval.* Journal of Documentation, 28(1), 11–21.

**用在哪：** `custom` 打分的词项权重：`IDF = ln((N + 1) / (df + 1)) + 1`，降低高频词的支配作用。

### RRF（倒数排名融合）

Cormack, G. V., Clarke, C. L. A., & Buettcher, S. (2009). *Reciprocal Rank Fusion Outperforms Condorcet and Individual Rank Learning Methods.* Proceedings of SIGIR 2009, 758–759.

**用在哪：** 作为对照方案评估；最终选择凸组合而非 RRF（见 Bruch et al.）。

### Hebbian 学习

Hebb, D. O. (1949). *The Organization of Behavior: A Neuropsychological Theory.* New York: Wiley.

**用在哪：** `memory-hebbian.ps1` 从检索日志学习「经常被同时召回」的节点对，写入 `synapses-learned.json`；这是对 Hebbian「同时激活的神经元连接增强」的工程类比，不是生物模型复刻。共激活对称，检索时 sidecar 的一个方向会补成双向。

### ACT-R 扇出效应

Anderson, J. R. (1974). *Retrieval of propositional information from long-term memory.* Cognitive Psychology, 6(4), 451–474.

Anderson, J. R., & Lebiere, C. (1998). *The Atomic Components of Thought.* Lawrence Erlbaum.

**用在哪：** `GraphFanPenalty` 的扇出惩罚。ACT-R 的关联强度为 `S − ln(fan)`；本系统边权是 0–1，改用 `1 − λ·ln(fan)` 做有界缩放，只取「扇出越大、单条边越弱」的结论，不直接照搬对数尺度。

### noisy-OR

Pearl, J. (1988). *Probabilistic Reasoning in Intelligent Systems: Networks of Plausible Inference.* Morgan Kaufmann.

**用在哪：** `-GraphCombine noisyor` 的扇入聚合 `1 − ∏(1 − pᵢ)`。默认用 `max`，因为记忆里的关联边不是独立证据；noisy-OR 作为可选项保留。

<a id="neuron-refs"></a>
## 神经元与认知架构

这一组文献支撑「神经元启发层」的概念映射；实现是工程隐喻，不是生物模型复刻。完整说明见 [neuron-layer.md](neuron-layer.md)。

- Collins, A. M., & Quillian, M. R. (1969). *Retrieval time from semantic memory.* Journal of Verbal Learning and Verbal Behavior, 8(2), 240–247. — 层级语义网络。
- Collins, A. M., & Loftus, E. F. (1975). *A spreading-activation theory of semantic processing.* Psychological Review, 82(6), 407–428. — 扩散激活。
- Tulving, E. (1972). *Episodic and semantic memory.* In E. Tulving & W. Donaldson (Eds.), Organization of Memory (pp. 381–403). Academic Press. — 情景/语义记忆区分。
- Kanerva, P. (1988). *Sparse Distributed Memory.* MIT Press. — 稀疏分布式记忆。
- McClelland, J. L., McNaughton, B. L., & O'Reilly, R. C. (1995). *Why there are complementary learning systems in the hippocampus and neocortex.* Psychological Review, 102(3), 419–457. — 互补学习系统（CLS）。
- Sumers, T. R., Yao, S., Narasimhan, K., & Griffiths, T. L. (2023). *Cognitive Architectures for Language Agents.* arXiv:2309.02427. — CoALA 认知架构。
- Xu, W., et al. (2025). *A-MEM: Agentic Memory for LLM Agents.* arXiv:2502.12110. — 智能体长期记忆。
- Edge, D., et al. (2024). *From Local to Global: A Graph RAG Approach to Query-Focused Summarization.* arXiv:2404.16130. — 图结构召回。

**用在哪：** 节点/突触/激活/巩固/遗忘的映射；扩散激活的跳数、阈值、扇出与衰减；Hebbian 共激活学习；保留分与软归档。对应实现：`memory-retrieve.ps1`、`memory-hebbian.ps1`、`memory-consolidate.ps1`、`memory-retention.ps1`。

## 情感维度（价值权重）

Russell, J. A. (1980). *A Circumplex Model of Affect.* Journal of Personality and Social Psychology, 39(6), 1161–1178.

**用在哪：** 价值权重里的 `valence`（效价）与 `arousal`（唤醒度）借用了情感维度模型的命名；具体权重是本系统自定义的工程参数，没有做心理测量学验证。

## 延伸阅读（未直接采用）

- Liu, N. F., Lin, K., Hewitt, J., Paranjape, A., Bevilacqua, M., Petroni, F., & Liang, P. (2024). *Lost in the Middle: How Language Models Use Long Contexts.* Transactions of the Association for Computational Linguistics, 12, 157–173. arXiv:2307.03172. <https://arxiv.org/abs/2307.03172> — 支持「只注入索引、正文按需读取」的设计取向。
- Packer, C., Wooders, S., Lin, K., Fang, V., Patil, S. G., Stoica, I., & Gonzalez, J. E. (2023). *MemGPT: Towards LLMs as Operating Systems.* arXiv:2310.08560. <https://arxiv.org/abs/2310.08560> — 分层记忆与上下文管理的相关系统；本系统采用更轻量的纯文本方案。

## 引用原则

1. 只引用实际影响过设计决策的文献；延伸阅读单独标注，不冒充依据。
2. 公式以代码为准；文献只解释「为什么这样取舍」。
3. 评估结论只对当前语料负责，不外推为通用能力证明。