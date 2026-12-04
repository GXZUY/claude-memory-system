# 同义词与领域别名

## 设计

`tools/memory-synonyms.json` v2 分成两层：

| 层 | 键 | 默认 | 用途 |
|---|---|---|---|
| 真同义词/近义词 | `synonyms` | **启用** | 跑→启动/运行、文件夹→目录/路径、接口→api |
| 领域/双语别名 | `aliases` | **关闭** | 缓存→Redis、页面→前端、管理员→登录、凭证→账号/密码 |

领域别名只有在传 `-UseAliases` 时才参与扩展。

## 为什么拆开

查询扩展能提高召回，但会引入 **query drift**：扩展词偏离原始意图时，精度会下降。领域别名（尤其是「缓存→Redis」「凭证→账号/密码」）很容易把不相关项目拉进来，因此默认关闭，按需开启。

## 评估

在四个 sealed 集上对比（默认作用域门控开启）：

| 配置 | sealed2 | sealed3 | sealed4 | sealed5 |
|---|---|---|---|---|
| 旧版混合同义词 | 13/20 | 20/20 | 20/20 | 19/20 |
| 新版：synonyms 开、aliases 关 | **14/20** | **20/20** | **20/20** | **19/20** |
| 新版：aliases 也开 | 14/20 | 19/20 | 20/20 | 19/20 |

`aliases` 开时 sealed3 的「登录系统用的凭证」被 demo-center 抢位（凭证→账号/密码 的漂移），因此默认关闭。

## 来源与边界

手工整理，参考以下资源校核，**没有整库导入**：

- HIT-CIR 同义词词林扩展版：<https://www.ltp-cloud.com/download>
- OpenHowNet：<https://github.com/thunlp/OpenHowNet>
- Chinese Open WordNet（COW）：<https://bond-lab.github.io/cow/>
- Query Expansion Techniques for IR: a Survey：<https://arxiv.org/html/1708.00247v2>

后续新增同义词的原则：

1. 只加有证据的真同义词/近义词；领域联想放 `aliases`。
2. 每次改动跑 sealed2–5 回归；出现 query drift 就回退。
3. 不从大词库整库导入；大词库只用来校核小词表。