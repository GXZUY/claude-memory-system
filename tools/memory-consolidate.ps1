param(
    [string]$Primary = '',
    [string]$Secondary = '',
    [switch]$AutoMerge,
    [ValidateRange(0.0, 1.0)][double]$MinSimilarity = 0.75,
    [int]$MaxPairs = 3,
    [switch]$Apply,
    [switch]$NoBackup,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$excludeTop = @('sessions', 'backups', 'tools', 'archive', 'quarantine')

function Find-Node([string]$name) {
    if ($name -match '[\\/]') {
        $candidate = if ([IO.Path]::IsPathRooted($name)) { $name } else { Join-Path $mem $name }
        if (Test-Path -LiteralPath $candidate) { return Get-Item -LiteralPath $candidate }
        return $null
    }
    foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($mem.Length + 1)
        $top = ($rel -split '\\')[0]
        if ($excludeTop -contains $top) { continue }
        if ($f.Name -eq 'INDEX.md') { continue }
        $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^name:\s*(.+?)\s*$' -and $Matches[1].Trim() -eq $name) { return $f }
    }
    return $null
}

function Get-Body([string]$raw) {
    return ($raw -replace '(?s)^---.*?---\s*', '')
}

function Get-NodeName([string]$raw) {
    if ($raw -match '(?m)^name:\s*(.+?)\s*$') { return $Matches[1].Trim() }
    return ''
}

function Get-Bigrams([string]$s) {
    $n = ([regex]::Replace($s.ToLower(), '[^a-z0-9一-鿿]', ''))
    $set = New-Object System.Collections.Generic.HashSet[string]
    for ($i = 0; $i -lt $n.Length - 1; $i++) { [void]$set.Add($n.Substring($i, 2)) }
    return $set
}

function Get-Jaccard($a, $b) {
    if (-not $a -or -not $b -or $a.Count -eq 0 -or $b.Count -eq 0) { return 0.0 }
    $inter = 0
    foreach ($x in $a) { if ($b.Contains($x)) { $inter++ } }
    $union = $a.Count + $b.Count - $inter
    if ($union -le 0) { return 0.0 }
    return $inter / [double]$union
}

