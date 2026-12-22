param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [string]$OutFile = '',
    [switch]$NoHistory
)

# 记忆检索质量周报：跑开发留出集 + sealed2，对比基线和上次记录，写入 EVAL-REPORT.md。
# 用法：powershell -File tools\memory-eval-report.ps1 [-Root ...]
$ErrorActionPreference = 'Stop'
$mem = $Root
$tools = Join-Path $mem 'tools'
$evalScript = Join-Path $tools 'memory-eval.ps1'
if (-not (Test-Path -LiteralPath $evalScript)) { throw "找不到评估脚本：$evalScript" }
if (-not $OutFile) { $OutFile = Join-Path $mem 'EVAL-REPORT.md' }

$cases = @(
    [pscustomobject]@{ Key = 'holdout'; Label = '开发留出集（holdout，30 例）'; File = 'memory-eval-holdout.json'; BaseTop1 = 23; BaseTotal = 30; Note = '12-04 基线 23/30' },
    [pscustomobject]@{ Key = 'sealed2'; Label = 'sealed2（20 例）'; File = 'memory-eval-sealed2.json'; BaseTop1 = 14; BaseTotal = 20; Note = '12-04 基线 14/20' }
)

function Invoke-EvalSet([string]$casesFile) {
    $lines = @(& $evalScript -CasesFile $casesFile -UseAliases 2>&1 | ForEach-Object { [string]$_ })
    $posLine = $lines | Where-Object { $_ -match '^positive=' } | Select-Object -Last 1
    $negLine = $lines | Where-Object { $_ -match '^negative=' } | Select-Object -Last 1
    $hardLine = $lines | Where-Object { $_ -match '^hardNegative=' } | Select-Object -Last 1
    if (-not $posLine) { throw "评估输出缺少 Summary：$casesFile" }
    $m = [regex]::Match($posLine, '^positive=(\d+)\s+top1=(\d+)/(\d+)\s+\(([0-9.]+)%\)\s+top2=(\d+)/(\d+)\s+\(([0-9.]+)%\)\s+mrr=([0-9.]+)')
    if (-not $m.Success) { throw "无法解析正例 Summary：$posLine" }
    $negFalse = 0; $negTotal = 0
    if ($negLine) {
        $mn = [regex]::Match($negLine, '^negative=(\d+)\s+falseRecall=(\d+)/(\d+)')
        if ($mn.Success) { $negTotal = [int]$mn.Groups[1].Value; $negFalse = [int]$mn.Groups[2].Value }
    }
    $hardFalse = 0; $hardTotal = 0
    if ($hardLine) {
        $mh = [regex]::Match($hardLine, '^hardNegative=(\d+)\s+falseRecall=(\d+)/(\d+)')
        if ($mh.Success) { $hardTotal = [int]$mh.Groups[1].Value; $hardFalse = [int]$mh.Groups[2].Value }
    }
    return [pscustomobject]@{
        Positive = [int]$m.Groups[1].Value
        Top1     = [int]$m.Groups[2].Value
        Top1Total = [int]$m.Groups[3].Value
        Top1Pct  = [double]$m.Groups[4].Value
        Top2     = [int]$m.Groups[5].Value
        Top2Total = [int]$m.Groups[6].Value
        Top2Pct  = [double]$m.Groups[7].Value
        Mrr      = [double]$m.Groups[8].Value
        NegFalse = $negFalse
        NegTotal = $negTotal
        HardFalse = $hardFalse
        HardTotal = $hardTotal
    }
}

