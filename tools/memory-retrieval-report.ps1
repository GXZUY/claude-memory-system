param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Days = 7,
    [int]$TopNodes = 10
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$cutoff = (Get-Date).AddDays(-$Days)

# ---- 读取检索日志 ----
$entries = New-Object System.Collections.Generic.List[object]
$sources = @()
$logsDir = Join-Path $mem 'logs'
if (Test-Path -LiteralPath $logsDir) {
    $sources += @(Get-ChildItem -LiteralPath $logsDir -Filter 'retrieval-*.jsonl' -File -ErrorAction SilentlyContinue)
}
$legacy = Join-Path $mem 'retrieval-log.jsonl'
if (Test-Path -LiteralPath $legacy) { $sources += Get-Item -LiteralPath $legacy }

foreach ($f in $sources) {
    foreach ($line in (Get-Content -LiteralPath $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if (-not $line.Trim()) { continue }
        try { $o = $line | ConvertFrom-Json } catch { continue }
        $t = $null
        try { $t = [datetime]::Parse([string]$o.time) } catch { }
        if ($t -and $t -lt $cutoff) { continue }
        $entries.Add($o)
    }
}

$total = $entries.Count
$privateCount = @($entries | Where-Object { $_.private }).Count
$zero = @($entries | Where-Object {
    $rc = 0
    if ($null -ne $_.resultCount) { $rc = [int]$_.resultCount } else { $rc = @($_.results).Count }
    $rc -eq 0
}).Count
$lowTop = @($entries | Where-Object {
    $rs = @($_.results)
    $rs.Count -gt 0 -and $rs[0].confidence -eq 'low'
}).Count
$elapsed = @($entries | Where-Object { $null -ne $_.elapsedMs } | ForEach-Object { [double]$_.elapsedMs })
$avgElapsed = 0
if ($elapsed.Count -gt 0) { $avgElapsed = [math]::Round(($elapsed | Measure-Object -Average).Average, 1) }

$nodeCounts = @{}
$queryCounts = @{}
$lowQueries = @{}
foreach ($e in $entries) {
    $i = 0
    foreach ($r in @($e.results)) {
        if ($r.name) {
            $w = if ($i -eq 0) { 2 } else { 1 }
            if (-not $nodeCounts.ContainsKey($r.name)) { $nodeCounts[$r.name] = 0 }
            $nodeCounts[$r.name] += $w
        }
        $i++
    }
    $q = [string]$e.query
    if ($q -and $q -ne '[已隐藏]') {
        if (-not $queryCounts.ContainsKey($q)) { $queryCounts[$q] = 0 }
        $queryCounts[$q]++
        $rs = @($e.results)
        if ($rs.Count -gt 0 -and $rs[0].confidence -eq 'low') {
            if (-not $lowQueries.ContainsKey($q)) { $lowQueries[$q] = 0 }
            $lowQueries[$q]++
        }
    }
}

$topNodeRows = $nodeCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First $TopNodes
$topQueryRows = $queryCounts.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10
$lowQueryRows = $lowQueries.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10
$recent = @($entries | Select-Object -Last 10)

# ---- 巩固候选扫描 ----
function Get-Bigrams([string]$s) {
    $n = ([regex]::Replace($s.ToLower(), '[^a-z0-9一-鿿]', ''))
    $set = New-Object System.Collections.Generic.HashSet[string]
    for ($i = 0; $i -lt $n.Length - 1; $i++) { [void]$set.Add($n.Substring($i, 2)) }
    return $set
}

function Get-Jaccard($a, $b) {
    if (-not $a -or -not $b -or $a.Count -eq 0 -or $b.Count -eq 0) { return 0.0 }
    $inter = 0
    foreach ($x in $a) { if ($b.Contains($x)) { $inter++ } }
    $union = $a.Count + $b.Count - $inter
    if ($union -le 0) { return 0.0 }
    return $inter / [double]$union
}

$excludeDirs = @('sessions', 'backups', 'tools', 'archive', 'logs', 'quarantine')
$skipNames = @('MEMORY.md', 'HANDOFF.md', 'LAST_SESSION.md', 'SCHEMA.md', 'GOVERNANCE.md', 'HEALTH.md', 'TEST-QUESTIONS.md', 'LINT-REPORT.md', 'RETRIEVAL-REPORT.md', 'RETENTION-REPORT.md', 'SENSITIVE-REPORT.md', 'EVAL-REPORT.md')
$nodes = @()
foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
    $rel = $f.FullName.Substring($mem.Length + 1)
    $top = ($rel -split '\\')[0]
    if ($excludeDirs -contains $top) { continue }
    if ($skipNames -contains $f.Name -or $f.Name -eq 'INDEX.md') { continue }
    $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    $name = ''
    $desc = ''
    if ($raw -match '(?m)^name:\s*(.+?)\s*$') { $name = $Matches[1].Trim() }
    if ($raw -match '(?m)^description:\s*(.+?)\s*$') { $desc = $Matches[1].Trim() }
    $links = ([regex]::Matches($raw, '\[\[')).Count
    $verified = $null
    if ($raw -match '(?m)last_verified\s+([0-9]{4}-[0-9]{2}-[0-9]{2})') {
        try { $verified = [datetime]::Parse($Matches[1]) } catch { }
    }
    $nodes += [pscustomobject]@{
        Name = $name; Desc = $desc; Rel = $rel; Raw = $raw; Size = $raw.Length; Links = $links
        Verified = $verified; Modified = $f.LastWriteTime
        Tokens = (Get-Bigrams ($name + ' ' + $desc))
    }
}

