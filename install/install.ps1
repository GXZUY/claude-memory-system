param(
    [string]$ClaudeHome = (Join-Path $env:USERPROFILE '.claude'),
    [switch]$Force,
    [switch]$ShowSettings
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$mem = Join-Path $ClaudeHome 'memory'
$hooksDir = Join-Path $ClaudeHome 'hooks'

New-Item -ItemType Directory -Force -Path $mem, $hooksDir, (Join-Path $mem 'tools') | Out-Null

Copy-Item -Path (Join-Path $repo 'tools\*.ps1') -Destination (Join-Path $mem 'tools') -Force
Copy-Item -Path (Join-Path $repo 'tools\memory-synonyms.json') -Destination (Join-Path $mem 'tools') -Force
Copy-Item -Path (Join-Path $repo 'hooks\*.ps1') -Destination $hooksDir -Force

foreach ($f in @('SCHEMA.md', 'GOVERNANCE.md')) {
    $dst = Join-Path $mem $f
    if ($Force -or -not (Test-Path -LiteralPath $dst)) {
        Copy-Item -LiteralPath (Join-Path $repo $f) -Destination $dst -Force
    }
}

if (-not (Test-Path -LiteralPath (Join-Path $mem 'MEMORY.md'))) {
    Copy-Item -Path (Join-Path $repo 'templates\memory-root\*') -Destination $mem -Recurse -Force
    Write-Host "Initialized memory root from templates: $mem"
} else {
    Write-Host "Existing memory root kept: $mem"
}

$psExe = (Get-Command powershell.exe -ErrorAction Stop).Source
function New-Hook([string]$name, [int]$timeout, [string]$matcher = '') {
    $h = [ordered]@{
        type    = 'command'
        command = $psExe
        args    = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $hooksDir $name))
        timeout = $timeout
    }
    if ($matcher) { return @{ matcher = $matcher; hooks = @($h) } }
    return @{ hooks = @($h) }
}
$settings = [ordered]@{
    hooks = [ordered]@{
        SessionStart      = @((New-Hook 'session-start.ps1' 20), (New-Hook 'memory-archive-sweep.ps1' 30))
        UserPromptSubmit  = @(New-Hook 'memory-candidates.ps1' 15)
        PostToolUse       = @((New-Hook 'memory-lint-guard.ps1' 15 'Write|Edit'), (New-Hook 'memory-read-log.ps1' 10 'Read'))
        SessionEnd        = @(New-Hook 'session-end.ps1' 120)
        PreCompact        = @(New-Hook 'pre-compact.ps1' 20)
    }
}

$json = $settings | ConvertTo-Json -Depth 8
if ($ShowSettings) {
    $json
} else {
    Write-Host ''
    Write-Host 'Merge the following "hooks" block into settings.json:' -ForegroundColor Cyan
    $json
}
Write-Host ''
Write-Host "Memory root: $mem"
Write-Host "Hooks:       $hooksDir"