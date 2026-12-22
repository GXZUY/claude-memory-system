param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [switch]$IncludeQuarantine
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$excludeDirs = @('sessions', 'backups', 'tools', 'archive', 'logs')
$patterns = @(
    @{ Name = 'API Key (sk-)'; Regex = 'sk-[A-Za-z0-9]{16,}' },
    @{ Name = 'AWS Access Key'; Regex = 'AKIA[0-9A-Z]{16}' },
    @{ Name = 'Private Key'; Regex = '-----BEGIN [A-Z ]*PRIVATE KEY-----' },
    @{ Name = 'Password/Token 赋值'; Regex = '(?i)(password|passwd|pwd|api[_-]?key|auth[_-]?token|access[_-]?token|secret)\s*[:=]\s*\S+' },
    @{ Name = '疑似身份证号'; Regex = '(?<![0-9])\d{17}[\dXx](?![0-9])' }
)

$findings = New-Object System.Collections.Generic.List[object]
foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
    $rel = $f.FullName.Substring($mem.Length + 1)
    $top = ($rel -split '\\')[0]
    if ($excludeDirs -contains $top) { continue }
    if ($top -eq 'quarantine' -and -not $IncludeQuarantine) { continue }
    if ($f.Name -in @('LINT-REPORT.md', 'RETRIEVAL-REPORT.md', 'RETENTION-REPORT.md', 'SENSITIVE-REPORT.md', 'EVAL-REPORT.md')) { continue }
    $lines = Get-Content -LiteralPath $f.FullName -Encoding UTF8 -ErrorAction SilentlyContinue
    for ($i = 0; $i -lt $lines.Count; $i++) {
        foreach ($p in $patterns) {
            $m = [regex]::Match($lines[$i], $p.Regex)
            if (-not $m.Success) { continue }
            $sample = $m.Value
            if ($p.Name -eq 'API Key (sk-)') { $sample = 'sk-***' }
            elseif ($p.Name -eq 'AWS Access Key') { $sample = 'AKIA***' }
            elseif ($p.Name -eq 'Private Key') { $sample = $sample }
            else { $sample = ([regex]::Match($sample, '(?i)^(password|passwd|pwd|api[_-]?key|auth[_-]?token|access[_-]?token|secret)\s*[:=]').Value + ' ***') }
            $findings.Add([pscustomobject]@{ File = $rel; Line = $i + 1; Type = $p.Name; Sample = $sample })
        }
    }
}

$report = New-Object System.Collections.Generic.List[string]
$report.Add('# 敏感信息扫描报告')
$report.Add('')
$report.Add("- 时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')")
$report.Add("- 范围：$mem（含 quarantine=$([bool]$IncludeQuarantine)）")
$report.Add("- 发现：$($findings.Count) 处")
$report.Add('')
if ($findings.Count -eq 0) {
    $report.Add('- 未发现匹配项')
} else {
    $report.Add('| 文件 | 行 | 类型 | 脱敏样例 |')
    $report.Add('|---|---|---|---|')
    foreach ($x in $findings) { $report.Add("| $($x.File) | $($x.Line) | $($x.Type) | $($x.Sample) |") }
    $report.Add('')
    $report.Add('注意：本报告只告警，不自动修改或删除；请人工确认后处理。')
}
$reportPath = Join-Path $mem 'SENSITIVE-REPORT.md'
[IO.File]::WriteAllText($reportPath, ($report -join "`n"), (New-Object Text.UTF8Encoding($false)))
Write-Output "敏感扫描完成：发现 $($findings.Count) 处；报告：$reportPath"
if ($findings.Count -gt 0) { $findings | Select-Object File, Line, Type | Format-Table -AutoSize | Out-String -Width 160 }
