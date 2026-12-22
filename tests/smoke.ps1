# Smoke test for Claude Memory System.
# Installs into a temporary Claude home, then verifies parse/install/lint/retrieve/eval/hook.
# Exit code 0 = all checks passed.

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$temp = Join-Path ([IO.Path]::GetTempPath()) ('cms-smoke-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$script:failed = 0

function Invoke-Check {
    param([string]$Name, [scriptblock]$Action)
    try {
        & $Action
        Write-Host "[PASS] $Name" -ForegroundColor Green
    } catch {
        Write-Host "[FAIL] $Name : $($_.Exception.Message)" -ForegroundColor Red
        $script:failed++
    }
}

function Invoke-PS {
    param([string]$File, [string[]]$Arguments = @())
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $File @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$File exited with $LASTEXITCODE" }
    return $out
}

try {
    New-Item -ItemType Directory -Force -Path $temp | Out-Null
    $claude = Join-Path $temp '.claude'
    $mem = Join-Path $claude 'memory'

    Invoke-Check 'parse all .ps1' {
        $bad = @()
        Get-ChildItem $repo -Recurse -Filter '*.ps1' | ForEach-Object {
            $errs = $null
            [void][System.Management.Automation.Language.Parser]::ParseFile($_.FullName, [ref]$null, [ref]$errs)
            if ($errs.Count -gt 0) { $bad += ("{0}: {1}" -f $_.FullName, $errs[0].Message) }
        }
        if ($bad.Count -gt 0) { throw ($bad -join '; ') }
    }

    Invoke-Check 'install into temp home' {
        $null = Invoke-PS (Join-Path $repo 'install\install.ps1') @('-ClaudeHome', $claude)
        if (-not (Test-Path -LiteralPath (Join-Path $mem 'MEMORY.md'))) { throw 'MEMORY.md was not created' }
        if (-not (Test-Path -LiteralPath (Join-Path $claude 'hooks\session-start.ps1'))) { throw 'session-start.ps1 was not installed' }
    }

    Invoke-Check 'install wires all memory hooks' {
        $out = Invoke-PS (Join-Path $repo 'install\install.ps1') @('-ClaudeHome', $claude, '-ShowSettings')
        $text = $out -join "`n"
        foreach ($h in @('session-start.ps1', 'memory-archive-sweep.ps1', 'memory-candidates.ps1', 'memory-lint-guard.ps1', 'memory-read-log.ps1', 'session-end.ps1', 'pre-compact.ps1')) {
            if ($text -notmatch [regex]::Escape($h)) { throw "settings snippet missing $h" }
        }
    }

    Invoke-Check 'template lint' {
        $out = Invoke-PS (Join-Path $mem 'tools\memory-lint.ps1') @('-Root', $mem)
        $text = $out -join "`n"
        if ($text -notmatch 'LINT nodes=\d+ errors=0 warnings=0') { throw ("lint check failed`n" + $text) }
    }

    Invoke-Check 'retrieve example node' {
        $out = Invoke-PS (Join-Path $mem 'tools\memory-retrieve.ps1') @('-Query', 'frontmatter', '-Root', $mem, '-NoLog')
        if (($out -join "`n") -notmatch 'example-project-overview') { throw 'expected node not found' }
    }

    Invoke-Check 'evaluation example' {
        $out = Invoke-PS (Join-Path $mem 'tools\memory-eval.ps1') @('-CasesFile', (Join-Path $repo 'examples\eval-cases.example.json'), '-Root', $mem)
        $text = $out -join "`n"
        if ($text -notmatch 'top1=3/3') { throw 'expected top1=3/3' }
        if ($text -notmatch 'falseRecall=0/2') { throw 'expected falseRecall=0/2' }
    }

    Invoke-Check 'anchor evaluation example' {
        $out = Invoke-PS (Join-Path $mem 'tools\memory-eval-anchor.ps1') @('-CasesFile', (Join-Path $repo 'tools\memory-eval-anchor.json'), '-Root', $mem)
        $text = $out -join "`n"
        if ($text -notmatch 'anchorHit=1 / 1') { throw ('expected anchorHit=1/1' + "`n" + $text) }
        if ($text -notmatch 'negativePass=1 / 1') { throw ('expected negativePass=1/1' + "`n" + $text) }
    }

    Invoke-Check 'session-start hook' {
        $out = Invoke-PS (Join-Path $claude 'hooks\session-start.ps1') @('-MemoryRoot', $mem)
        if (($out -join "`n") -notmatch '\[MEMORY-HOOK v1\]') { throw 'hook marker missing' }
    }
}
finally {
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

if ($script:failed -gt 0) {
    Write-Host "FAILED: $script:failed check(s)" -ForegroundColor Red
    exit 1
}
Write-Host 'ALL CHECKS PASSED' -ForegroundColor Green
exit 0