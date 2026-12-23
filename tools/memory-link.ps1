param(
    [Parameter(Mandatory = $true)][string]$Path,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [int]$MaxSuggestions = 5,
    [double]$MinScore = 0.12,
    [switch]$Json
)

# 写入期接线建议（DryRun）：给新/改记忆生成 parent / related 关联建议。
# 只读，不修改任何记忆文件；确认后由人或后续工具写入。
$ErrorActionPreference = 'Stop'
$mem = $Root
$excludeTop = @('sessions', 'backups', 'tools', 'archive', 'quarantine')

function Get-NodeName([string]$raw) {
    if ($raw -match '(?m)^name:\s*(.+?)\s*$') { return $Matches[1].Trim() }
    return ''
}
function Get-Desc([string]$raw) {
    if ($raw -match '(?m)^description:\s*(.+?)\s*$') { return $Matches[1].Trim() }
    return ''
}
function Get-Aliases([string]$raw) {
    if ($raw -match '(?m)^aliases:\s*(.+?)\s*$') { return @($Matches[1] -split '[,，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    return @()
}
function Get-Body([string]$raw) {
    return ($raw -replace '(?s)^---.*?---\s*', '')
}
function Get-NodeDate([string]$raw) {
    if ($raw -match '(?m)^-\s*日期[：:]\s*(\d{4}-\d{2}-\d{2})') { return $Matches[1] }
    return ''
}
function Get-NodeStatus([string]$raw) {
    if ($raw -match '(?m)^-\s*状态[：:]\s*(.+)$') { return $Matches[1].Trim() }
    return ''
}
function Get-Tokens([string]$s) {
    $n = [regex]::Replace($s.ToLower(), '[^a-z0-9一-鿿]', '')
    $set = New-Object System.Collections.Generic.HashSet[string]
    for ($i = 0; $i -lt $n.Length - 1; $i++) { [void]$set.Add($n.Substring($i, 2)) }
    return $set
}
function Get-Overlap($a, $b) {
    if (-not $a -or -not $b -or $a.Count -eq 0 -or $b.Count -eq 0) { return 0.0 }
    $inter = 0
    foreach ($x in $a) { if ($b.Contains($x)) { $inter++ } }
    $denom = [Math]::Min($a.Count, $b.Count)
    if ($denom -le 0) { return 0.0 }
    return $inter / [double]$denom
}

$full = [IO.Path]::GetFullPath($Path)
$rootFull = [IO.Path]::GetFullPath($mem).TrimEnd('\') + '\'
if (-not $full.StartsWith($rootFull, [StringComparison]::OrdinalIgnoreCase)) { throw "目标不在记忆根目录：$full" }
if ([IO.Path]::GetExtension($full).ToLowerInvariant() -ne '.md') { throw "目标不是 Markdown：$full" }
$targetRel = $full.Substring($rootFull.Length)
$topDir = ($targetRel -split '\\' | Select-Object -First 1)
if ($topDir -in @('backups', 'tools', 'archive', 'sessions', 'quarantine')) { throw "目标位于排除目录：$targetRel" }

$targetRaw = [IO.File]::ReadAllText($full, [Text.Encoding]::UTF8)
$targetName = Get-NodeName $targetRaw
if (-not $targetName) { throw "目标缺少 frontmatter name：$targetRel" }
$targetDesc = Get-Desc $targetRaw
$targetAliases = @(Get-Aliases $targetRaw)
$targetBody = Get-Body $targetRaw
$targetDate = Get-NodeDate $targetRaw
$targetTokens = Get-Tokens ($targetName + ' ' + $targetDesc + ' ' + ($targetAliases -join ' ') + ' ' + $targetBody.Substring(0, [Math]::Min(2000, $targetBody.Length)))

$docs = @()
foreach ($d in @('projects', 'environment', 'preferences', 'reference', 'runbooks')) {
    $dir = Join-Path $mem $d
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    foreach ($f in @(Get-ChildItem -LiteralPath $dir -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue)) {
        if ($f.FullName -ieq $full) { continue }
        if ($f.Name -ieq 'INDEX.md') { continue }
        $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        if ($raw -match '(?m)^\s*retrieval:\s*exclude\s*$') { continue }
        if ($raw -match '(?m)^\s*(scope:\s*private|sensitivity:\s*high|private:\s*true)\s*$') { continue }
        $name = Get-NodeName $raw
        if (-not $name) { continue }
        $desc = Get-Desc $raw
        $aliases = @(Get-Aliases $raw)
        $body = Get-Body $raw
        $tokens = Get-Tokens ($name + ' ' + $desc + ' ' + ($aliases -join ' ') + ' ' + $body.Substring(0, [Math]::Min(2000, $body.Length)))
        $docs += [pscustomobject]@{ Name = $name; Desc = $desc; Aliases = $aliases; Tokens = $tokens; Rel = $f.FullName.Substring($mem.Length + 1); Date = (Get-NodeDate $raw); Status = (Get-NodeStatus $raw) }
    }
}

$parentRel = $null
$m = [regex]::Match($targetRel, '^projects\\([^\\]+)\\')
if ($m.Success) {
    $cand = "projects\{0}\overview.md" -f $m.Groups[1].Value
    foreach ($d in $docs) { if ($d.Rel -ieq $cand) { $parentRel = $d; break } }
}

$suggestions = New-Object System.Collections.Generic.List[object]
if ($parentRel) {
    $suggestions.Add([pscustomobject]@{ Type = 'parent'; Name = $parentRel.Name; Rel = $parentRel.Rel; Score = 0.95; Reason = '同项目概览' })
}
foreach ($d in $docs) {
    if ($parentRel -and $d.Name -eq $parentRel.Name) { continue }
    $sim = Get-Overlap $targetTokens $d.Tokens
    if ($sim -lt $MinScore) { continue }
    $reason = '关键词/正文相似'
    if ($targetAliases.Count -gt 0) {
        foreach ($a in $targetAliases) {
            if (($d.Desc -and $d.Desc.Contains($a)) -or (($d.Aliases -join ' ').Contains($a))) { $reason = '共享别名：' + $a; break }
        }
    }
    $sugType = 'related'
    # 同主题高相似 + 目标日期更新 + 旧节点已被标 superseded/archived：建议 supersedes（仅建议，人工确认）
    if ($targetDate -and $d.Date -and ($d.Date -lt $targetDate) -and $sim -ge 0.35 -and ($d.Status -match '(?i)superseded|archived|已取代|已废弃|作废')) {
        $sugType = 'supersedes'
        $reason = ('同主题高相似，旧节点日期较早（' + $d.Date + ' < ' + $targetDate + '）且已标旧：若旧内容已过时可用 supersedes')
    }
    $suggestions.Add([pscustomobject]@{ Type = $sugType; Name = $d.Name; Rel = $d.Rel; Score = [math]::Round($sim, 3); Reason = $reason })
}

$top = @($suggestions | Sort-Object Score -Descending | Select-Object -First $MaxSuggestions)
if ($Json) {
    [ordered]@{
        target = [ordered]@{ name = $targetName; path = $targetRel }
        suggestions = @($top | ForEach-Object { [ordered]@{ type = $_.Type; name = $_.Name; path = $_.Rel; score = $_.Score; reason = $_.Reason } })
    } | ConvertTo-Json -Depth 5
    exit 0
}

Write-Output "目标：$targetName（$targetRel）"
if ($top.Count -eq 0) { Write-Output '未发现达到阈值的关联建议。' ; exit 0 }
Write-Output '建议关联（DryRun，不会修改文件）：'
foreach ($s in $top) {
    Write-Output ("  {0}: [[{1}]] {2} — {3} -> {4}" -f $s.Type, $s.Name, $s.Score, $s.Reason, $s.Rel)
}
exit 0