param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Days = 180,
    [ValidateRange(0.0, 1.0)][double]$ArchiveThreshold = 0.2,
    [int]$MinLogEntries = 20,
    [switch]$Apply,
    [switch]$NoBackup
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$now = Get-Date

# ---- 读取检索日志，统计回忆次数与最后回忆时间 ----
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
        if ($o.private) { continue }
        $entries.Add($o)
    }
}

$recallCount = @{}
$lastRecall = @{}
foreach ($e in $entries) {
    $t = $null
    try { $t = [datetime]::Parse([string]$e.time) } catch { }
    foreach ($r in @($e.results)) {
        $n = ([string]$r.name).ToLower()
        if (-not $n) { continue }
        if (-not $recallCount.ContainsKey($n)) { $recallCount[$n] = 0 }
        $recallCount[$n]++
        if ($t -and (-not $lastRecall.ContainsKey($n) -or $t -gt $lastRecall[$n])) { $lastRecall[$n] = $t }
    }
}

# ---- 计算每个节点的保留分 ----
$excludeDirs = @('sessions', 'backups', 'tools', 'archive', 'logs', 'quarantine')
$skipNames = @('MEMORY.md', 'HANDOFF.md', 'LAST_SESSION.md', 'SCHEMA.md', 'GOVERNANCE.md', 'HEALTH.md', 'TEST-QUESTIONS.md', 'LINT-REPORT.md', 'RETRIEVAL-REPORT.md', 'RETENTION-REPORT.md', 'SENSITIVE-REPORT.md', 'EVAL-REPORT.md')
$rows = @()

foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
    $rel = $f.FullName.Substring($mem.Length + 1)
    $top = ($rel -split '\\')[0]
    if ($excludeDirs -contains $top) { continue }
    if ($skipNames -contains $f.Name -or $f.Name -eq 'INDEX.md') { continue }
    $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    if ($raw -match '(?m)^\s*(scope:\s*private|sensitivity:\s*high|private:\s*true)\s*$') { continue }

    $name = ''
    if ($raw -match '(?m)^name:\s*(.+?)\s*$') { $name = $Matches[1].Trim() }
    if (-not $name) { continue }

    $sal = 0.0; $stakes = 0.0; $conf = 0.0
    $line = ''
    if ($raw -match '(?m)^\s*[-*]?\s*(价值权重|value weights|value_weights)[：:]\s*(.+)$') { $line = $Matches[2] }
    if ($line -match 'salience\s*([0-9.]+)') { $sal = [double]$Matches[1] }
    if ($line -match 'stakes\s*([0-9.]+)') { $stakes = [double]$Matches[1] }
    if ($line -match 'confidence\s*([0-9.]+)') { $conf = [double]$Matches[1] }
    $pin = ($line -match 'user_pin\s*true')

    $key = $name.ToLower()
    $rc = 0
    if ($recallCount.ContainsKey($key)) { $rc = [int]$recallCount[$key] }
    $last = $f.LastWriteTime
    if ($lastRecall.ContainsKey($key) -and $lastRecall[$key] -gt $last) { $last = $lastRecall[$key] }

    # MemoryBank 式：S0 由价值权重决定，回忆增强 S；R = e^(-t/S)
    $s0 = 3.0 + 7.0 * $sal + 5.0 * $stakes + 3.0 * $conf
    if ($pin) { $s0 += 30.0 }
    $strength = $s0 + 2.0 * $rc
    $ageDays = [Math]::Max(0, ($now - $last).TotalDays)
    $retention = [Math]::Exp(-$ageDays / [Math]::Max(0.1, $strength))

    $domain = $top
    $safeDomain = ($domain -ne 'environment' -and $domain -ne 'runbooks')
    $isCandidate = ($retention -lt $ArchiveThreshold) -and ($ageDays -ge $Days) -and (-not $pin) -and ($stakes -lt 0.7) -and $safeDomain -and ($entries.Count -ge $MinLogEntries)

    $rows += [pscustomobject]@{
        Name = $name; Path = $rel; Domain = $domain; Retention = [math]::Round($retention, 3)
        AgeDays = [math]::Round($ageDays, 1); Recalls = $rc; Strength = [math]::Round($strength, 1)
        Pinned = $pin; Stakes = $stakes; Candidate = $isCandidate
    }
}

