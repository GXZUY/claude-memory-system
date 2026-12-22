param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory'),
    [string]$ProjectsRoot = (Join-Path $env:USERPROFILE '.claude\projects'),
    [int]$MinAgeMinutes = 15,
    [int]$MaxAgeHours = 48,
    [int]$MaxFiles = 1,
    [int]$MaxSizeMB = 30,
    [switch]$DryRun
)

# SessionStart 兜底：当前项目的旧 transcript 若没有对应 sessions 归档，补跑一次 SessionEnd。
# 只处理当前项目、只补 1 个、跳过 15 分钟内的活跃会话与 subagent transcript。
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$hook = $null
try {
    $stdin = [Console]::OpenStandardInput()
    $sr = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)), $true)
    $raw = $sr.ReadToEnd()
    $sr.Dispose()
    if ($raw) { $hook = $raw | ConvertFrom-Json }
} catch { }

$mem = $MemoryRoot
if (Test-Path -LiteralPath (Join-Path $mem '.private-mode')) { exit 0 }
$sessionsDir = Join-Path $mem 'sessions'
if (-not (Test-Path -LiteralPath $sessionsDir)) { exit 0 }

$currentId = ''
$projectDir = ''
if ($hook) {
    if ($hook.session_id) { $currentId = [string]$hook.session_id }
    if ($hook.transcript_path) {
        $projectDir = Split-Path -Parent ([string]$hook.transcript_path)
    }
    if (-not $projectDir -and $hook.cwd) {
        $slug = ([string]$hook.cwd) -replace '[^A-Za-z0-9]', '-'
        $projectDir = Join-Path $ProjectsRoot $slug
    }
}
if (-not $projectDir) {
    $slug = ((Get-Location).Path) -replace '[^A-Za-z0-9]', '-'
    $projectDir = Join-Path $ProjectsRoot $slug
}
if (-not $projectDir -or -not (Test-Path -LiteralPath $projectDir)) { exit 0 }

$archived = @(Get-ChildItem -LiteralPath $sessionsDir -Filter '*.md' -File | Where-Object { $_.Name -ne 'INDEX.md' } | ForEach-Object { $_.Name })
$cutoff = (Get-Date).AddMinutes(-$MinAgeMinutes)
$candidates = @()
foreach ($f in (Get-ChildItem -LiteralPath $projectDir -Filter '*.jsonl' -File | Sort-Object LastWriteTime -Descending)) {
    $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
    if (-not $id -or $id -eq $currentId) { continue }
    if ($id -like 'agent-*') { continue }
    if ($f.LastWriteTime -gt $cutoff) { continue }
    if ($f.LastWriteTime -lt (Get-Date).AddHours(-$MaxAgeHours)) { continue }
    if ($f.Length -le 0) { continue }
    if ($f.Length -gt ($MaxSizeMB * 1MB)) { continue }
    $head = @(Get-Content -LiteralPath $f.FullName -Encoding UTF8 -TotalCount 30 -ErrorAction SilentlyContinue)
    if (($head -join "`n") -match '"entrypoint"\s*:\s*"sdk-cli"') { continue }
    $short = $id.Substring(0, [Math]::Min(8, $id.Length))
    $found = $false
    foreach ($a in $archived) { if ($a -like "*_$short.md") { $found = $true; break } }
    if (-not $found) { $candidates += $f }
}
if ($candidates.Count -eq 0) { exit 0 }

$take = @($candidates | Select-Object -First ([Math]::Max(1, $MaxFiles)))
$logDir = Join-Path $mem 'logs'
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
$logPath = Join-Path $logDir 'archive-sweep.log'
foreach ($f in $take) {
    $id = [IO.Path]::GetFileNameWithoutExtension($f.Name)
    if ($DryRun) {
        [IO.File]::AppendAllText($logPath, ("{0} DRYRUN {1}`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $f.FullName), (New-Object Text.UTF8Encoding($false)))
        continue
    }
    try {
        & (Join-Path $PSScriptRoot 'session-end.ps1') -TranscriptPath $f.FullName -SessionId $id -MemoryRoot $mem -SkipMaintenance | Out-Null
        [IO.File]::AppendAllText($logPath, ("{0} ARCHIVED {1}`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $f.FullName), (New-Object Text.UTF8Encoding($false)))
    } catch {
        [IO.File]::AppendAllText($logPath, ("{0} FAIL {1} :: {2}`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $f.FullName, $_.Exception.Message), (New-Object Text.UTF8Encoding($false)))
    }
}
exit 0