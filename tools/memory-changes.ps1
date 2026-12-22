param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [string]$SessionId = ''
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$logsDir = Join-Path $mem 'logs'
New-Item -ItemType Directory -Force -Path $logsDir | Out-Null
$manifestPath = Join-Path $logsDir 'memory-manifest.json'

$excludeDirs = @('sessions', 'backups', 'tools', 'archive', 'logs', 'quarantine')
$skipNames = @('MEMORY.md', 'HANDOFF.md', 'LAST_SESSION.md', 'SCHEMA.md', 'GOVERNANCE.md', 'HEALTH.md', 'TEST-QUESTIONS.md', 'LINT-REPORT.md', 'RETRIEVAL-REPORT.md', 'RETENTION-REPORT.md', 'SENSITIVE-REPORT.md', 'EVAL-REPORT.md')

# 当前节点哈希（内容哈希，不用 mtime 判断）
$current = @{}
foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
    $rel = $f.FullName.Substring($mem.Length + 1)
    $top = ($rel -split '\\')[0]
    if ($excludeDirs -contains $top) { continue }
    if ($skipNames -contains $f.Name -or $f.Name -eq 'INDEX.md') { continue }
    $hash = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
    $current[$rel] = [ordered]@{
        hash = $hash
        length = $f.Length
        mtimeUtc = $f.LastWriteTimeUtc.ToString('o')
    }
}

# 读取旧清单；没有则建立基线
$previous = @{}
$baseline = $false
if (Test-Path -LiteralPath $manifestPath) {
    try {
        $raw = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $raw.PSObject.Properties) { $previous[$p.Name] = $p.Value }
    } catch { $previous = @{} }
} else {
    $baseline = $true
}

$added = @()
$modified = @()
$deleted = @()
if (-not $baseline -and $previous.Count -gt 0) {
    foreach ($k in @($current.Keys)) {
        if (-not $previous.ContainsKey($k)) { $added += $k }
        elseif ([string]$previous[$k].hash -ne [string]$current[$k].hash) { $modified += $k }
    }
    foreach ($k in @($previous.Keys)) {
        if (-not $current.ContainsKey($k)) { $deleted += $k }
    }
}

# 原子写回新清单
$manifestJson = $current | ConvertTo-Json -Depth 5
$tmp = "$manifestPath.tmp"
[IO.File]::WriteAllText($tmp, $manifestJson, (New-Object Text.UTF8Encoding($false)))
Move-Item -LiteralPath $tmp -Destination $manifestPath -Force

$stamp = Get-Date
$entry = [ordered]@{
    time      = $stamp.ToString('s')
    sessionId = $SessionId
    baseline  = $baseline
    added     = @($added)
    modified  = @($modified)
    deleted   = @($deleted)
} | ConvertTo-Json -Compress -Depth 5
$logFile = Join-Path $logsDir ("memory-changes-{0}.jsonl" -f $stamp.ToString('yyyy-MM-dd'))
if ($baseline -or $added.Count -gt 0 -or $modified.Count -gt 0 -or $deleted.Count -gt 0) {
    [IO.File]::AppendAllText($logFile, $entry + "`n", (New-Object Text.UTF8Encoding($false)))
}

if ($baseline) {
    Write-Output "变更审计：已建立基线，节点 $($current.Count) 个。"
} else {
    Write-Output "变更审计：新增 $($added.Count)，修改 $($modified.Count)，删除 $($deleted.Count)。"
    if ($added.Count -gt 0) { Write-Output ("  新增：" + ($added -join ', ')) }
    if ($modified.Count -gt 0) { Write-Output ("  修改：" + ($modified -join ', ')) }
    if ($deleted.Count -gt 0) { Write-Output ("  删除：" + ($deleted -join ', ')) }
}