# 读取历史（每个 set 取最后一条）
$historyPath = Join-Path (Join-Path $mem 'logs') 'eval-history.jsonl'
$prevBySet = @{}
if (Test-Path -LiteralPath $historyPath) {
    foreach ($line in (Get-Content -LiteralPath $historyPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if (-not $line.Trim()) { continue }
        try {
            $h = $line | ConvertFrom-Json
            if ($h.set) { $prevBySet[[string]$h.set] = $h }
        } catch { }
    }
}

$now = Get-Date
$rows = New-Object System.Collections.Generic.List[object]
$reasons = New-Object System.Collections.Generic.List[string]
$warnings = New-Object System.Collections.Generic.List[string]
$failures = New-Object System.Collections.Generic.List[string]
foreach ($c in $cases) {
    $casesFile = Join-Path $tools $c.File
    $r = $null
    try {
        $r = Invoke-EvalSet $casesFile
    } catch {
        $failures.Add("$($c.Key)：$($_.Exception.Message)")
        $rows.Add([pscustomobject]@{ Case = $c; Result = $null; Prev = $null; Status = 'FAIL'; Reasons = @($_.Exception.Message) })
        continue
    }
    $prev = $null
    if ($prevBySet.ContainsKey($c.Key)) { $prev = $prevBySet[$c.Key] }
    $setReasons = New-Object System.Collections.Generic.List[string]
    if ($r.Top1 -lt $c.BaseTop1) { $setReasons.Add("top1 $($r.Top1)/$($r.Top1Total) 低于基线 $($c.BaseTop1)/$($c.BaseTotal)") }
    if ($prev) {
        if ($r.Top1 -lt [int]$prev.top1) { $setReasons.Add("top1 $($prev.top1) → $($r.Top1)") }
        if ($r.Top2 -lt [int]$prev.top2) { $setReasons.Add("top2 $($prev.top2) → $($r.Top2)") }
        if ($r.Mrr -lt ([double]$prev.mrr - 0.002)) { $setReasons.Add(("MRR {0:N3} → {1:N3}" -f [double]$prev.mrr, $r.Mrr)) }
        if ($r.HardFalse -gt [int]$prev.hardFalse -and $r.HardTotal -gt 0) { $setReasons.Add("难负例假召回 $($prev.hardFalse)/$($prev.hardTotal) → $($r.HardFalse)/$($r.HardTotal)") }
        if ($r.NegFalse -gt [int]$prev.negFalse -and $r.NegTotal -gt 0) { $setReasons.Add("简单负例假召回 $($prev.negFalse)/$($prev.negTotal) → $($r.NegFalse)/$($r.NegTotal)") }
    }
    $setStatus = if ($setReasons.Count -gt 0) { 'REGRESSION' } else { 'OK' }
    if ($setStatus -eq 'REGRESSION') { foreach ($x in $setReasons) { $reasons.Add("$($c.Key)：$x") } }
    $rows.Add([pscustomobject]@{ Case = $c; Result = $r; Prev = $prev; Status = $setStatus; Reasons = @($setReasons) })
}

$overall = 'OK'
if ($failures.Count -gt 0) { $overall = 'FAIL' }
elseif ($reasons.Count -gt 0) { $overall = 'REGRESSION' }

$report = New-Object System.Collections.Generic.List[string]
$report.Add('# 记忆检索评估报告')
$report.Add('')
$report.Add("- 时间：$($now.ToString('yyyy-MM-dd HH:mm:ss'))")
$report.Add('- 模式：`-UseAliases`（与 UserPromptSubmit 钩子一致）')
$report.Add("- 状态：$overall")
$report.Add('- 基线：' + (($cases | ForEach-Object { "$($_.Key) ≥ $($_.BaseTop1)/$($_.BaseTotal)" }) -join '；'))
$report.Add('- 说明：holdout 与 sealed2 均已用于调参，视为 dev 集；100% 不代表独立泛化。sealed7 已于 2026-12-21 单独跑过（20/20，不纳入周报、不据此调参）；需要新的独立估计时新建 sealed8。')
$report.Add('')
if ($reasons.Count -gt 0) {
    $report.Add('## 退步告警')
    $report.Add('')
    foreach ($x in $reasons) { $report.Add("- $x") }
    $report.Add('')
}
if ($failures.Count -gt 0) {
    $report.Add('## 运行失败')
    $report.Add('')
    foreach ($x in $failures) { $report.Add("- $x") }
    $report.Add('')
}
foreach ($row in $rows) {
    $c = $row.Case
    $report.Add("## $($c.Label)")
    $report.Add('')
    if ($row.Result) {
        $r = $row.Result
        $report.Add(("- 正例：top1 {0}/{1}（{2:N1}%）；top2 {3}/{4}（{5:N1}%）；MRR {6:N3}" -f $r.Top1, $r.Top1Total, $r.Top1Pct, $r.Top2, $r.Top2Total, $r.Top2Pct, $r.Mrr))
        $report.Add(("- 负例假召回：{0}/{1}；hard negative 假召回：{2}/{3}" -f $r.NegFalse, $r.NegTotal, $r.HardFalse, $r.HardTotal))
        $delta = $r.Top1 - $c.BaseTop1
        $sign = if ($delta -ge 0) { '+' } else { '' }
        $report.Add("- 对比基线（$($c.Note)）：top1 $sign$delta 题")
        if ($row.Prev) {
            $p = $row.Prev
            $report.Add(("- 上次（{0}）：top1 {1}/{2}，top2 {3}/{4}，MRR {5:N3}，难负例 {6}/{7}，简单负例 {8}/{9}" -f $p.time, $p.top1, $p.top1Total, $p.top2, $p.top2Total, [double]$p.mrr, $p.hardFalse, $p.hardTotal, $p.negFalse, $p.negTotal))
        } else {
            $report.Add('- 上次：无历史记录')
        }
        $report.Add("- 判定：$($row.Status)")
        if ($row.Reasons.Count -gt 0) { foreach ($x in $row.Reasons) { $report.Add("  - $x") } }
    } else {
        $report.Add('- 运行失败')
        foreach ($x in $row.Reasons) { $report.Add("  - $x") }
    }
    $report.Add('')
}

[IO.File]::WriteAllText($OutFile, ($report -join "`n"), (New-Object Text.UTF8Encoding($false)))

if (-not $NoHistory -and $failures.Count -eq 0) {
    $logsDir = Join-Path $mem 'logs'
    if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Force -Path $logsDir | Out-Null }
    foreach ($row in $rows) {
        if (-not $row.Result) { continue }
        $r = $row.Result
        $rec = [ordered]@{
            time      = $now.ToString('yyyy-MM-dd HH:mm:ss')
            set       = $row.Case.Key
            positive  = $r.Positive
            top1      = $r.Top1
            top1Total = $r.Top1Total
            top2      = $r.Top2
            top2Total = $r.Top2Total
            mrr       = $r.Mrr
            negFalse  = $r.NegFalse
            negTotal  = $r.NegTotal
            hardFalse = $r.HardFalse
            hardTotal = $r.HardTotal
            baseTop1  = $row.Case.BaseTop1
            status    = $row.Status
        }
        [IO.File]::AppendAllText($historyPath, (($rec | ConvertTo-Json -Compress) + "`n"), (New-Object Text.UTF8Encoding($false)))
    }
}

foreach ($row in $rows) {
    if ($row.Result) {
        $r = $row.Result
        Write-Output ("{0}: top1={1}/{2} top2={3}/{4} mrr={5:N3} neg={6}/{7} hard={8}/{9} status={10}" -f $row.Case.Key, $r.Top1, $r.Top1Total, $r.Top2, $r.Top2Total, $r.Mrr, $r.NegFalse, $r.NegTotal, $r.HardFalse, $r.HardTotal, $row.Status)
    } else {
        Write-Output ("{0}: FAIL" -f $row.Case.Key)
    }
}
Write-Output ("报告完成：{0}（状态 {1}）" -f $OutFile, $overall)
if ($overall -eq 'FAIL') { exit 1 }
exit 0