$pairs = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -lt $nodes.Count; $i++) {
    for ($j = $i + 1; $j -lt $nodes.Count; $j++) {
        $sim = Get-Jaccard $nodes[$i].Tokens $nodes[$j].Tokens
        if ($sim -ge 0.55) {
            $pairs.Add([pscustomobject]@{
                Sim = [math]::Round($sim, 2)
                A = $nodes[$i].Name
                B = $nodes[$j].Name
                APath = $nodes[$i].Rel
                BPath = $nodes[$j].Rel
            })
        }
    }
}
$pairs = @($pairs | Sort-Object Sim -Descending | Select-Object -First 10)

$stale = @($nodes | Where-Object {
    # last_verified 是人工验证时间；缺失时退回文件修改时间，避免把刚写入的节点误报为 90 天未验证
    $lastTouched = if ($_.Verified) { $_.Verified } else { $_.Modified }
    $lastTouched -lt (Get-Date).AddDays(-90)
} | Sort-Object Modified | Select-Object -First 10)

$oversized = @($nodes | Where-Object { $_.Size -gt 4096 -or $_.Links -gt 9 })

# ---- 生成报告 ----
$report = New-Object System.Collections.Generic.List[string]
$report.Add('# 检索与巩固报告')
$report.Add('')
$report.Add("- 时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$report.Add("- 范围：最近 $Days 天")
$report.Add("- 日志来源：$($sources.Count) 个文件，条目 $total")
$report.Add('')
$report.Add('## 检索统计')
$report.Add('')
$report.Add("- 总查询：$total")
$report.Add("- 私人模式（内容隐藏）：$privateCount")
$report.Add("- 零结果：$zero")
$report.Add("- 低置信度 top1：$lowTop")
$report.Add("- 平均耗时：$avgElapsed ms")
$report.Add('')
$report.Add('## 热门命中节点')
$report.Add('')
if ($topNodeRows.Count -eq 0) {
    $report.Add('- 无数据')
} else {
    foreach ($r in $topNodeRows) { $report.Add("- $($r.Key)：$($r.Value) 次（top1 计 2）") }
}
$report.Add('')
$report.Add('## 高频查询')
$report.Add('')
if ($topQueryRows.Count -eq 0) {
    $report.Add('- 无数据')
} else {
    foreach ($r in $topQueryRows) { $report.Add("- $($r.Key)：$($r.Value) 次") }
}
$report.Add('')
$report.Add('## 低置信度查询（建议补充节点表述或同义词）')
$report.Add('')
if ($lowQueryRows.Count -eq 0) {
    $report.Add('- 无')
} else {
    foreach ($r in $lowQueryRows) { $report.Add("- $($r.Key)：$($r.Value) 次") }
}
$report.Add('')
$report.Add('## 巩固候选')
$report.Add('')
$report.Add('### 相似节点对（Jaccard ≥ 0.55，建议人工确认合并）')
$report.Add('')
if ($pairs.Count -eq 0) {
    $report.Add('- 无')
} else {
    foreach ($p in $pairs) { $report.Add("- $($p.A) ↔ $($p.B)（$($p.Sim)）：$($p.APath) / $($p.BPath)") }
}
$report.Add('')
$report.Add('### 过期节点（90 天未验证且未更新）')
$report.Add('')
if ($stale.Count -eq 0) {
    $report.Add('- 无')
} else {
    foreach ($n in $stale) {
        $v = if ($n.Verified) { $n.Verified.ToString('yyyy-MM-dd') } else { '无 last_verified，文件修改于 ' + $n.Modified.ToString('yyyy-MM-dd') }
        $report.Add("- $($n.Name)（$($n.Rel)）：$v")
    }
}
$report.Add('')
$report.Add('### 超大/链接过多')
$report.Add('')
if ($oversized.Count -eq 0) {
    $report.Add('- 无')
} else {
    foreach ($n in $oversized) { $report.Add("- $($n.Name)（$($n.Rel)）：$($n.Size) 字符，$($n.Links) 个链接") }
}
$report.Add('')
$report.Add('## Hebbian 学习关联（sidecar）')
$report.Add('')
$learnedPath = Join-Path $mem 'synapses-learned.json'
if (Test-Path -LiteralPath $learnedPath) {
    try {
        $learned = @(Get-Content -LiteralPath $learnedPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        if ($learned.Count -eq 0) {
            $report.Add('- 无')
        } else {
            foreach ($e in ($learned | Select-Object -First 10)) {
                $report.Add("- $($e.source) ↔ $($e.target)：weight=$($e.weight)，count=$($e.count)")
            }
        }
    } catch { $report.Add('- 读取失败') }
} else {
    $report.Add('- 无（运行 `tools/memory-hebbian.ps1` 生成）')
}
$report.Add('')
$report.Add('## 最近查询')
$report.Add('')
foreach ($e in $recent) { $report.Add("- [$($e.time)] $($e.query)") }

$reportPath = Join-Path $mem 'RETRIEVAL-REPORT.md'
[IO.File]::WriteAllText($reportPath, ($report -join "`n"), (New-Object Text.UTF8Encoding($false)))

Write-Output "报告完成：$reportPath"
Write-Output "查询 $total 条；零结果 $zero；低置信度 top1 $lowTop；相似节点对 $($pairs.Count)；过期节点 $($stale.Count)"