$rows = @($rows | Sort-Object Retention)
$candidates = @($rows | Where-Object { $_.Candidate })

# ---- sidecar：供未来检索降权使用 ----
$sidecar = Join-Path $mem 'retention.json'
$payload = @($rows | ForEach-Object {
    [ordered]@{ name = $_.Name; retention = $_.Retention; ageDays = $_.AgeDays; recalls = $_.Recalls; strength = $_.Strength; candidate = $_.Candidate }
})
$json = if ($payload.Count -eq 0) { '[]' } else { ConvertTo-Json -InputObject $payload -Depth 5 }
[IO.File]::WriteAllText($sidecar, $json, (New-Object Text.UTF8Encoding($false)))

# ---- 报告 ----
$report = New-Object System.Collections.Generic.List[string]
$report.Add('# 记忆保留分与归档报告')
$report.Add('')
$report.Add("- 时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$report.Add("- 模型：R = e^(-t/S)，S = S0 + 2×回忆次数；S0 由 salience/stakes/confidence/user_pin 决定")
$report.Add("- 归档阈值：R < $ArchiveThreshold，且 ≥$Days 天未活动，且日志 ≥$MinLogEntries 条")
$report.Add("- 日志条目：$($entries.Count)")
$report.Add('')
$report.Add('## 归档候选')
$report.Add('')
if ($candidates.Count -eq 0) {
    $report.Add('- 无（日志不足或没有满足安全条件的节点）')
} else {
    foreach ($r in $candidates) { $report.Add("- $($r.Name)（$($r.Path)）：R=$($r.Retention)，$($r.AgeDays) 天未活动，recalls=$($r.Recalls)") }
}
$report.Add('')
$report.Add('## 全部节点')
$report.Add('')
$report.Add('| 节点 | 保留分 | 未活动天数 | 回忆次数 | S | pin | 候选 |')
$report.Add('|---|---|---|---|---|---|---|')
foreach ($r in $rows) {
    $pin = if ($r.Pinned) { 'yes' } else { '' }
    $c = if ($r.Candidate) { 'YES' } else { '' }
    $report.Add("| $($r.Name) | $($r.Retention) | $($r.AgeDays) | $($r.Recalls) | $($r.Strength) | $pin | $c |")
}
$reportPath = Join-Path $mem 'RETENTION-REPORT.md'
[IO.File]::WriteAllText($reportPath, ($report -join "`n"), (New-Object Text.UTF8Encoding($false)))

Write-Output "保留分计算完成：节点 $($rows.Count)，候选 $($candidates.Count)，日志 $($entries.Count)"
Write-Output "报告：$reportPath"
if ($candidates.Count -gt 0) { $candidates | Select-Object Name,Retention,AgeDays,Recalls | Format-Table -AutoSize | Out-String -Width 160 }

if (-not $Apply) { exit 0 }
if ($candidates.Count -eq 0) { exit 0 }

if (-not $NoBackup) {
    & (Join-Path $mem 'tools\backup-memory.ps1') -Root $mem | Out-Null
}
$done = 0
foreach ($c in $candidates) {
    try {
        & (Join-Path $mem 'tools\memory-forget.ps1') -Name $c.Name -Root $mem -NoBackup | Out-Null
        $done++
    } catch { Write-Output "归档失败 $($c.Name)：$($_.Exception.Message)" }
}
Write-Output "软归档完成：$done / $($candidates.Count) 个节点（可恢复：archive/）。"
