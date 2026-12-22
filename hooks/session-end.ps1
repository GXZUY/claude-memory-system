param(
    [string]$TranscriptPath = '',
    [string]$SessionId = '',
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory'),
    [switch]$SkipMaintenance
)

$ErrorActionPreference = 'SilentlyContinue'

function Redact-Text([string]$s) {
    if (-not $s) { return '' }
    $s = [regex]::Replace($s, 'sk-[A-Za-z0-9]{16,}', 'sk-***')
    $s = [regex]::Replace($s, '(?i)Bearer\s+[A-Za-z0-9._\-]{8,}', 'Bearer ***')
    $s = [regex]::Replace($s, '(?i)(password|passwd|pwd)\s*[:=]\s*\S+', '$1=***')
    $s = [regex]::Replace($s, '(?i)(api[_-]?key|auth[_-]?token|access[_-]?token)\s*[:=]\s*[^\s,;]+', '$1=***')
    $s = [regex]::Replace($s, 'LTAI[A-Za-z0-9]{8,}', 'LTAI***')
    $s = [regex]::Replace($s, '(?i)(accessKeyId\s*(?:"|\\")?\s*:\s*(?:"|\\")?)[^"\\\s]+', '$1***')
    $s = [regex]::Replace($s, '(?i)(accessKeySecret\s*(?:"|\\")?\s*:\s*(?:"|\\")?)[^"\\\s]+', '$1***')
    return $s
}

function Apply-Topics([string]$s, [string[]]$topics) {
    if (-not $s) { return '' }
    foreach ($t in $topics) {
        if ($t) { $s = $s.Replace([string]$t, '[已隐藏]') }
    }
    return $s
}

