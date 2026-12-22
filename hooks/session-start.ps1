param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$mem = $MemoryRoot
$parts = New-Object System.Collections.Generic.List[string]

# Claude Code 在启动、恢复、清空和自动/手动压缩后都会触发 SessionStart。
# 读取 stdin 以识别 source=compact，在压缩后补一个轻量交接锚点。
$hookInput = $null
try {
    $stdin = [Console]::OpenStandardInput()
        $sr = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)), $true)
        $rawInput = $sr.ReadToEnd()
        $sr.Dispose()
    if ($rawInput) {
        $hookInput = $rawInput | ConvertFrom-Json
    }
} catch { }
$isCompact = $hookInput -and ([string]$hookInput.source -eq 'compact')

function Get-HandoffCompactAnchor([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') { $start = $i; break }
    }
    if ($start -lt 0) { return '' }
    $end = $lines.Count
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') { $end = $i; break }
    }
    $section = @($lines[$start..($end - 1)])
    if ($section.Count -gt 30) {
        $section = @($section[0..29]) + '…（截断，读 HANDOFF.md 看全文）'
    }
    $text = ($section -join "`n").Trim()
    if ($text.Length -gt 2500) {
        $text = $text.Substring(0, 2500) + "`n…（截断，读 HANDOFF.md 看全文）"
    }
    return $text
}

