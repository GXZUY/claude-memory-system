# 图表源文件

README 使用静态 PNG，避免 GitHub Mermaid 渲染器或浏览器翻译导致图不显示。源文件保留，方便修改后重新导出。

| 源文件 | 输出 | 用途 |
|---|---|---|
| `architecture.mmd` | `architecture.png` | 整体架构 |
| `retrieval-pipeline.mmd` | `retrieval-pipeline.png` | 检索流水线 |
| `neuron-layer.mmd` | `neuron-layer.png` | 神经元启发层 |

重新生成（在 `docs/diagrams/` 目录下）：

```powershell
npx --yes @mermaid-js/mermaid-cli -i architecture.mmd -o architecture.png -c mermaid-config.json --size 1400 -s 1 -b white
npx --yes @mermaid-js/mermaid-cli -i retrieval-pipeline.mmd -o retrieval-pipeline.png -c mermaid-config.json --size 1400 -s 1 -b white
npx --yes @mermaid-js/mermaid-cli -i neuron-layer.mmd -o neuron-layer.png -c mermaid-config.json --size 1400 -s 1 -b white
```

输出宽度约 1400px，README 里用 `<img width="860">` 显示；如需更清晰可把 `-s 1` 改成 `-s 2`。

如果只想改文字，直接编辑 `.mmd` 后重跑上面的命令，再提交 PNG 即可。