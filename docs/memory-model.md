# 记忆节点模型

## 节点格式

每个记忆节点是一个 Markdown 文件，开头是可选的 YAML frontmatter，正文用列表记录事实、来源和关联。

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
- synapses（可选）：[[目标]] 权重 0–1（关系类型）
- 作用域（可选）：scope: global | project | private；sensitivity: normal | high
- 内容：...
```

## 字段说明

| 字段 | 作用 |
|---|---|
| `name` | 稳定标识，用于 `[[链接]]`、检索和删除 |
| `description` | 索引行之外的第二层摘要，检索时参与打分 |
| `metadata.type` | `project` / `reference` / `feedback` / `user` |
| 日期 / 主题 / 归属 | 判断相关性的第一层线索 |
| 状态 | `active` 参与打分；`provisional` 表示未验证；`archived` 不参与 |
| 置信度 | 低置信度必须回源验证 |
| 重要度 | 先验分的一部分（1–10） |
| 来源 | 事实来源；不可信来源不能自动升级为偏好 |
| 有效时间 | 运行步骤、端口、密码、路径要有 `last_verified` |
| 关联 | 记忆网络的边；支持 1–2 跳扩散 |
| 价值权重 | 决定检索时的价值加成（见下） |
| 作用域 | `private` / `sensitivity: high` 默认不检索 |

## 节点粒度

- 一个文件只写一个连贯主题，控制在 **1–2 KB**；超过就拆分并互相链接。
- 一个节点强关联 **≤ 7±2 条**；不要为了链接而链接。
- 事实必须有来源和日期；未验证的标 `provisional`。
- 索引每行一条，根索引 ≤ 50 行；索引扇出 ≤ 20，树深 ≤ 4；超过就建子索引。

## 价值权重

价值权重让「重要、未验证、情绪强、被用户 pin」的记忆在检索时更靠前。默认公式：

```text
value = salience
      + 0.5 × stakes
      + 0.3 × confidence
      + 0.2 × arousal
      + 0.2 × |valence|
      + user_pin(1.0)
```

默认 `-ValueScale 0.3`，即价值分按 0.3 倍加入总分。`user_pin: true` 的节点额外获得 1.0 的价值分，适合「用户明确要求不能忘」的事实。组合思路参考 Generative Agents 的加权检索（[参考](references.md#generative-agents)），维度为本系统自定义。

## 关联与突触

- 正文里的 `[[name]]` 是弱关联，参与图扩散；突触/激活/学习的完整机制见 [neuron-layer.md](neuron-layer.md)。
- frontmatter 的 `synapses` 可以给边加权重：`[[target]] 0.8（关系类型）`。
- `memory-hebbian.ps1` 从检索日志学习「被同时召回」的节点对，写入 `synapses-learned.json`；检索时与手写关联合并。
- 关联类型：`parent`、`related`、`derived_from`、`supersedes`、`contradicts`、`same_as`。

## 作用域与隐私

- `scope: private` 或 `sensitivity: high` 的节点默认不参与检索；`-IncludePrivate` 可显式包含。
- 私人模式（`.private-mode`）开启后，会话归档只写元数据；敏感主题在归档中替换为 `[已隐藏]`。
- 外部/不可信内容先进入 `quarantine/`，不索引、不检索；提升为正式记忆必须人工确认。

## 文件命名

- 语义节点：`<域>/<topic>.md`，如 `projects/example/overview.md`。
- 会话归档：`sessions/YYYY-MM-DD_HHmmss_<sessionid前8位>.md`。
- 归档节点：`archive/<原相对路径>`。
- 审计文件：`logs/memory-changes-YYYY-MM-DD.jsonl`、`logs/memory-manifest.json`。