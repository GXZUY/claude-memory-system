param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory')
)

# PostToolUse hook (Read): append an anonymized "memory node was actually read" event.
# Used by memory-hebbian.ps1 as the primary co-activation signal (instead of retrieval-only overlap).
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$raw = ''
try {
    $stdin = [Console]::OpenStandardInput()
    $sr = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)), $true)
    $raw = $sr.ReadToEnd()
    $sr.Dispose()
} catch { }
if (-not $raw) { exit 0 }

$hook = $null
try { $hook = $raw | ConvertFrom-Json } catch { exit 0 }
if (-not $hook) { exit 0 }
if ([string]$hook.tool_name -ne 'Read') { exit 0 }

$fp = ''
try { $fp = [string]$hook.tool_input.file_path } catch { }
if (-not $fp) { exit 0 }

# 私人模式：不记录任何读取事件
if (Test-Path -LiteralPath (Join-Path $MemoryRoot '.private-mode')) { exit 0 }

$full = ''
try { $full = [IO.Path]::GetFullPath($fp) } catch { exit 0 }
$root = [IO.Path]::GetFullPath($MemoryRoot).TrimEnd('\') + '\'
if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { exit 0 }
if ([IO.Path]::GetExtension($full).ToLowerInvariant() -ne '.md') { exit 0 }

$rel = $full.Substring($root.Length)
$parts = $rel -split '\\'
if ($parts.Count -lt 2) { exit 0 }
$domains = @('projects', 'environment', 'preferences', 'reference', 'runbooks')
if ($domains -notcontains $parts[0]) { exit 0 }
if ($parts[-1] -ieq 'INDEX.md') { exit 0 }

$name = $parts[-1]
try {
    $text = [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8)
    if ($text -match '(?m)^name:\s*(.+?)\s*$') { $name = $Matches[1].Trim() }
} catch { }

$session = ''
foreach ($prop in @('session_id', 'sessionId', 'session')) {
    if ($hook.PSObject.Properties.Name -contains $prop -and $hook.$prop) { $session = [string]$hook.$prop; break }
}

$logDir = Join-Path $MemoryRoot 'logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logPath = Join-Path $logDir ("read-{0}.jsonl" -f (Get-Date).ToString('yyyy-MM-dd'))
$entry = [ordered]@{
    time    = (Get-Date).ToString('s')
    session = if ($session.Length -gt 80) { $session.Substring(0, 80) } else { $session }
    name    = $name
    path    = $rel
} | ConvertTo-Json -Compress
try { [IO.File]::AppendAllText($logPath, $entry + "`n", (New-Object Text.UTF8Encoding($false))) } catch { }
exit 0