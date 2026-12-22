param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Continue'
$mem = $Root
$report = New-Object System.Collections.Generic.List[string]
$errors = 0
$warnings = 0

function Add-Result([string]$level, [string]$msg) {
    $script:report.Add("[$level] $msg")
    if ($level -eq 'ERROR') { $script:errors++ }
    elseif ($level -eq 'WARN') { $script:warnings++ }
}

$excludeDirs = @('sessions', 'backups', 'tools', 'archive', 'quarantine')
$skipNames = @('MEMORY.md','HANDOFF.md','LAST_SESSION.md','SCHEMA.md','GOVERNANCE.md','HEALTH.md','TEST-QUESTIONS.md','LINT-REPORT.md','RETRIEVAL-REPORT.md','RETENTION-REPORT.md','SENSITIVE-REPORT.md','EVAL-REPORT.md')

$files = Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue | Where-Object {
    $rel = $_.FullName.Substring($mem.Length + 1)
    $top = ($rel -split '\\')[0]
    ($excludeDirs -notcontains $top) -and ($skipNames -notcontains $_.Name) -and ($_.Name -ne 'INDEX.md')
}

$names = @{}
$allLinks = New-Object System.Collections.Generic.List[object]

foreach ($f in $files) {
    $rel = $f.FullName.Substring($mem.Length + 1)
    $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)

    if ($raw.Length -gt 4096) {
        Add-Result 'WARN' "${rel}: 文件超过 4KB（$($raw.Length) 字符），建议拆分"
    }

    if ($raw -notmatch '(?s)^---\s*\r?\n(.*?)\r?\n---') {
        Add-Result 'ERROR' "${rel}: 缺少 frontmatter"
        continue
    }
    $fm = $Matches[1]

    $name = ''
    $desc = ''
    $type = ''
    if ($fm -match '(?m)^name:\s*(.+)$') { $name = $Matches[1].Trim() }
    if ($fm -match '(?m)^description:\s*(.+)$') { $desc = $Matches[1].Trim() }
    if ($fm -match '(?m)^\s+type:\s*(.+)$') { $type = $Matches[1].Trim() }

    if (-not $name) { Add-Result 'ERROR' "${rel}: frontmatter 缺少 name" }
    if (-not $desc) { Add-Result 'ERROR' "${rel}: frontmatter 缺少 description" }
    if (-not $type) { Add-Result 'ERROR' "${rel}: frontmatter 缺少 metadata.type" }

    if ($name) {
        if ($names.ContainsKey($name)) {
            Add-Result 'ERROR' "${rel}: name '$name' 与 $($names[$name]) 重复"
        } else {
            $names[$name] = $rel
        }
    }

    if ($raw -notmatch '日期[：:]') {
        Add-Result 'WARN' "${rel}: 正文缺少日期"
    }
    if ($raw -notmatch '归属[：:]') {
        Add-Result 'WARN' "${rel}: 正文缺少归属"
    }

    foreach ($m in [regex]::Matches($raw, '\[\[([^\]]+)\]\]')) {
        $allLinks.Add([pscustomobject]@{ File = $rel; Target = $m.Groups[1].Value.Trim() })
    }
}

foreach ($l in $allLinks) {
    if (-not $names.ContainsKey($l.Target)) {
        Add-Result 'WARN' "$($l.File): 链接 [[$($l.Target)]] 找不到对应 name"
    }
}

$indexPath = Join-Path $mem 'MEMORY.md'
if (Test-Path -LiteralPath $indexPath) {
    $indexLines = Get-Content -LiteralPath $indexPath -Encoding UTF8
    if ($indexLines.Count -gt 50) {
        Add-Result 'WARN' "MEMORY.md 行数 $($indexLines.Count) 超过 50，建议分层"
    }
    foreach ($line in $indexLines) {
        foreach ($m in [regex]::Matches($line, '\]\(([^)]+\.md)\)')) {
            $target = $m.Groups[1].Value
            $full = Join-Path $mem $target
            if (-not (Test-Path -LiteralPath $full)) {
                Add-Result 'ERROR' "MEMORY.md: 指向不存在的文件 $target"
            }
        }
    }
} else {
    Add-Result 'ERROR' 'MEMORY.md 不存在'
}

# HEALTH.md 与 sessions/INDEX.md 最后一条归档时间保持一致
$healthPath = Join-Path $mem 'HEALTH.md'
$sessionsIndexPath = Join-Path $mem 'sessions\INDEX.md'
if (Test-Path -LiteralPath $sessionsIndexPath) {
    $indexLines = Get-Content -LiteralPath $sessionsIndexPath -Encoding UTF8
    $lastIndexLine = $indexLines | Where-Object { $_ -match '^-\s*\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}' } | Select-Object -Last 1
    if ($lastIndexLine) {
        if (Test-Path -LiteralPath $healthPath) {
            $healthText = [IO.File]::ReadAllText($healthPath, [Text.Encoding]::UTF8)
            if ($healthText -match '上次归档：(\d{4}-\d{2}-\d{2} \d{2}:\d{2})') {
                $healthStamp = $Matches[1]
                if ($lastIndexLine -match '^-\s*\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2})') {
                    $indexStamp = $Matches[1]
                    if ($healthStamp -ne $indexStamp) {
                        Add-Result 'WARN' "HEALTH.md 上次归档 $healthStamp 与 sessions/INDEX.md 最后一条 $indexStamp 不一致"
                    }
                }
            }
        } else {
            Add-Result 'WARN' 'HEALTH.md 不存在，但 sessions/INDEX.md 有归档记录'
        }
    }
}

$reportPath = Join-Path $mem 'LINT-REPORT.md'
$header = @(
    '# 记忆 Lint 报告',
    '',
    "- 时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')",
    "- 记忆节点数：$($files.Count)",
    "- 错误：$errors",
    "- 警告：$warnings",
    ''
)
[IO.File]::WriteAllText($reportPath, (($header + $report) -join "`n"), (New-Object Text.UTF8Encoding($false)))

Write-Output "Lint 完成：节点 $($files.Count)，错误 $errors，警告 $warnings"
Write-Output "报告：$reportPath"
Write-Output "LINT nodes=$($files.Count) errors=$errors warnings=$warnings"
if ($errors -gt 0) {
    $report | Where-Object { $_ -like 'ERROR*' } | ForEach-Object { Write-Output $_ }
}
if ($warnings -gt 0) {
    $report | Where-Object { $_ -like 'WARN*' } | Select-Object -First 10 | ForEach-Object { Write-Output $_ }
}