function Invoke-Maintenance([string]$memRoot, [bool]$skip, [string]$sessionId) {
    $result = [ordered]@{ backup = 'skipped'; lint = 'skipped'; report = 'skipped'; hebbian = 'skipped'; retention = 'skipped'; changes = 'skipped'; sensitive = 'skipped'; eval = 'skipped'; latestBackup = '' }
    if ($skip) { return $result }
    $tools = Join-Path $memRoot 'tools'
    if (-not (Test-Path -LiteralPath $tools)) { return $result }

    $backupDir = Join-Path $memRoot 'backups'
    $latest = Get-ChildItem -LiteralPath $backupDir -Filter 'memory-*.zip' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($latest) { $result.latestBackup = $latest.Name }
    if (-not $latest -or $latest.LastWriteTime -lt (Get-Date).AddHours(-24)) {
        try {
            & (Join-Path $tools 'backup-memory.ps1') -Root $memRoot | Out-Null
            $result.backup = 'ok'
            $latest = Get-ChildItem -LiteralPath $backupDir -Filter 'memory-*.zip' -File -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($latest) { $result.latestBackup = $latest.Name }
        } catch { $result.backup = 'fail' }
    }

    $lintReport = Join-Path $memRoot 'LINT-REPORT.md'
    $lintOld = (-not (Test-Path -LiteralPath $lintReport)) -or
        ((Get-Item -LiteralPath $lintReport).LastWriteTime -lt (Get-Date).AddDays(-7))
    if ($lintOld) {
        try {
            & (Join-Path $tools 'memory-lint.ps1') -Root $memRoot | Out-Null
            $result.lint = 'ok'
        } catch { $result.lint = 'fail' }
    }

    $logsDir = Join-Path $memRoot 'logs'
    $hasLogs = (Test-Path -LiteralPath $logsDir) -and
        (@(Get-ChildItem -LiteralPath $logsDir -Filter 'retrieval-*.jsonl' -File -ErrorAction SilentlyContinue).Count -gt 0)
    $reportFile = Join-Path $memRoot 'RETRIEVAL-REPORT.md'
    $reportOld = (-not (Test-Path -LiteralPath $reportFile)) -or
        ((Get-Item -LiteralPath $reportFile).LastWriteTime -lt (Get-Date).AddDays(-7))
    if ($hasLogs -and $reportOld) {
        try {
            & (Join-Path $tools 'memory-retrieval-report.ps1') -Root $memRoot | Out-Null
            $result.report = 'ok'
        } catch { $result.report = 'fail' }
    }

    $learnedFile = Join-Path $memRoot 'synapses-learned.json'
    $learnedOld = (-not (Test-Path -LiteralPath $learnedFile)) -or
        ((Get-Item -LiteralPath $learnedFile).LastWriteTime -lt (Get-Date).AddDays(-7))
    if ($hasLogs -and $learnedOld) {
        try {
            & (Join-Path $tools 'memory-hebbian.ps1') -Root $memRoot | Out-Null
            $result.hebbian = 'ok'
        } catch { $result.hebbian = 'fail' }
    }

    $retentionFile = Join-Path $memRoot 'RETENTION-REPORT.md'
    $retentionOld = (-not (Test-Path -LiteralPath $retentionFile)) -or
        ((Get-Item -LiteralPath $retentionFile).LastWriteTime -lt (Get-Date).AddDays(-7))
    $autoArchive = Test-Path -LiteralPath (Join-Path $memRoot '.auto-archive')
    if ($retentionOld -or $autoArchive) {
        try {
            if ($autoArchive) {
                & (Join-Path $tools 'memory-retention.ps1') -Root $memRoot -Apply | Out-Null
                $result.retention = 'auto'
            } else {
                & (Join-Path $tools 'memory-retention.ps1') -Root $memRoot | Out-Null
                $result.retention = 'ok'
            }
        } catch { $result.retention = 'fail' }
    }

    try {
        & (Join-Path $tools 'memory-changes.ps1') -Root $memRoot -SessionId $sessionId | Out-Null
        $result.changes = 'ok'
    } catch { $result.changes = 'fail' }

    $sensitiveFile = Join-Path $memRoot 'SENSITIVE-REPORT.md'
    $sensitiveOld = (-not (Test-Path -LiteralPath $sensitiveFile)) -or
        ((Get-Item -LiteralPath $sensitiveFile).LastWriteTime -lt (Get-Date).AddDays(-7))
    if ($sensitiveOld) {
        try {
            & (Join-Path $tools 'memory-scan-sensitive.ps1') -Root $memRoot -IncludeQuarantine | Out-Null
            $result.sensitive = 'ok'
        } catch { $result.sensitive = 'fail' }
    }

    $evalReport = Join-Path $memRoot 'EVAL-REPORT.md'
    $evalOld = (-not (Test-Path -LiteralPath $evalReport)) -or
        ((Get-Item -LiteralPath $evalReport).LastWriteTime -lt (Get-Date).AddDays(-7))
    if ($evalOld) {
        try {
            & (Join-Path $tools 'memory-eval-report.ps1') -Root $memRoot | Out-Null
            $result.eval = 'ok'
        } catch { $result.eval = 'fail' }
    }

    return $result
}

