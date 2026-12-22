param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Days = 30,
    [double]$DecayPerDay = 0.95,
    [int]$MinCount = 1,
    [int]$MaxPairs = 200,
    [int]$ReadWindowMinutes = 30,
    [double]$RetrievalWeight = 0.2,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$cutoff = (Get-Date).AddDays(-$Days)
$sidecar = Join-Path $mem 'synapses-learned.json'

# ---- 读取检索日志 ----
$entries = New-Object System.Collections.Generic.List[object]
$sources = @()
$logsDir = Join-Path $mem 'logs'
if (Test-Path -LiteralPath $logsDir) {
    $sources += @(Get-ChildItem -LiteralPath $logsDir -Filter 'retrieval-*.jsonl' -File -ErrorAction SilentlyContinue)
}
$legacy = Join-Path $mem 'retrieval-log.jsonl'
if (Test-Path -LiteralPath $legacy) { $sources += Get-Item -LiteralPath $legacy }

# ---- 读取真实 Read 事件（优先学习“实际读过”的共激活，而非检索结果共现）----
$readEntries = New-Object System.Collections.Generic.List[object]
if (Test-Path -LiteralPath $logsDir) {
    foreach ($rf in @(Get-ChildItem -LiteralPath $logsDir -Filter 'read-*.jsonl' -File -ErrorAction SilentlyContinue)) {
        foreach ($line in (Get-Content -LiteralPath $rf.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            if (-not $line.Trim()) { continue }
            try { $ro = $line | ConvertFrom-Json } catch { continue }
            $rt = $null
            try { $rt = [datetime]::Parse([string]$ro.time) } catch { }
            if ($rt -and $rt -lt $cutoff) { continue }
            if (-not $ro.name) { continue }
            $readEntries.Add($ro)
        }
    }
}

foreach ($f in $sources) {
    foreach ($line in (Get-Content -LiteralPath $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if (-not $line.Trim()) { continue }
        try { $o = $line | ConvertFrom-Json } catch { continue }
        $t = $null
        try { $t = [datetime]::Parse([string]$o.time) } catch { }
        if ($t -and $t -lt $cutoff) { continue }
        if ($o.private) { continue }
        $entries.Add($o)
    }
}

# ---- 载入旧权重并按天衰减 ----
$pairs = @{}
$now = Get-Date
if (Test-Path -LiteralPath $sidecar) {
    try {
        $old = Get-Content -LiteralPath $sidecar -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($e in @($old)) {
            if (-not $e.source -or -not $e.target) { continue }
            $key = (([string]$e.source).ToLower() + '|' + ([string]$e.target).ToLower())
            $last = $null
            try { $last = [datetime]::Parse([string]$e.last) } catch { }
            $days = 0
            if ($last) { $days = [Math]::Max(0, ($now - $last).TotalDays) }
            $w = [double]$e.weight * [Math]::Pow($DecayPerDay, $days)
            if ($w -gt 0.001) {
                $lastVal = $now.ToString('s')
                if ($last) { $lastVal = $last.ToString('s') }
                $pairs[$key] = [pscustomobject]@{
                    Source = ([string]$e.source).ToLower()
                    Target = ([string]$e.target).ToLower()
                    Weight = $w
                    Count = [int]$e.count
                    Last = $lastVal
                }
            }
        }
    } catch { }
}

# ---- 从检索日志累积共激活（只取结果中的前 5 个节点；权重低于真实阅读）----
$maxCount = 0
foreach ($e in $entries) {
    $names = @($e.results | ForEach-Object { ([string]$_.name).ToLower() } | Where-Object { $_ } | Select-Object -First 5)
    if ($names.Count -lt 2) { if ($names.Count -eq 1) { $maxCount = [Math]::Max($maxCount, 1) }; continue }
    for ($i = 0; $i -lt $names.Count; $i++) {
        for ($j = $i + 1; $j -lt $names.Count; $j++) {
            $a = $names[$i]; $b = $names[$j]
            $key = if ([string]::CompareOrdinal($a, $b) -le 0) { "$a|$b" } else { "$b|$a" }
            if (-not $pairs.ContainsKey($key)) {
                $pairs[$key] = [pscustomobject]@{ Source = $a; Target = $b; Weight = 0.0; Count = 0; Last = $now.ToString('s') }
            }
            $pairs[$key].Weight += $RetrievalWeight
            $pairs[$key].Count++
            $pairs[$key].Last = $now.ToString('s')
            $maxCount = [Math]::Max($maxCount, $pairs[$key].Count)
        }
    }
}

# ---- 从 Read 日志累积真实阅读共激活（同一 session 内相邻读取，默认 30 分钟内算一次）----
$readGroups = @{}
foreach ($e in $readEntries) {
    $sess = [string]$e.session
    if (-not $sess) {
        try { $sess = 'hour-' + ([datetime]::Parse([string]$e.time)).ToString('yyyyMMddHH') } catch { $sess = 'unknown' }
    }
    if (-not $readGroups.ContainsKey($sess)) { $readGroups[$sess] = New-Object System.Collections.Generic.List[object] }
    $readGroups[$sess].Add($e)
}
$readPairCount = 0
foreach ($sess in @($readGroups.Keys)) {
    $items = @($readGroups[$sess] | Sort-Object { try { [datetime]::Parse([string]$_.time) } catch { [datetime]::MinValue } })
    for ($i = 1; $i -lt $items.Count; $i++) {
        $prev = $items[$i - 1]
        $cur = $items[$i]
        $a = ([string]$prev.name).ToLower()
        $b = ([string]$cur.name).ToLower()
        if (-not $a -or -not $b -or $a -eq $b) { continue }
        $t1 = $null; $t2 = $null
        try { $t1 = [datetime]::Parse([string]$prev.time); $t2 = [datetime]::Parse([string]$cur.time) } catch { continue }
        if (($t2 - $t1).TotalMinutes -gt $ReadWindowMinutes) { continue }
        $key = if ([string]::CompareOrdinal($a, $b) -le 0) { "$a|$b" } else { "$b|$a" }
        if (-not $pairs.ContainsKey($key)) {
            $pairs[$key] = [pscustomobject]@{ Source = $a; Target = $b; Weight = 0.0; Count = 0; Last = $now.ToString('s') }
        }
        $pairs[$key].Weight += 1.0
        $pairs[$key].Count++
        $pairs[$key].Last = $now.ToString('s')
        $readPairCount++
        $maxCount = [Math]::Max($maxCount, $pairs[$key].Count)
    }
}

# ---- 归一化并筛选 ----
$list = @($pairs.Values | Where-Object { $_.Count -ge $MinCount -and $_.Weight -gt 0 } |
    Sort-Object Weight -Descending | Select-Object -First $MaxPairs)
$maxWeight = 0.0
foreach ($p in $list) { if ($p.Weight -gt $maxWeight) { $maxWeight = $p.Weight } }
if ($maxWeight -le 0) { $maxWeight = 1.0 }
foreach ($p in $list) {
    $p.Weight = [Math]::Round($p.Weight / $maxWeight, 3)
}

$result = @($list | ForEach-Object {
    [ordered]@{ source = $_.Source; target = $_.Target; weight = $_.Weight; count = $_.Count; last = $_.Last }
})

Write-Output "Hebbian 学习：检索日志 $($entries.Count) 条 / 阅读日志 $($readEntries.Count) 条（真实阅读对 $readPairCount），关联对 $($result.Count) 对"
$result | Select-Object -First 10 | ForEach-Object { "  $($_.source) <-> $($_.target)：weight=$($_.weight), count=$($_.count)" }

if ($DryRun) { exit 0 }

$json = if ($result.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $result -Depth 5 }
[IO.File]::WriteAllText($sidecar, $json, (New-Object Text.UTF8Encoding($false)))
Write-Output "已写入：$sidecar"
