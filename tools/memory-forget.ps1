param(
    [Parameter(Mandatory = $true)][string]$Name,
    [switch]$Purge,
    [switch]$DryRun,
    [switch]$NoBackup,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$excludeTop = @('sessions', 'backups', 'tools', 'archive', 'quarantine')

function Get-RelPath([string]$full) {
    return $full.Substring($mem.Length + 1)
}

function Get-MemoryFiles([bool]$includeIndex) {
    $files = Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = Get-RelPath $_.FullName
            $top = ($rel -split '\\')[0]
            if ($excludeTop -contains $top) { return $false }
            if (-not $includeIndex -and $_.Name -eq 'INDEX.md') { return $false }
            return $true
        }
    return $files
}

# ---- 定位目标节点 ----
$target = $null
if ($Name -match '[\\/]') {
    $candidate = if ([IO.Path]::IsPathRooted($Name)) { $Name } else { Join-Path $mem $Name }
    if (Test-Path -LiteralPath $candidate) { $target = Get-Item -LiteralPath $candidate }
} else {
    foreach ($f in (Get-MemoryFiles $false)) {
        $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^name:\s*(.+?)\s*$' -and $Matches[1].Trim() -eq $Name) { $target = $f; break }
    }
}
if (-not $target) { throw "找不到记忆节点：$Name" }

$rel = Get-RelPath $target.FullName
$reserved = @('MEMORY.md', 'HANDOFF.md', 'LAST_SESSION.md', 'SCHEMA.md', 'GOVERNANCE.md', 'HEALTH.md', 'TEST-QUESTIONS.md', 'LINT-REPORT.md', 'EVAL-REPORT.md')
if ($reserved -contains $target.Name -or $target.Name -eq 'INDEX.md') {
    throw "拒绝删除保留文件：$rel"
}
if (-not $target.FullName.StartsWith($mem.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw "目标不在记忆目录内：$($target.FullName)"
}

# ---- 收集引用 ----
$refFiles = New-Object System.Collections.Generic.List[object]
$indexRemovals = 0
$linkCount = 0
$files = Get-MemoryFiles $true
foreach ($f in $files) {
    if ($f.FullName -eq $target.FullName) { continue }
    $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    $links = [regex]::Matches($raw, '\[\[' + [regex]::Escape($Name) + '\]\]').Count
    $idx = [regex]::Matches($raw, '\]\([^)]*' + [regex]::Escape($target.Name) + '\)').Count
    if ($links -gt 0 -or $idx -gt 0) {
        $refFiles.Add([pscustomobject]@{ File = $f; Links = $links; IndexRefs = $idx })
        $linkCount += $links
        $indexRemovals += $idx
    }
}

$mode = if ($Purge) { 'purge' } else { 'archive' }
Write-Output "目标：$rel（name=$Name）"
Write-Output "模式：$mode$(if ($DryRun) { '（DryRun，不写入）' } else { '' })"
Write-Output "引用：链接 $linkCount 处，索引 $indexRemovals 处，涉及文件 $($refFiles.Count) 个"
foreach ($r in $refFiles) {
    Write-Output ("  - {0}（links={1}, index={2}）" -f (Get-RelPath $r.File.FullName), $r.Links, $r.IndexRefs)
}
if ($DryRun) { exit 0 }

if (-not $NoBackup) {
    & (Join-Path $mem 'tools\backup-memory.ps1') -Root $mem | Out-Null
}

$mutex = $null
$locked = $false
try { $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, 'Local\ClaudeMemoryWrite') } catch { }
if ($mutex) { try { $locked = $mutex.WaitOne(15000) } catch { $locked = $false } }

try {
    $archiveDir = Join-Path $mem 'archive'
    New-Item -ItemType Directory -Force -Path $archiveDir | Out-Null

    if ($Purge) {
        Remove-Item -LiteralPath $target.FullName -Force
        $done = '已删除'
    } else {
        $dest = Join-Path $archiveDir $rel
        $destDir = Split-Path -Parent $dest
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        if (Test-Path -LiteralPath $dest) {
            $dest = Join-Path $destDir ((Split-Path -Leaf $dest) -replace '\.md$', ('-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.md'))
        }
        $raw = [IO.File]::ReadAllText($target.FullName, [Text.Encoding]::UTF8)
        $note = "- 已归档：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')（原路径：$rel）`n"
        $raw = [regex]::Replace($raw, '(?s)^(---.*?---\r?\n)', ('$1' + $note), 1)
        [IO.File]::WriteAllText($dest, $raw, (New-Object Text.UTF8Encoding($false)))
        Remove-Item -LiteralPath $target.FullName -Force
        $done = '已归档'
        $archiveIndex = Join-Path $archiveDir 'INDEX.md'
        if (-not (Test-Path -LiteralPath $archiveIndex)) {
            [IO.File]::WriteAllText($archiveIndex, "# 归档记忆索引`n`n", (New-Object Text.UTF8Encoding($false)))
        }
        $line = "- [$(Get-Date -Format 'yyyy-MM-dd HH:mm')] $Name（$rel）`n"
        [IO.File]::AppendAllText($archiveIndex, $line, (New-Object Text.UTF8Encoding($false)))
    }

    $replacement = if ($Purge) { "[已删除:$Name]" } else { "$Name（已归档）" }
    foreach ($r in $refFiles) {
        $raw = [IO.File]::ReadAllText($r.File.FullName, [Text.Encoding]::UTF8)
        $raw = [regex]::Replace($raw, '\[\[' + [regex]::Escape($Name) + '\]\]', $replacement)
        if ($r.IndexRefs -gt 0) {
            $lines = $raw -split "`n"
            $kept = New-Object System.Collections.Generic.List[string]
            foreach ($l in $lines) {
                if ($l -match '\]\([^)]*' + [regex]::Escape($target.Name) + '\)') { continue }
                $kept.Add($l)
            }
            $raw = $kept -join "`n"
        }
        [IO.File]::WriteAllText($r.File.FullName, $raw, (New-Object Text.UTF8Encoding($false)))
    }

    $audit = Join-Path $archiveDir 'DELETIONS.md'
    if (-not (Test-Path -LiteralPath $audit)) {
        [IO.File]::WriteAllText($audit, "# 删除/归档审计`n`n", (New-Object Text.UTF8Encoding($false)))
    }
    $auditLine = "- $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | $mode | $Name | $rel | links=$linkCount | index=$indexRemovals`n"
    [IO.File]::AppendAllText($audit, $auditLine, (New-Object Text.UTF8Encoding($false)))

    Write-Output "完成：$done $rel；更新引用文件 $($refFiles.Count) 个；审计已写入 archive/DELETIONS.md"
} finally {
    if ($mutex) {
        if ($locked) { try { $mutex.ReleaseMutex() } catch { } }
        $mutex.Dispose()
    }
}