try {
    $raw = [Console]::In.ReadToEnd()
    $inputObj = $null
    if ($raw) {
        try { $inputObj = $raw | ConvertFrom-Json } catch { }
    }

    if (-not $TranscriptPath -and $inputObj) {
        if ($inputObj.transcript_path) { $TranscriptPath = [string]$inputObj.transcript_path }
        elseif ($inputObj.transcriptPath) { $TranscriptPath = [string]$inputObj.transcriptPath }
    }
    if (-not $SessionId -and $inputObj) {
        if ($inputObj.session_id) { $SessionId = [string]$inputObj.session_id }
        elseif ($inputObj.sessionId) { $SessionId = [string]$inputObj.sessionId }
    }

    if (-not $TranscriptPath) {
        $candidate = Get-ChildItem (Join-Path $env:USERPROFILE '.claude\projects') -Recurse -Filter '*.jsonl' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($candidate) { $TranscriptPath = $candidate.FullName }
    }
    if (-not $TranscriptPath -or -not (Test-Path -LiteralPath $TranscriptPath)) { exit 0 }
    if (-not $SessionId) { $SessionId = [IO.Path]::GetFileNameWithoutExtension($TranscriptPath) }

    $mem = $MemoryRoot
    $private = Test-Path -LiteralPath (Join-Path $mem '.private-mode')
    $topics = @()
    $topicFile = Join-Path $mem 'private-topics.json'
    if (Test-Path -LiteralPath $topicFile) {
        try { $topics = @((Get-Content -LiteralPath $topicFile -Raw -Encoding UTF8 | ConvertFrom-Json)) } catch { $topics = @() }
    }

    $messages = New-Object System.Collections.Generic.List[object]
    $models = New-Object System.Collections.Generic.HashSet[string]
    $tokIn = 0
    $tokOut = 0
    $firstUser = ''
    $firstAnyUser = ''
    $cwd = ''

    function Add-Message([string]$role, [string]$text, [string]$time) {
        if (-not $text) { return }
        $text = Redact-Text $text
        $text = Apply-Topics $text $topics
        $script:messages.Add([pscustomobject]@{ Role = $role; Text = $text; Time = $time })
    }

    $fs = [IO.File]::Open($TranscriptPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    $reader = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
    try {
        while (($line = $reader.ReadLine()) -ne $null) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            try { $o = $line | ConvertFrom-Json } catch { continue }
            if ($o.isSidechain) { continue }
            if ($o.isCompactSummary) { continue }
            if ($o.type -ne 'user' -and $o.type -ne 'assistant') { continue }
            if (-not $cwd -and $o.cwd) { $cwd = [string]$o.cwd }
            if ($o.message.model) { [void]$models.Add([string]$o.message.model) }
            if ($o.message.usage) {
                try {
                    $tokIn += [int]$o.message.usage.input_tokens
                    $tokOut += [int]$o.message.usage.output_tokens
                } catch { }
            }

            $role = [string]$o.type
            $time = [string]$o.timestamp
            $content = $o.message.content
            if ($content -is [string]) {
                if ($role -eq 'user') {
                    if ($content -notmatch '^\s*<(system-reminder|local-command|command-name)') {
                        Add-Message $role $content $time
                    }
                }
            } elseif ($content) {
                foreach ($block in $content) {
                    if (-not $block) { continue }
                    if ($block.type -eq 'text' -and $block.text) {
                        $t = [string]$block.text
                        if ($role -eq 'user' -and $t -match '^\s*<(system-reminder|local-command|command-name)') { continue }
                        Add-Message $role $t $time
                    } elseif ($block.type -eq 'tool_use') {
                        $inp = ''
                        try { $inp = ($block.input | ConvertTo-Json -Compress -Depth 4) } catch { $inp = [string]$block.input }
                        if ($inp.Length -gt 600) { $inp = $inp.Substring(0, 600) + '…' }
                        Add-Message 'tool_use' ("[tool_use] " + [string]$block.name + " " + $inp) $time
                    } elseif ($block.type -eq 'tool_result') {
                        $rc = $block.content
                        $rt = ''
                        if ($rc -is [string]) {
                            $rt = $rc
                        } elseif ($rc) {
                            foreach ($rb in $rc) {
                                if ($rb.type -eq 'text' -and $rb.text) { $rt += [string]$rb.text + "`n" }
                            }
                        }
                        if ($rt.Length -gt 1200) { $rt = $rt.Substring(0, 1200) + '…' }
                        $flag = '[tool_result]'
                        if ($block.is_error) { $flag = '[tool_result:error]' }
                        Add-Message 'tool_result' ($flag + ' ' + $rt) $time
                    }
                }
            }

            if ($role -eq 'user') {
                $userText = ($messages | Where-Object { $_.Role -eq 'user' } | Select-Object -Last 1).Text
                if ($userText) {
                    if (-not $firstAnyUser) { $firstAnyUser = $userText }
                    if (-not $firstUser) {
                        $candidate = ($userText -replace '\s+', ' ').Trim()
                        if ($candidate.Length -ge 6 -and $candidate -notmatch '^[A-Za-z]:[\\/]') { $firstUser = $userText }
                    }
                }
            }
        }
    } finally {
        $reader.Close()
        $fs.Close()
    }

    if ($messages.Count -eq 0) { exit 0 }
    if (-not $firstUser) { $firstUser = $firstAnyUser }

    $topic = ($firstUser -replace '\s+', ' ').Trim()
    if ($private) { $topic = '（私人模式：内容未归档）' }
    if ($topic.Length -gt 80) { $topic = $topic.Substring(0, 80) + '…' }
    $topic = $topic -replace '"', "'"

    $now = Get-Date
    $stamp = $now.ToString('yyyy-MM-dd_HHmmss')
    $shortId = $SessionId
    if ($shortId.Length -gt 8) { $shortId = $shortId.Substring(0, 8) }

    $sessions = Join-Path $mem 'sessions'
    New-Item -ItemType Directory -Force -Path $sessions | Out-Null
    $fileName = "{0}_{1}.md" -f $stamp, $shortId
    $file = Join-Path $sessions $fileName

    $modelText = (@($models) -join ', ')
    if (-not $modelText) { $modelText = 'unknown' }

    $body = New-Object System.Collections.Generic.List[string]
    $body.Add('---')
    $body.Add("name: session-$($now.ToString('yyyy-MM-dd-HHmmss'))")
    $body.Add("description: 会话记录：$topic")
    $body.Add('metadata:')
    $body.Add('  type: project')
    $body.Add('  archive_version: 2')
    $body.Add("  writer: $SessionId")
    $body.Add('---')
    $body.Add('')
    $body.Add("- 日期：$($now.ToString('yyyy-MM-dd HH:mm:ss'))")
    $body.Add("- 主题：$topic")
    $body.Add("- 归属：$cwd")
    $body.Add("- 会话ID：$SessionId")
    $body.Add("- 模型：$modelText")
    $body.Add("- token：in=$tokIn / out=$tokOut")
    $body.Add("- 消息数：$($messages.Count)")
    $body.Add("- 私人模式：$(if ($private) { 'on' } else { 'off' })")
    $body.Add('')
    if ($private) {
        $body.Add('## 对话记录')
        $body.Add('')
        $body.Add('（私人模式已开启：本次会话内容未归档。）')
    } else {
        $body.Add('## 对话记录')
        $body.Add('')
        foreach ($m in ($messages | Select-Object -Last 120)) {
            $t = $m.Text
            $limit = 3000
            if ($m.Role -eq 'tool_use') { $limit = 800 }
            elseif ($m.Role -eq 'tool_result') { $limit = 1500 }
            if ($t.Length -gt $limit) { $t = $t.Substring(0, $limit) + '…' }
            $body.Add("### $($m.Role)  $($m.Time)")
            $body.Add('')
            $body.Add($t)
            $body.Add('')
        }
    }

    $content = $body -join "`n"
    if ($content.Length -gt 200000) { $content = $content.Substring(0, 200000) + "`n…(截断)" }

    # 并发写锁：多会话同时结束时串行化索引/健康文件写入
    $mutex = $null
    $locked = $false
    try { $mutex = New-Object -TypeName System.Threading.Mutex -ArgumentList @($false, 'Local\ClaudeMemoryWrite') } catch { }
    if ($mutex) { try { $locked = $mutex.WaitOne(15000) } catch { $locked = $false } }

    try {
        $tmp = "$file.tmp"
        [IO.File]::WriteAllText($tmp, $content, (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $file -Force

        $lastAssistant = $messages | Where-Object { $_.Role -eq 'assistant' -and $_.Text -notmatch '^\s*API Error:' } | Select-Object -Last 1
        if (-not $lastAssistant) { $lastAssistant = $messages | Where-Object { $_.Role -eq 'assistant' } | Select-Object -Last 1 }
        $lastText = ''
        if (-not $private -and $lastAssistant) {
            $lastText = $lastAssistant.Text
            if ($lastText.Length -gt 800) { $lastText = $lastText.Substring(0, 800) + '…' }
        } elseif ($private) {
            $lastText = '（私人模式：内容未归档）'
        }
        $lastContent = @(
            '# 最近一次会话',
            '',
            "- 时间：$($now.ToString('yyyy-MM-dd HH:mm:ss'))",
            "- 归属：$cwd",
            "- 主题：$topic",
            "- 消息数：$($messages.Count)",
            "- 详情：sessions/$fileName",
            '',
            '## 最后一条助手回复',
            '',
            $lastText
        ) -join "`n"
        [IO.File]::WriteAllText((Join-Path $mem 'LAST_SESSION.md'), $lastContent, (New-Object Text.UTF8Encoding($false)))

        $indexFile = Join-Path $sessions 'INDEX.md'
        if (-not (Test-Path -LiteralPath $indexFile)) {
            [IO.File]::WriteAllText($indexFile, "# 会话记录索引`n`n", (New-Object Text.UTF8Encoding($false)))
        }
        $line = "- [$($now.ToString('yyyy-MM-dd HH:mm')) $topic]($fileName) — $cwd`n"
        [IO.File]::AppendAllText($indexFile, $line, (New-Object Text.UTF8Encoding($false)))

        # 先写 HEALTH 基线：即使维护超时/异常，健康文件也不会停留在上一次会话
        $healthBase = @(
            '# 记忆健康',
            '',
            "- 上次归档：$($now.ToString('yyyy-MM-dd HH:mm:ss'))",
            "- 会话ID：$SessionId",
            "- 归属：$cwd",
            "- 归档文件：sessions/$fileName",
            "- 消息数：$($messages.Count)",
            "- 模型：$modelText",
            "- 私人模式：$(if ($private) { 'on' } else { 'off' })",
            "- 写入锁：$(if ($locked) { 'ok' } else { 'timeout' })",
            '- 维护：pending',
            '- 最近备份：',
            '- 状态：ok'
        ) -join "`n"
        [IO.File]::WriteAllText((Join-Path $mem 'HEALTH.md'), $healthBase, (New-Object Text.UTF8Encoding($false)))

        $maint = [ordered]@{
            backup = 'skipped'; lint = 'skipped'; report = 'skipped'; hebbian = 'skipped';
            retention = 'skipped'; changes = 'skipped'; sensitive = 'skipped'; eval = 'skipped'; latestBackup = ''
        }
        try {
            $result = Invoke-Maintenance $mem ([bool]$SkipMaintenance) $SessionId
            if ($result) { $maint = $result }
        } catch {
            $maint.backup = 'fail'; $maint.lint = 'fail'; $maint.report = 'fail'
            $maint.hebbian = 'fail'; $maint.retention = 'fail'; $maint.changes = 'fail'; $maint.sensitive = 'fail'; $maint.eval = 'fail'
        }

        $health = @(
            '# 记忆健康',
            '',
            "- 上次归档：$($now.ToString('yyyy-MM-dd HH:mm:ss'))",
            "- 会话ID：$SessionId",
            "- 归属：$cwd",
            "- 归档文件：sessions/$fileName",
            "- 消息数：$($messages.Count)",
            "- 模型：$modelText",
            "- 私人模式：$(if ($private) { 'on' } else { 'off' })",
            "- 写入锁：$(if ($locked) { 'ok' } else { 'timeout' })",
            "- 维护：backup=$($maint.backup) / lint=$($maint.lint) / report=$($maint.report) / hebbian=$($maint.hebbian) / retention=$($maint.retention) / changes=$($maint.changes) / sensitive=$($maint.sensitive) / eval=$($maint.eval)",
            "- 最近备份：$($maint.latestBackup)",
            '- 状态：ok'
        ) -join "`n"
        [IO.File]::WriteAllText((Join-Path $mem 'HEALTH.md'), $health, (New-Object Text.UTF8Encoding($false)))
    } finally {
        if ($mutex) {
            if ($locked) { try { $mutex.ReleaseMutex() } catch { } }
            $mutex.Dispose()
        }
    }
} catch {
    # SessionEnd 钩子绝不能阻塞退出
}

exit 0
