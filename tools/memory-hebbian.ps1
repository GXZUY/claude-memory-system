param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Days = 30,
    [double]$DecayPerDay = 0.95,
    [int]$MinCount = 1,
    [int]$MaxPairs = 200,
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
                $pairs[$key] = [pscustomobject]@{
                    Source = ([string]$e.source).ToLower()
                    Target = ([string]$e.target).ToLower()
                    Weight = $w
                    Count = [int]$e.count
                    Last = $now
                }
            }
        }
    } catch { }
}

# ---- 从日志累积共激活（只取结果中的前 5 个节点）----
$maxCount = 0
foreach ($e in $entries) {
    $names = @($e.results | ForEach-Object { ([string]$_.name).ToLower() } | Where-Object { $_ } | Select-Object -First 5)
    if ($names.Count -lt 2) { if ($names.Count -eq 1) { $maxCount = [Math]::Max($maxCount, 1) }; continue }
    for ($i = 0; $i -lt $names.Count; $i++) {
        for ($j = $i + 1; $j -lt $names.Count; $j++) {
            $a = $names[$i]; $b = $names[$j]
            $key = if ([string]::CompareOrdinal($a, $b) -le 0) { "$a|$b" } else { "$b|$a" }
            if (-not $pairs.ContainsKey($key)) {
                $pairs[$key] = [pscustomobject]@{ Source = $a; Target = $b; Weight = 0.0; Count = 0; Last = $now }
            }
            $pairs[$key].Weight += 1.0
            $pairs[$key].Count++
            $maxCount = [Math]::Max($maxCount, $pairs[$key].Count)
        }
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
    $p.Last = $now.ToString('s')
}

$result = @($list | ForEach-Object {
    [ordered]@{ source = $_.Source; target = $_.Target; weight = $_.Weight; count = $_.Count; last = $_.Last }
})

Write-Output "Hebbian 学习：日志 $($entries.Count) 条，关联对 $($result.Count) 对"
$result | Select-Object -First 10 | ForEach-Object { "  $($_.source) <-> $($_.target)：weight=$($_.weight), count=$($_.count)" }

if ($DryRun) { exit 0 }

$json = if ($result.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $result -Depth 5 }
[IO.File]::WriteAllText($sidecar, $json, (New-Object Text.UTF8Encoding($false)))
Write-Output "已写入：$sidecar"
