param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory')
)

# PostToolUse hook (Write|Edit): after any edit of a memory Markdown file, run lint
# and inject the health summary (plus warnings/errors) back into context.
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

$fp = ''
try { $fp = [string]$hook.tool_input.file_path } catch { }
if (-not $fp) { exit 0 }
$full = [IO.Path]::GetFullPath($fp)
$root = [IO.Path]::GetFullPath($MemoryRoot).TrimEnd('\') + '\'
if (-not $full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { exit 0 }
if ([IO.Path]::GetExtension($full).ToLowerInvariant() -ne '.md') { exit 0 }

$lint = Join-Path $MemoryRoot 'tools\memory-lint.ps1'
if (-not (Test-Path -LiteralPath $lint)) { exit 0 }
try { & $lint -Root $MemoryRoot | Out-Null } catch { exit 0 }

$report = Join-Path $MemoryRoot 'LINT-REPORT.md'
$lines = @()
try { $lines = @(Get-Content -LiteralPath $report -Encoding UTF8) } catch { exit 0 }

$summary = @($lines | Where-Object { $_ -match '^- (时间|记忆节点数|错误|警告)：' })
$warns = @($lines | Where-Object { $_ -match '^\[WARN\]' })
$errs = @($lines | Where-Object { $_ -match '^\[ERROR\]' })

$rel = $full.Substring($root.Length)
$out = New-Object System.Collections.Generic.List[string]
$out.Add('[记忆Lint] 已检查刚修改的 ' + $rel)
$out.Add(($summary -join ' | '))
$n = 0
foreach ($w in @($errs + $warns)) {
    if ($n -ge 8) { $out.Add('… 其余见 LINT-REPORT.md'); break }
    $out.Add($w)
    $n++
}

# 写入期接线建议（DryRun）：复用 memory-link.ps1，只对记忆节点（非 INDEX/报告类）执行
$leaf = [IO.Path]::GetFileName($full)
if ($leaf -notmatch '^(INDEX|HANDOFF|LAST_SESSION|SCHEMA|GOVERNANCE|HEALTH|TEST-QUESTIONS|.*REPORT)\.md$') {
    $linkScript = Join-Path $MemoryRoot 'tools\memory-link.ps1'
    if (Test-Path -LiteralPath $linkScript) {
        try {
            $lj = & $linkScript -Path $full -Root $MemoryRoot -MaxSuggestions 3 -Json | Out-String
            if ($lj) {
                $lo = $lj | ConvertFrom-Json
                $sug = @($lo.suggestions)
                if ($sug.Count -gt 0) {
                    $parts = @($sug | ForEach-Object { '{0}: [[{1}]] {2} — {3}' -f $_.type, $_.name, $_.score, $_.reason })
                    $out.Add('[接线建议 DryRun] ' + ($parts -join ' ; '))
                }
            }
        } catch { }
    }
}
$ctx = $out -join ' // '
if ($ctx.Length -gt 1500) { $ctx = $ctx.Substring(0, 1500) + ' …' }

$obj = [ordered]@{
    hookSpecificOutput = [ordered]@{
        hookEventName     = 'PostToolUse'
        additionalContext = $ctx
    }
}
[Console]::Out.Write(($obj | ConvertTo-Json -Depth 6 -Compress))
exit 0
