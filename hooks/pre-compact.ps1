param(
    [string]$MemoryRoot = (Join-Path $env:USERPROFILE '.claude\memory')
)

# PreCompact (Claude Code): stdout is used as instructions for the compaction summary.
# Keep it under 10,000 chars; this script targets ~9,000.
$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)

$raw = ''
try {
    $stdin = [Console]::OpenStandardInput()
    $sr = New-Object System.IO.StreamReader($stdin, (New-Object System.Text.UTF8Encoding($false)), $true)
    $raw = $sr.ReadToEnd()
    $sr.Dispose()
} catch { }
$inputObj = $null
if ($raw) {
    try { $inputObj = $raw | ConvertFrom-Json } catch { }
}

$trigger = ''
$custom = ''
if ($inputObj) {
    if ($inputObj.trigger) { $trigger = [string]$inputObj.trigger }
    if ($inputObj.custom_instructions) { $custom = [string]$inputObj.custom_instructions }
}

$handoff = Join-Path $MemoryRoot 'HANDOFF.md'
$anchor = ''
if (Test-Path -LiteralPath $handoff) {
    $lines = @(Get-Content -LiteralPath $handoff -Encoding UTF8)
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') { $start = $i; break }
    }
    if ($start -ge 0) {
        $end = $lines.Count
        for ($i = $start + 1; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^##\s+') { $end = $i; break }
        }
        $anchor = (@($lines[$start..($end - 1)]) -join "`n").Trim()
    }
}

$out = New-Object System.Collections.Generic.List[string]
$out.Add('[MEMORY-COMPACT-PRESERVE]')
if ($trigger) { $out.Add("Compaction trigger: $trigger") }
$out.Add('When summarizing the conversation, preserve these facts explicitly and do not invent missing details:')
$out.Add('- current project, goal, and status')
$out.Add('- key file paths (with line numbers when available) and runtime services/ports')
$out.Add('- decisions, constraints, and user preferences already confirmed')
$out.Add('- unfinished tasks and the next step')
$out.Add('- related memory names/links and the current HANDOFF update time')
$out.Add('If a fact is uncertain, say so instead of guessing.')
if ($custom) {
    $out.Add('')
    $out.Add('User custom compact instructions (highest priority):')
    $out.Add($custom)
}
if ($anchor) {
    $out.Add('')
    $out.Add('HANDOFF active section (authoritative snapshot; verify against files after compaction):')
    $out.Add($anchor)
}

$text = $out -join "`n"
if ($text.Length -gt 9000) {
    $text = $text.Substring(0, 9000) + "`n...[truncated for PreCompact 10k cap]"
}
[Console]::Out.Write($text)