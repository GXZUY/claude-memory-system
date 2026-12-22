param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$Top = 5,
    [double]$MinHubWeight = 1.2,
    [switch]$Json
)

# Hebbian distillation DryRun: find strongly connected hubs and propose semantic summary/merge.
# Read-only; no memory file is modified.
$ErrorActionPreference = 'Stop'
$mem = $Root
$excludeTop = @('sessions', 'backups', 'tools', 'archive', 'quarantine')

function Get-NodeName([string]$raw) {
    if ($raw -match '(?m)^name:\s*(.+?)\s*$') { return $Matches[1].Trim() }
    return ''
}

$docs = @()
foreach ($d in @('projects', 'environment', 'preferences', 'reference', 'runbooks')) {
    $dir = Join-Path $mem $d
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
        if ($f.Name -ieq 'INDEX.md') { continue }
        $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^\s*retrieval:\s*exclude\s*$') { continue }
        if ($raw -match '(?m)^\s*(scope:\s*private|sensitivity:\s*high|private:\s*true)\s*$') { continue }
        $name = Get-NodeName $raw
        if (-not $name) { continue }
        $docs += [pscustomobject]@{ Name = $name; Raw = $raw; Rel = $f.FullName.Substring($mem.Length + 1) }
    }
}
$byName = @{}
foreach ($d in $docs) { $byName[$d.Name.ToLower()] = $d }

$linkPattern = '(?:(parent|contains|related|same_as|derived_from|leads_to|contradicts|supersedes)\s*[:：]?\s*)?\[\[([^\]]+)\](?:\s*([0-9.]+))?'
$headerPattern = '^\s*[-*]?\s*(突触|synapses|关联|关系)\s*[:：]'
$edges = @{}
foreach ($d in $docs) {
    foreach ($line in ($d.Raw -split "`r?`n")) {
        if ($line -notmatch $headerPattern -and $line -notmatch '^\s*[-*]\s*(parent|contains|related|same_as|derived_from|leads_to|contradicts|supersedes)\s*[:：]') { continue }
        foreach ($m in [regex]::Matches($line, $linkPattern, 'IgnoreCase')) {
            $rel = 'related'
            if ($m.Groups[1].Success) { $rel = $m.Groups[1].Value.ToLower() }
            if ($rel -eq 'contradicts') { continue }
            $target = $m.Groups[2].Value.Trim().ToLower()
            if (-not $target -or $target -eq $d.Name.ToLower()) { continue }
            $w = 0.5
            if ($m.Groups[3].Success) { try { $w = [double]$m.Groups[3].Value } catch { $w = 0.5 } }
            if ($w -gt 1) { $w = 1 }
            if (-not $edges.ContainsKey($d.Name.ToLower())) { $edges[$d.Name.ToLower()] = New-Object System.Collections.Generic.List[object] }
            $edges[$d.Name.ToLower()].Add([pscustomobject]@{ Target = $target; Weight = $w; Type = $rel })
        }
    }
}

$learnedPath = Join-Path $mem 'synapses-learned.json'
if (Test-Path -LiteralPath $learnedPath) {
    try {
        $learned = Get-Content -LiteralPath $learnedPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($le in @($learned)) {
            $s = ([string]$le.source).ToLower(); $t = ([string]$le.target).ToLower()
            if (-not $byName.ContainsKey($s) -or -not $byName.ContainsKey($t)) { continue }
            $w = [double]$le.weight
            if ($w -le 0) { continue }
            if ($w -gt 1) { $w = 1 }
            if (-not $edges.ContainsKey($s)) { $edges[$s] = New-Object System.Collections.Generic.List[object] }
            $found = $false
            foreach ($e in $edges[$s]) { if ($e.Target -eq $t) { if ($w -gt $e.Weight) { $e.Weight = $w }; $found = $true; break } }
            if (-not $found) { $edges[$s].Add([pscustomobject]@{ Target = $t; Weight = $w; Type = 'related' }) }
        }
    } catch { }
}

$degree = @{}
foreach ($src in @($edges.Keys)) {
    if (-not $byName.ContainsKey($src)) { continue }
    if (-not $degree.ContainsKey($src)) { $degree[$src] = 0.0 }
    foreach ($e in $edges[$src]) {
        if (-not $byName.ContainsKey($e.Target)) { continue }
        $degree[$src] += [double]$e.Weight
        if (-not $degree.ContainsKey($e.Target)) { $degree[$e.Target] = 0.0 }
        $degree[$e.Target] += [double]$e.Weight * 0.5
    }
}

$hubs = @($degree.Keys | Sort-Object { $degree[$_] } -Descending | Select-Object -First $Top | ForEach-Object {
    $k = $_
    $neighbors = @()
    if ($edges.ContainsKey($k)) {
        $neighbors = @($edges[$k] | Sort-Object Weight -Descending | ForEach-Object { $_.Target } | Select-Object -Unique -First 5)
    }
    [pscustomobject]@{
        name = $byName[$k].Name
        path = $byName[$k].Rel
        hubWeight = [math]::Round($degree[$k], 3)
        neighbors = $neighbors
        proposal = '可生成/更新枢纽摘要，或评估邻居合并为语义记忆（需人工确认，不自动写入）'
    }
} | Where-Object { $_.hubWeight -ge $MinHubWeight })

if ($Json) {
    [ordered]@{ generatedAt = (Get-Date).ToString('s'); hubs = @($hubs) } | ConvertTo-Json -Depth 6
    exit 0
}

if ($hubs.Count -eq 0) {
    Write-Output "未发现 hubWeight ≥ $MinHubWeight 的枢纽。"
    exit 0
}
Write-Output "蒸馏候选（DryRun，阈值 $MinHubWeight）："
foreach ($h in $hubs) {
    Write-Output ("  {0}（hubWeight={1}, {2}）" -f $h.name, $h.hubWeight, $h.path)
    Write-Output ("    邻居：{0}" -f (($h.neighbors) -join ', '))
    Write-Output ("    建议：{0}" -f $h.proposal)
}
exit 0