if ($AutoMerge) {
    $skipNames = @('MEMORY.md', 'HANDOFF.md', 'LAST_SESSION.md', 'SCHEMA.md', 'GOVERNANCE.md', 'HEALTH.md', 'TEST-QUESTIONS.md', 'LINT-REPORT.md', 'RETRIEVAL-REPORT.md', 'RETENTION-REPORT.md', 'SENSITIVE-REPORT.md', 'EVAL-REPORT.md')
    $nodes = @()
    foreach ($f in (Get-ChildItem -LiteralPath $mem -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($mem.Length + 1)
        $top = ($rel -split '\\')[0]
        if ($excludeTop -contains $top) { continue }
        if ($skipNames -contains $f.Name -or $f.Name -eq 'INDEX.md') { continue }
        $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^\s*(scope:\s*private|sensitivity:\s*high|private:\s*true)\s*$') { continue }
        $name = Get-NodeName $raw
        if (-not $name) { continue }
        $desc = ''
        if ($raw -match '(?m)^description:\s*(.+?)\s*$') { $desc = $Matches[1].Trim() }
        $nodes += [pscustomobject]@{
            Name = $name; Desc = $desc; File = $f; Raw = $raw; Rel = $rel
            Tokens = (Get-Bigrams ($name + ' ' + $desc))
        }
    }

    $candidates = New-Object System.Collections.Generic.List[object]
    for ($i = 0; $i -lt $nodes.Count; $i++) {
        for ($j = $i + 1; $j -lt $nodes.Count; $j++) {
            $sim = Get-Jaccard $nodes[$i].Tokens $nodes[$j].Tokens
            if ($sim -lt $MinSimilarity) { continue }
            if (($nodes[$i].Raw.Length + $nodes[$j].Raw.Length) -gt 8000) { continue }
            $candidates.Add([pscustomobject]@{ Sim = [math]::Round($sim, 2); A = $nodes[$i]; B = $nodes[$j] })
        }
    }
    $candidates = @($candidates | Sort-Object Sim -Descending)
    $selected = New-Object System.Collections.Generic.List[object]
    $used = @{}
    foreach ($c in $candidates) {
        if ($used.ContainsKey($c.A.Name) -or $used.ContainsKey($c.B.Name)) { continue }
        $used[$c.A.Name] = $true
        $used[$c.B.Name] = $true
        $selected.Add($c)
        if ($selected.Count -ge $MaxPairs) { break }
    }

    if ($selected.Count -eq 0) {
        Write-Output "自动合并：未发现相似度 ≥ $MinSimilarity 的节点对（当前节点 $($nodes.Count) 个）。"
        exit 0
    }
    Write-Output "自动合并候选（阈值 $MinSimilarity，最多 $MaxPairs 对）："
    foreach ($c in $selected) { Write-Output ("  {0} ↔ {1}：相似度 {2}" -f $c.A.Name, $c.B.Name, $c.Sim) }
    if (-not $Apply) {
        Write-Output 'DryRun：未写入。确认后加 -Apply 执行。'
        exit 0
    }
    if (-not $NoBackup) {
        & (Join-Path $mem 'tools\backup-memory.ps1') -Root $mem | Out-Null
    }
    $done = 0
    foreach ($c in $selected) {
        try {
            & $PSCommandPath -Primary $c.A.Name -Secondary $c.B.Name -Apply -NoBackup -Root $mem | Out-Null
            $done++
        } catch {
            Write-Output "合并失败 $($c.A.Name) ← $($c.B.Name)：$($_.Exception.Message)"
        }
    }
    Write-Output "自动合并完成：$done / $($selected.Count) 对；被合并节点已归档，索引/反链已更新。"
    exit 0
}

if (-not $Primary -or -not $Secondary) { throw '非自动模式必须提供 -Primary 和 -Secondary' }

$p = Find-Node $Primary
$s = Find-Node $Secondary
if (-not $p) { throw "找不到主节点：$Primary" }
if (-not $s) { throw "找不到被合并节点：$Secondary" }
if ($p.FullName -eq $s.FullName) { throw '主节点和被合并节点不能相同' }

$pRaw = [IO.File]::ReadAllText($p.FullName, [Text.Encoding]::UTF8)
$sRaw = [IO.File]::ReadAllText($s.FullName, [Text.Encoding]::UTF8)
$pName = Get-NodeName $pRaw
$sName = Get-NodeName $sRaw
$pBody = Get-Body $pRaw
$sBody = Get-Body $sRaw
$pRel = $p.FullName.Substring($mem.Length + 1)
$sRel = $s.FullName.Substring($mem.Length + 1)

Write-Output "主节点：$pRel（name=$pName，$($pRaw.Length) 字符）"
Write-Output "被合并：$sRel（name=$sName，$($sRaw.Length) 字符）"
Write-Output "合并方式：把被合并节点正文追加到主节点「## 合并自 $sName」，随后归档被合并节点并重写索引/反链。"
if (-not $Apply) {
    Write-Output 'DryRun：未写入。确认后加 -Apply 执行。'
    exit 0
}

if (-not $NoBackup) {
    & (Join-Path $mem 'tools\backup-memory.ps1') -Root $mem | Out-Null
}

$merged = $pRaw.TrimEnd() + "`n`n## 合并自 $sName（$(Get-Date -Format 'yyyy-MM-dd')）`n`n" + $sBody.Trim() + "`n"
[IO.File]::WriteAllText($p.FullName, $merged, (New-Object Text.UTF8Encoding($false)))

& (Join-Path $mem 'tools\memory-forget.ps1') -Name $sName -Root $mem -NoBackup | Out-Null

Write-Output "合并完成：$sName → $pName；被合并节点已归档。"
Write-Output "注意：合并后主节点可能超过 4KB，建议运行 tools/memory-lint.ps1 检查并按需拆分。"
