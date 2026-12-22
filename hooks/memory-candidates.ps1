param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Top = 3,
    [double]$MinScore = 7.5,
    [double]$MinMatch = 0.25,
    [int]$AnchorLimit = 3,
    [int]$SupplementLimit = 4,
    [double]$MinActivation = 0.07
)

# UserPromptSubmit hook: run the local memory retriever with the user's prompt
# and inject only a tiny candidate list (name + path + score). Details stay on disk.
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$raw = ''
try {
    # 显式按 UTF-8 读取 stdin，避免控制台代码页（如 936/GBK）把中文 prompt 解成乱码。
    $stdin = [Console]::OpenStandardInput()
    $sr = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)), $true)
    $raw = $sr.ReadToEnd()
    $sr.Dispose()
} catch { }
if (-not $raw) { exit 0 }
$hook = $null
try { $hook = $raw | ConvertFrom-Json } catch { exit 0 }
if (-not $hook) { exit 0 }

$prompt = [string]$hook.prompt
if (-not $prompt) { exit 0 }
$trim = $prompt.Trim()
if ($trim.Length -lt 4) { exit 0 }
if ($trim.StartsWith('/')) { exit 0 }

# Private mode: no retrieval, no injection, no log.
if (Test-Path -LiteralPath (Join-Path $MemoryRoot '.private-mode')) { exit 0 }

$query = $trim
if ($query.Length -gt 300) { $query = $query.Substring(0, 300) }

$retriever = Join-Path $MemoryRoot 'tools\memory-retrieve.ps1'
if (-not (Test-Path -LiteralPath $retriever)) { exit 0 }

$json = $null
try { $json = & $retriever -Query $query -Top $Top -Root $MemoryRoot -Json -UseAliases } catch { exit 0 }
if (-not $json) { exit 0 }

$data = $null
try { $data = (($json -join "`n") | ConvertFrom-Json) } catch { exit 0 }
if (-not $data) { exit 0 }

$results = @($data.results)
if ($results.Count -eq 0) { exit 0 }

# 负例门控（2026-12-21）：只注入高置信、至少命中 2 个查询词且达阈值的候选。
# 评估（dev 30 + sealed2 20 + cases 19）：正例候选保留 69/69，负例注入从 10/40 降到 5/40。
# 2026-12-22 v3：锚点与神经元补充分栏注入；补充只从锚点扩散，不参与锚点排名。
$anchors = @()
if ($data.PSObject.Properties.Name -contains 'anchors' -and $data.anchors) {
    $anchors = @($data.anchors)
}
if ($anchors.Count -eq 0) {
    $anchors = @($results | ForEach-Object {
        [pscustomobject]@{ name = $_.name; path = $_.path; score = $_.score; match = 1.0; matchedCount = $_.matchedCount; confidence = $_.confidence }
    })
}
$picked = @($anchors | Where-Object {
    ([double]$_.score -ge $MinScore) -and
    ([double]$_.match -ge $MinMatch) -and
    ([string]$_.confidence -eq 'high') -and
    ([int]$_.matchedCount -ge 2)
} | Select-Object -First $AnchorLimit)
if ($picked.Count -eq 0) { exit 0 }

$supp = @()
if ($picked.Count -gt 0 -and $data.PSObject.Properties.Name -contains 'supplements' -and $data.supplements) {
    $anchorNames = @{}
    foreach ($a in $picked) { $anchorNames[([string]$a.name).ToLower()] = $true }
    $supp = @($data.supplements | Where-Object {
        -not $anchorNames.ContainsKey(([string]$_.name).ToLower()) -and
        ([double]$_.activation -ge $MinActivation)
    } | Select-Object -First $SupplementLimit)
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('[记忆候选] 检索器根据本次提问给出的候选（只有名字+路径，正文未加载；判断相关就 Read 对应文件验证）：')
$lines.Add('[锚点] 词面/别名 + 实体门槛，优先读这些：')
foreach ($r in $picked) {
    $score = [math]::Round([double]$r.score, 1)
    $match = [math]::Round([double]$r.match, 2)
    $lines.Add(('- {0} ({1}, {2}, 匹配 {3}, 命中 {4}) -> {5}' -f $r.name, $r.confidence, $score, $match, $r.matchedCount, $r.path))
}
if ($supp.Count -gt 0) {
    $lines.Add('[神经元补充] 从锚点扩散出来的关联节点，仅作补充核对：')
    foreach ($r in $supp) {
        $act = [math]::Round([double]$r.activation, 2)
        $via = [string]$r.via
        if ($via.Length -gt 90) { $via = $via.Substring(0, 90) + '…' }
        $lines.Add(('- {0} ({1}, 激活 {2}, {3}) -> {4}' -f $r.name, $r.confidence, $act, $via, $r.path))
    }
}
$ctx = $lines -join "`n"
if ($ctx.Length -gt 2200) { $ctx = $ctx.Substring(0, 2200) + '…' }

$obj = [ordered]@{
    hookSpecificOutput = [ordered]@{
        hookEventName     = 'UserPromptSubmit'
        additionalContext = $ctx
    }
}
[Console]::Out.Write(($obj | ConvertTo-Json -Depth 6 -Compress))
exit 0