# 2026-12-21：auto memory 已开启且目录指向本记忆根时，MEMORY.md 由 Claude Code 原生自动注入，钩子不再重复注入。
$embedIndex = $true
try {
    $settingsPath = Join-Path (Join-Path $env:USERPROFILE '.claude') 'settings.json'
    if (Test-Path -LiteralPath $settingsPath) {
        $settingsObj = [IO.File]::ReadAllText($settingsPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($settingsObj.autoMemoryEnabled -eq $true -and $settingsObj.autoMemoryDirectory) {
            $amDir = ([string]$settingsObj.autoMemoryDirectory).Replace('~', $env:USERPROFILE).Replace('/', '\')
            $amFull = [IO.Path]::GetFullPath($amDir).TrimEnd('\')
            $memFull = [IO.Path]::GetFullPath($mem).TrimEnd('\')
            if ($amFull.Equals($memFull, [StringComparison]::OrdinalIgnoreCase)) { $embedIndex = $false }
        }
    }
} catch { }

$index = Join-Path $mem 'MEMORY.md'
if (-not (Test-Path -LiteralPath $index)) {
    $parts.Add("## 记忆索引`n- MEMORY.md 不存在")
} elseif ($embedIndex) {
    $parts.Add("## 记忆索引`n" + (Get-Content -LiteralPath $index -Raw -Encoding UTF8))
} else {
    $parts.Add("## 记忆索引`n- `MEMORY.md` 已由 Claude Code auto memory 自动注入（autoMemoryEnabled=true），此处不重复。")
}

$files = New-Object System.Collections.Generic.List[string]

$handoff = Join-Path $mem 'HANDOFF.md'
if (Test-Path -LiteralPath $handoff) {
    $t = (Get-Item -LiteralPath $handoff).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    $owner = ''
    $line = Get-Content -LiteralPath $handoff -Encoding UTF8 -TotalCount 20 | Where-Object { $_ -match '^\s*-\s*归属：' } | Select-Object -First 1
    if ($line) { $owner = ($line -replace '^\s*-\s*归属：', '').Trim() }
    if ($owner) {
        $files.Add("- HANDOFF.md：存在，最后更新 $t，归属：$owner（正文按需读取）")
    } else {
        $files.Add("- HANDOFF.md：存在，最后更新 $t（正文按需读取）")
    }
} else {
    $files.Add("- HANDOFF.md：不存在")
}

if ($isCompact) {
    $anchor = Get-HandoffCompactAnchor $handoff
    $compactParts = New-Object System.Collections.Generic.List[string]
    $compactParts.Add("## 压缩后记忆锚点（SessionStart source=compact）")
    $compactParts.Add("- 本次上下文由自动/手动压缩恢复；摘要可能丢失细节，不要只凭摘要断言。")
    if (Test-Path -LiteralPath $handoff) {
        $handoffTime = (Get-Item -LiteralPath $handoff).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
        $compactParts.Add("- HANDOFF 最后更新：$handoffTime；若明显早于当前工作，先核对再使用。")
    }
    if ($hookInput.transcript_path) {
        $compactParts.Add("- 压缩前完整记录：$([string]$hookInput.transcript_path)（仅在需要旧细节时读取）。")
    }
    $compactParts.Add("- 以下是 HANDOFF 当前活跃项目段；完整正文按需读取 HANDOFF.md，并回到实际文件/命令验证。")
    if ($anchor) {
        $compactParts.Add("")
        $compactParts.Add($anchor)
    }
    $parts.Add($compactParts -join "`n")
} else {
    # 非压缩启动：注入 HANDOFF 第一节（活跃状态，≤30 行 / 2500 字符），避免整读 HANDOFF。
    $active = Get-HandoffCompactAnchor $handoff
    if ($active) {
        $parts.Add("## HANDOFF 当前活跃段（首节，正文按需读取）`n" + $active)
    }
}

$last = Join-Path $mem 'LAST_SESSION.md'
if (Test-Path -LiteralPath $last) {
    $t = (Get-Item -LiteralPath $last).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    $topic = ''
    $line = Get-Content -LiteralPath $last -Encoding UTF8 -TotalCount 12 | Where-Object { $_ -match '^\s*-\s*主题：' } | Select-Object -First 1
    if ($line) { $topic = ($line -replace '^\s*-\s*主题：', '').Trim() }
    if ($topic) {
        $files.Add("- LAST_SESSION.md：存在，最后更新 $t，主题：$topic（正文按需读取）")
    } else {
        $files.Add("- LAST_SESSION.md：存在，最后更新 $t（正文按需读取）")
    }
} else {
    $files.Add("- LAST_SESSION.md：不存在")
}

$health = Join-Path $mem 'HEALTH.md'
if (Test-Path -LiteralPath $health) {
    $t = (Get-Item -LiteralPath $health).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    $lastArchive = ''
    $line = Get-Content -LiteralPath $health -Encoding UTF8 -TotalCount 8 | Where-Object { $_ -match '^\s*-\s*上次归档：' } | Select-Object -First 1
    if ($line) { $lastArchive = ($line -replace '^\s*-\s*上次归档：', '').Trim() }
    if ($lastArchive) {
        $files.Add("- HEALTH.md：存在，上次归档 $lastArchive（文件更新 $t）")
    } else {
        $files.Add("- HEALTH.md：存在，最后更新 $t")
    }
} else {
    $files.Add("- HEALTH.md：不存在")
}

$lintReport = Join-Path $mem 'LINT-REPORT.md'
if (Test-Path -LiteralPath $lintReport) {
    $lt = (Get-Item -LiteralPath $lintReport).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    $lw = ''
    $lwLine = Get-Content -LiteralPath $lintReport -Encoding UTF8 -TotalCount 8 | Where-Object { $_ -match '^\s*-\s*警告：' } | Select-Object -First 1
    if ($lwLine) { $lw = ($lwLine -replace '^\s*-\s*警告：', '').Trim() }
    $files.Add("- LINT-REPORT.md：最后生成 $lt，警告 $lw（有错误/新警告须在回复里先向用户说明）")
}

$evalReport = Join-Path $mem 'EVAL-REPORT.md'
if (Test-Path -LiteralPath $evalReport) {
    $et = (Get-Item -LiteralPath $evalReport).LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    $es = ''
    $esLine = Get-Content -LiteralPath $evalReport -Encoding UTF8 -TotalCount 8 | Where-Object { $_ -match '^\s*-\s*状态：' } | Select-Object -First 1
    if ($esLine) { $es = ($esLine -replace '^\s*-\s*状态：', '').Trim() }
    $files.Add("- EVAL-REPORT.md：最后生成 $et，状态 $es（REGRESSION/FAIL 须在回复里先向用户说明）")
}

$parts.Add("## 交接文件状态`n" + ($files -join "`n"))

$privateFlag = Join-Path $mem '.private-mode'
if (Test-Path -LiteralPath $privateFlag) {
    $parts.Add("## 私人模式`n- 已开启：本次会话结束时只归档元数据，不保存对话内容；敏感主题会在归档中被隐藏。")
    $topicFile = Join-Path $mem 'private-topics.json'
    if (Test-Path -LiteralPath $topicFile) {
        try {
            $topics = @((Get-Content -LiteralPath $topicFile -Raw -Encoding UTF8 | ConvertFrom-Json) | ForEach-Object { [string]$_ } | Where-Object { $_ })
            if ($topics.Count -gt 0) { $parts.Add("- 敏感主题：" + ($topics -join '、')) }
        } catch { }
    }
}
$parts.Add("## 读取规则`n- 只有当前任务与索引中的主题/归属相关时，才读取对应记忆、HANDOFF 或 LAST_SESSION 的正文。`n- 不要仅凭提示假设旧状态仍然有效；重要细节回到实际文件或命令验证。")

$ctx = "[MEMORY-HOOK v1]`n`n" + ($parts -join "`n`n---`n`n")

$obj = [ordered]@{
    hookSpecificOutput = [ordered]@{
        hookEventName    = 'SessionStart'
        additionalContext = $ctx
    }
}

[Console]::Out.Write(($obj | ConvertTo-Json -Depth 6 -Compress))
