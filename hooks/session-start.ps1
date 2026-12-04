param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$mem = $MemoryRoot
$parts = New-Object System.Collections.Generic.List[string]

$index = Join-Path $mem 'MEMORY.md'
if (Test-Path -LiteralPath $index) {
    $parts.Add("## 记忆索引`n" + (Get-Content -LiteralPath $index -Raw -Encoding UTF8))
} else {
    $parts.Add("## 记忆索引`n- MEMORY.md 不存在")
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
