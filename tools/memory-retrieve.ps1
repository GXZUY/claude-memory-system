param(
    [Parameter(Mandatory = $true)][string]$Query,
    [int]$Top = 5,
    [double]$MinRelevance = 0,
    [ValidateSet('custom', 'bm25')][string]$Scorer = 'custom',
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [switch]$NoLog,
    [switch]$Json,
    [switch]$UseAliases,
    [switch]$Strict,
    [switch]$NoLineGate,
    # ---- 本地 embedding 重排（B2 PoC，默认关闭）----
    [switch]$Rerank,
    [int]$RerankCandidates = 12,
    [ValidateRange(0.0, 1.0)][double]$RerankBlend = 0,
    [string]$EmbedModel = 'bge-m3',
    [string]$OllamaHost = 'http://127.0.0.1:11434',
    # ---- 神经元启发层：synapses 扩散（按设计默认开启）----
    [bool]$Graph = $true,
    [int]$GraphSeeds = 8,
    [ValidateRange(1, 2)][int]$GraphHops = 1,
    [int]$GraphFanout = 8,
    [ValidateRange(0.0, 1.0)][double]$GraphMinActivation = 0.02,
    [ValidateRange(0.0, 1.0)][double]$GraphDecay = 0.3,
    # 扇出惩罚（ACT-R 式 S - ln(fan)）与扇入聚合（max / noisy-OR，默认 max：关联边不独立）
    [ValidateRange(0.0, 1.0)][double]$GraphFanPenalty = 0.05,
    [ValidateSet('sum', 'max', 'noisyor')][string]$GraphCombine = 'max',
    # ---- 价值权重打分（默认开启）----
    [bool]$ValueWeights = $true,
    [ValidateRange(0.0, 2.0)][double]$ValueScale = 0.3,
    # ---- 树形索引软路由（默认开启，不硬剪枝）----
    [bool]$TreeBoost = $true,
    [ValidateRange(0.0, 2.0)][double]$TreeBoostScale = 0.3,
    # 父级摘要（INDEX 行）作为独立候选：词面未命中的节点也可经索引描述进入候选池
    [bool]$IndexCandidates = $true,
    # ---- 上下文作用域先验（可选）----
    [string]$ContextPath = '',
    [ValidateRange(0.0, 10.0)][double]$ScopeBoost = 6.0,
    [ValidateRange(0.0, 10.0)][double]$WeakScopeBoost = 3.5,
    [ValidateRange(0.0, 10.0)][double]$ScopePenalty = 3.0,
    [ValidateRange(0.0, 10.0)][double]$RolePrior = 3.0,
    [switch]$IncludePrivate,
    # ---- 神经元层 v3：锚点 + 补充通道（2026-12-22）----
    [bool]$NeuronV3 = $true,
    [bool]$EntityGate = $true,
    [int]$AnchorTop = 2,
    [int]$SupplementTop = 4,
    [ValidateRange(0.0, 1.0)][double]$SupplementMinActivation = 0.05,
    [ValidateRange(0.0, 1.0)][double]$PPRRestart = 0.5,
    [int]$PPRIterations = 30
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$retrievalSw = [Diagnostics.Stopwatch]::StartNew()

# 同义词表放在 UTF-8 JSON 中，避免 Windows PowerShell 5.1 对中文脚本常量的编码问题
$synPath = Join-Path $PSScriptRoot 'memory-synonyms.json'
$Synonyms = $null
if (Test-Path -LiteralPath $synPath) {
    $Synonyms = ([IO.File]::ReadAllText($synPath, [Text.Encoding]::UTF8)) | ConvertFrom-Json
}
$domains = @('projects', 'environment', 'preferences', 'reference', 'runbooks')

$files = @()
foreach ($d in $domains) {
    $p = Join-Path $mem $d
    if (Test-Path -LiteralPath $p) {
        $files += Get-ChildItem -LiteralPath $p -Recurse -File -Filter '*.md' -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne 'INDEX.md' }
    }
}

function Get-QueryTerms([string]$q, [bool]$useAliases) {
    $terms = New-Object System.Collections.Generic.List[string]
    foreach ($m in [regex]::Matches($q, '[A-Za-z][A-Za-z0-9_.-]{1,}')) {
        $terms.Add($m.Value.ToLower())
    }
    foreach ($m in [regex]::Matches($q, '[\u4e00-\u9fff]+')) {
        $s = $m.Value
        # \u53bb\u6389\u4e24\u7aef\u7684\u865a\u8bcd\uff0c\u907f\u514d\u201c\u7684\u8def\u5f84\u201d\u8fd9\u7c7b\u6574\u4f53\u8bcd\u541e\u6389\u201c\u8def\u5f84\u201d
        $stopChars = [regex]::Unescape('\u7684\u4e86\u662f\u5417\u5462\u5427\u554a\u5440')
        $s = $s.Trim($stopChars.ToCharArray())
        if (-not $s) { continue }
        # 2026-12-21: 过滤含虚词/代词/疑问字的 n-gram，避免“希望我”“望我”这类跨词噪声
        $ngramStopRe = [regex]::Unescape('[\u7684\u4e86\u662f\u5417\u5462\u5427\u554a\u5440\u6211\u4f60\u4ed6\u5979\u5b83\u4eec\u548c\u8fd9\u90a3\u54ea\u600e\u4e48\u4ec0\u8c01\u628a\u88ab\u8ba9\u7ed9\u5c31\u90fd\u4e5f\u8fd8\u5f88\u53c8\u518d]')
        if ($s.Length -eq 2) {
            $terms.Add($s)
        } elseif ($s.Length -eq 3) {
            # \u4e09\u5b57\u8bcd\u4e5f\u8865\u4e8c\u5143\u7ec4\uff0c\u907f\u514d\u201c\u7684\u8def\u5f84\u201d\u8fd9\u7c7b\u6574\u4f53\u8bcd\u541e\u6389\u201c\u8def\u5f84\u201d
            $terms.Add($s)
            for ($i = 0; $i -le $s.Length - 2; $i++) { $g = $s.Substring($i, 2); if ($g -notmatch $ngramStopRe) { $terms.Add($g) } }
        } elseif ($s.Length -gt 3) {
            for ($i = 0; $i -le $s.Length - 2; $i++) { $g = $s.Substring($i, 2); if ($g -notmatch $ngramStopRe) { $terms.Add($g) } }
            for ($i = 0; $i -le $s.Length - 3; $i++) { $g = $s.Substring($i, 3); if ($g -notmatch $ngramStopRe) { $terms.Add($g) } }
        } else {
            $terms.Add($s)
        }
    }
    # \u901a\u7528\u540c\u4e49\u8bcd/\u522b\u540d\u6269\u5c55\uff08\u4ece memory-synonyms.json \u8bfb\u53d6\uff09
    if ($Synonyms) {
        $syn = $null
        if ($Synonyms.PSObject.Properties.Name -contains 'synonyms') { $syn = $Synonyms.synonyms } else { $syn = $Synonyms }
        $ql = $q.ToLower()
        if ($syn) {
            if ($syn.single) {
                foreach ($p in $syn.single.PSObject.Properties) {
                    if ($ql.Contains(([string]$p.Name).ToLower())) {
                        foreach ($v in @($p.Value)) { $terms.Add([string]$v) }
                    }
                }
            }
            if ($syn.phrase) {
                foreach ($p in $syn.phrase.PSObject.Properties) {
                    if ($ql.Contains(([string]$p.Name).ToLower())) {
                        foreach ($v in @($p.Value)) { $terms.Add([string]$v) }
                    }
                }
            }
        }
        if ($useAliases -and ($Synonyms.PSObject.Properties.Name -contains 'aliases') -and $Synonyms.aliases) {
            $aliases = $Synonyms.aliases
            if ($aliases.single) {
                foreach ($p in $aliases.single.PSObject.Properties) {
                    if ($ql.Contains(([string]$p.Name).ToLower())) {
                        foreach ($v in @($p.Value)) { $terms.Add([string]$v) }
                    }
                }
            }
            if ($aliases.phrase) {
                foreach ($p in $aliases.phrase.PSObject.Properties) {
                    if ($ql.Contains(([string]$p.Name).ToLower())) {
                        foreach ($v in @($p.Value)) { $terms.Add([string]$v) }
                    }
                }
            }
        }
    }
    return ($terms | Select-Object -Unique)
}

function Get-TermFreq([string]$text, [string]$term) {
    if (-not $text -or -not $term) { return 0 }
    $count = 0
    $idx = 0
    while ($true) {
        $idx = $text.IndexOf($term, $idx, [StringComparison]::OrdinalIgnoreCase)
        if ($idx -lt 0) { break }
        $count++
        $idx += $term.Length
    }
    return $count
}

# ---- 本地 embedding 重排辅助（Ollama /api/embed）----
$embedCacheDir = Join-Path $PSScriptRoot 'embed-cache'

function Get-EmbeddingCacheKey($doc) {
    $s = '{0}|{1}|{2}|{3}' -f $EmbedModel, $doc.File.FullName, $doc.File.LastWriteTimeUtc.Ticks, $doc.File.Length
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($s))
    } finally { $sha.Dispose() }
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLower() + '.bin'
}

function Read-EmbeddingCache($key) {
    $p = Join-Path $embedCacheDir $key
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $bytes = [IO.File]::ReadAllBytes($p)
    if ($bytes.Length -eq 0 -or ($bytes.Length % 8) -ne 0) { return $null }
    $vec = New-Object 'double[]' ($bytes.Length / 8)
    [Buffer]::BlockCopy($bytes, 0, $vec, 0, $bytes.Length)
    return ,$vec
}

function Write-EmbeddingCache($key, $vec) {
    if (-not (Test-Path -LiteralPath $embedCacheDir)) {
        New-Item -ItemType Directory -Force -Path $embedCacheDir | Out-Null
    }
    $bytes = New-Object 'byte[]' ($vec.Length * 8)
    [Buffer]::BlockCopy($vec, 0, $bytes, 0, $bytes.Length)
    [IO.File]::WriteAllBytes((Join-Path $embedCacheDir $key), $bytes)
}

function Get-EmbeddingText($doc) {
    $t = $doc.Name + "`n" + $doc.Desc + "`n" + $doc.Body
    if ($t.Length -gt 4000) { $t = $t.Substring(0, 4000) }
    return $t
}

function Get-Embeddings([string[]]$texts) {
    if (-not $texts -or @($texts).Count -eq 0) { return @() }
    $payload = @{ model = $EmbedModel; input = @($texts) } | ConvertTo-Json -Depth 5 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($payload)
    try {
        $resp = Invoke-RestMethod -Uri ($OllamaHost.TrimEnd('/') + '/api/embed') -Method Post -Body $bytes -ContentType 'application/json; charset=utf-8' -TimeoutSec 120
    } catch {
        throw "Ollama embedding 调用失败（$OllamaHost，模型 $EmbedModel）：$($_.Exception.Message)。请确认 Ollama 已运行且已 ollama pull $EmbedModel。"
    }
    if (-not $resp.embeddings -or @($resp.embeddings).Count -ne @($texts).Count) {
        throw 'Ollama 返回的 embedding 数量与输入不一致。'
    }
    return @($resp.embeddings)
}

function Get-ValuePrior([string]$raw) {
    $line = ''
    if ($raw -match '(?m)^\s*[-*]?\s*(价值权重|value weights|value_weights)[：:]\s*(.+)$') { $line = $Matches[2] }
    if (-not $line) { return 0.0 }
    $sal = 0.0; $val = 0.0; $aro = 0.0; $stakes = 0.0; $conf = 0.0
    if ($line -match 'salience\s*([0-9.]+)') { $sal = [double]$Matches[1] }
    if ($line -match 'valence\s*([+-]?[0-9.]+)') { $val = [double]$Matches[1] }
    if ($line -match 'arousal\s*([0-9.]+)') { $aro = [double]$Matches[1] }
    if ($line -match 'stakes\s*([0-9.]+)') { $stakes = [double]$Matches[1] }
    if ($line -match 'confidence\s*([0-9.]+)') { $conf = [double]$Matches[1] }
    $pin = ($line -match 'user_pin\s*true')
    $score = $sal + 0.5 * $stakes + 0.3 * $conf + 0.2 * $aro + 0.2 * [math]::Abs($val)
    if ($pin) { $score += 1.0 }
    return $score
}

function Test-ScopeMatch([string]$contextPath, [string]$ownerPath) {
    if (-not $contextPath -or -not $ownerPath) { return $false }
    $ctx = $contextPath.Trim().Trim('"').Trim("'").Trim('`').TrimEnd('\')
    $owner = $ownerPath.Trim().Trim('"').Trim("'").Trim('`').TrimEnd('\')
    if (-not $ctx -or -not $owner) { return $false }
    if ($owner.Equals($ctx, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    # 只允许“上下文位于节点归属目录内”，避免用户主目录这类过宽前缀
    $ownerDepth = ($owner -split '\\').Count
    if ($ownerDepth -lt 4) { return $false }
    return $ctx.StartsWith($owner + '\', [StringComparison]::OrdinalIgnoreCase)
}

function Get-Cosine([double[]]$a, [double[]]$b) {
    $n = [Math]::Min($a.Length, $b.Length)
    $dot = 0.0; $na = 0.0; $nb = 0.0
    for ($i = 0; $i -lt $n; $i++) {
        $dot += $a[$i] * $b[$i]
        $na += $a[$i] * $a[$i]
        $nb += $b[$i] * $b[$i]
    }
    if ($na -le 0 -or $nb -le 0) { return 0.0 }
    return $dot / ([Math]::Sqrt($na) * [Math]::Sqrt($nb))
}

$terms = Get-QueryTerms $Query ([bool]$UseAliases)

# 神经元层 v3 主题实体词：查询中命中的领域别名键 + 展开值，用于实体门槛（抑制泛词把无关节点顶进锚点）
$topicTerms = New-Object System.Collections.Generic.List[string]
if ($UseAliases -and $Synonyms -and ($Synonyms.PSObject.Properties.Name -contains 'aliases') -and $Synonyms.aliases) {
    $qlTopic = $Query.ToLower()
    foreach ($grp in @($Synonyms.aliases.single, $Synonyms.aliases.phrase)) {
        if (-not $grp) { continue }
        foreach ($p in $grp.PSObject.Properties) {
            $k = ([string]$p.Name).ToLower()
            if ($k.Length -lt 2) { continue }
            if ($qlTopic.Contains($k)) {
                if (-not $topicTerms.Contains($k)) { $topicTerms.Add($k) }
                foreach ($v in @($p.Value)) {
                    $vl = ([string]$v).ToLower()
                    if ($vl.Length -ge 2 -and -not $topicTerms.Contains($vl)) { $topicTerms.Add($vl) }
                }
            }
        }
    }
}

# 先读入全部文档，用于计算词项逆文档频率（IDF）
$docs = @()
foreach ($f in $files) {
    $raw = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
    # 评估/报告类元节点不参与检索，避免其内容（查询样例、指标）污染召回
    if ($raw -match '(?m)^\s*retrieval:\s*exclude\s*$') { continue }
    # 私人/高敏感节点默认不参与检索
    if (-not $IncludePrivate -and $raw -match '(?m)^\s*(scope:\s*private|sensitivity:\s*high|private:\s*true)\s*$') { continue }
    $name = ''
    $desc = ''
    $owner = ''
    $role = ''
    $aliases = @()
    if ($raw -match '(?m)^name:\s*(.+)$') { $name = $Matches[1].Trim() }
    if ($raw -match '(?m)^description:\s*(.+)$') { $desc = $Matches[1].Trim() }
    if ($raw -match '(?m)^\s*[-*]?\s*归属[：:]\s*`?([A-Za-z]:\\[^\r\n`（(]+)') { $owner = $Matches[1].Trim().TrimEnd('\') }
    if ($raw -match '(?m)^\s*role:\s*([A-Za-z_-]+)\s*$') { $role = $Matches[1].Trim().ToLower() }
    if ($raw -match '(?m)^\s*aliases:\s*(.+)$') { $aliases = @($Matches[1] -split '[,，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    $body = $raw -replace '(?s)^---.*?---\s*', ''
    # 关联/突触行只服务图结构，不参与词面检索，避免“（沟通方式）”“[[dev-environment]]”污染匹配
    $bodyForSearch = (($body -split "`r?`n") | Where-Object {
        ($_ -notmatch '^\s*[-*]?\s*(突触|synapses|关联|关系)\s*[:：]') -and
        ($_ -notmatch '^\s*[-*]\s*(parent|contains|related|same_as|derived_from|leads_to|contradicts|supersedes)\s*[:：]')
    }) -join "`n"
    $aliasText = (@($aliases) -join ' ').ToLower()
    # 只索引名称、描述、别名和正文（去掉关联行）；frontmatter 的 node_type/metadata 等 schema 字段不参与匹配
    $searchText = ($name + "`n" + $desc + "`n" + $aliasText + "`n" + $bodyForSearch).ToLower()
    $wlen = [double]($name.Length * 3 + $desc.Length * 2 + $body.Length)
    $lines = @($name, $desc) + @($bodyForSearch -split "`r?`n")
    $docs += [pscustomobject]@{ File = $f; Raw = $raw; Name = $name; Desc = $desc; Owner = $owner; Role = $role; Aliases = $aliases; AliasText = $aliasText; Body = $body; WLen = $wlen; SearchText = $searchText; Lines = $lines; Rel = $f.FullName.Substring($mem.Length + 1) }
}
$docByNameAll = @{}
foreach ($d in $docs) { if ($d.Name) { $docByNameAll[$d.Name.ToLower()] = $d } }

# v3.1 时效/冲突：解析 supersedes（旧节点 -> 新节点）与 contradicts（双向标记）
$supersededBy = @{}
$contradictMap = @{}
foreach ($d in $docs) {
    if (-not $d.Name) { continue }
    $dn = $d.Name.ToLower()
    foreach ($m in [regex]::Matches([string]$d.Raw, '(?im)^\s*[-*]?\s*supersedes\s*[:：]\s*\[\[([^\]]+)\]\]')) {
        $t = $m.Groups[1].Value.Trim().ToLower()
        if ($t -and $t -ne $dn) { $supersededBy[$t] = $d.Name }
    }
    foreach ($m in [regex]::Matches([string]$d.Raw, '(?im)^\s*[-*]?\s*contradicts\s*[:：]\s*\[\[([^\]]+)\]\]')) {
        $t = $m.Groups[1].Value.Trim()
        if (-not $t) { continue }
        $tl = $t.ToLower()
        if ($tl -eq $dn) { continue }
        if (-not $contradictMap.ContainsKey($dn)) { $contradictMap[$dn] = New-Object System.Collections.Generic.List[string] }
        if (-not $contradictMap[$dn].Contains($t)) { $contradictMap[$dn].Add($t) }
        if (-not $contradictMap.ContainsKey($tl)) { $contradictMap[$tl] = New-Object System.Collections.Generic.List[string] }
        if (-not $contradictMap[$tl].Contains($d.Name)) { $contradictMap[$tl].Add($d.Name) }
    }
}

# 树形索引软路由：解析 INDEX.md 行级描述，给命中行指向的节点加分（不剪枝）
$indexBoost = @{}
if ($TreeBoost) {
    $indexFiles = New-Object System.Collections.Generic.List[object]
    foreach ($p in @('MEMORY.md', 'projects\INDEX.md', 'environment\INDEX.md', 'preferences\INDEX.md', 'runbooks\INDEX.md')) {
        $f = Join-Path $mem $p
        if (Test-Path -LiteralPath $f) { $indexFiles.Add((Get-Item -LiteralPath $f)) }
    }
    $projRoot = Join-Path $mem 'projects'
    if (Test-Path -LiteralPath $projRoot) {
        foreach ($d in (Get-ChildItem -LiteralPath $projRoot -Directory -ErrorAction SilentlyContinue)) {
            $f = Join-Path $d.FullName 'INDEX.md'
            if (Test-Path -LiteralPath $f) { $indexFiles.Add((Get-Item -LiteralPath $f)) }
        }
    }

    $rawBoost = @{}
    $maxMatch = 0
    foreach ($idx in $indexFiles) {
        $dir = Split-Path -Parent $idx.FullName
        foreach ($line in (Get-Content -LiteralPath $idx.FullName -Encoding UTF8 -ErrorAction SilentlyContinue)) {
            $m = [regex]::Match($line, '\]\(([^)]+\.md)\)(.*)$')
            if (-not $m.Success) { continue }
            $target = $m.Groups[1].Value
            $targetPath = if ([IO.Path]::IsPathRooted($target)) { $target } else { Join-Path $dir $target }
            if (-not (Test-Path -LiteralPath $targetPath)) { continue }
            $targetPath = [IO.Path]::GetFullPath($targetPath)
            if (-not $targetPath.StartsWith($mem.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { continue }
            $rel = $targetPath.Substring($mem.Length + 1)
            $text = ($m.Groups[2].Value + ' ' + $target).ToLower()
            $count = 0
            foreach ($t in $terms) { if ($t -and $text.Contains($t)) { $count++ } }
            if ($count -eq 0) { continue }
            if ($count -gt $maxMatch) { $maxMatch = $count }
            if (-not $rawBoost.ContainsKey($rel) -or $count -gt $rawBoost[$rel]) { $rawBoost[$rel] = $count }
        }
    }
    if ($maxMatch -gt 0) {
        foreach ($k in @($rawBoost.Keys)) { $indexBoost[$k] = [double]$rawBoost[$k] / $maxMatch }
    }
}

$docCount = $docs.Count
$avgdl = 1.0
if ($Scorer -eq 'bm25' -and $docCount -gt 0) {
    $sumLen = 0.0
    foreach ($d in $docs) { $sumLen += $d.WLen }
    $avgdl = $sumLen / $docCount
}
$df = @{}
foreach ($t in $terms) {
    $n = 0
    foreach ($d in $docs) { if ($d.SearchText.Contains($t)) { $n++ } }
    $df[$t] = $n
}
# 只有至少一个主题实体词足够“稀有”（出现在少量节点里）时，才启用实体门槛；泛词查询不受影响
$gateMaxDf = [Math]::Max(3, [Math]::Floor($docCount * 0.15))
$strongTopic = @()
if ($topicTerms.Count -gt 0) {
    $strongTopic = @($topicTerms | Where-Object {
        $tt = $_
        $n = 0
        foreach ($d in $docs) { if ($d.SearchText.Contains($tt)) { $n++ } }
        ($n -gt 0 -and $n -le $gateMaxDf)
    })
}

# 查询别名 -> 项目作用域（self-query / entity-linking 风格）
$aliasOwners = @{}
foreach ($d in $docs) {
    if (-not $d.Owner -or -not $d.Aliases -or @($d.Aliases).Count -eq 0) { continue }
    foreach ($a in @($d.Aliases)) {
        $key = ([string]$a).ToLower()
        if ($key.Length -lt 2) { continue }
        if (-not $aliasOwners.ContainsKey($key)) { $aliasOwners[$key] = New-Object System.Collections.Generic.List[string] }
        if (-not $aliasOwners[$key].Contains($d.Owner)) { $aliasOwners[$key].Add($d.Owner) }
    }
}
$queryLower = $Query.ToLower()
$aliasOwnerList = New-Object System.Collections.Generic.List[string]
foreach ($a in @($aliasOwners.Keys)) {
    $hit = $false
    if ($a -match '^[a-z0-9_-]+$') {
        $pat = '(?i)(^|[^a-z0-9])' + [regex]::Escape($a) + '([^a-z0-9]|$)'
        if ($queryLower -match $pat) { $hit = $true }
    } elseif ($queryLower.Contains($a)) {
        $hit = $true
    }
    if ($hit) {
        foreach ($o in $aliasOwners[$a]) {
            if (-not $aliasOwnerList.Contains($o)) { $aliasOwnerList.Add($o) }
        }
    }
}
# 共享别名（如“静阅”同时指 Spring/Servlet 版）用 context 缩小到一个项目
if ($ContextPath -and $aliasOwnerList.Count -gt 1) {
    $ctxOwners = @($aliasOwnerList | Where-Object { Test-ScopeMatch $ContextPath $_ })
    if ($ctxOwners.Count -gt 0) {
        $aliasOwnerList = New-Object System.Collections.Generic.List[string]
        foreach ($o in $ctxOwners) { $aliasOwnerList.Add($o) }
    }
}
$aliasMode = ($aliasOwnerList.Count -gt 0)
$aliasOwnerSet = @{}
foreach ($o in $aliasOwnerList) { $aliasOwnerSet[$o.ToLower()] = $true }

$results = New-Object System.Collections.Generic.List[object]

foreach ($d in $docs) {
    $semantic = 0.0
    $matchedTerms = New-Object System.Collections.Generic.List[string]
    foreach ($t in $terms) {
        if (-not $t) { continue }
        $idf = [math]::Log(($docCount + 1.0) / ($df[$t] + 1.0)) + 1.0
        $w = 0.0
        if ($d.SearchText.Contains($t)) { $w += 1.0 }
        if ($d.Name.ToLower().Contains($t)) { $w += 2.0 }
        if ($d.Desc.ToLower().Contains($t)) { $w += 1.0 }
        if ($d.AliasText -and $d.AliasText.Contains($t)) { $w += 1.5 }
        if ($w -gt 0) {
            $semantic += $w * $idf
            if (-not $matchedTerms.Contains($t)) { $matchedTerms.Add($t) }
        }
    }

    # 行内共现：统计单行中命中的不同查询词数量，用于识别整句式匹配
    $maxLineMatches = 0
    foreach ($line in $d.Lines) {
        $lineLower = $line.ToLower()
        $lineCount = 0
        foreach ($t in $terms) {
            if ($t -and $lineLower.Contains($t)) { $lineCount++ }
        }
        if ($lineCount -gt $maxLineMatches) { $maxLineMatches = $lineCount }
    }

    $prior = 0.0
    if ($d.Raw -match '重要度[：:]\s*(\d+)') { $prior += [double]$Matches[1] / 10.0 }
    if (-not $ValueWeights -and $d.Raw -match 'salience\s*([0-9.]+)') { $prior += [double]$Matches[1] }
    if ($d.Raw -match '状态[：:]\s*active') { $prior += 0.3 }
    $days = ((Get-Date) - $d.File.LastWriteTime).TotalDays
    $prior += [math]::Exp(-$days / 90) * 0.5
    $valueBoost = 0.0
    if ($ValueWeights) { $valueBoost = (Get-ValuePrior $d.Raw) * $ValueScale }
    $treeBoostValue = 0.0
    if ($TreeBoost -and $indexBoost.Count -gt 0) {
        $relDoc = $d.File.FullName.Substring($mem.Length + 1)
        if ($indexBoost.ContainsKey($relDoc)) { $treeBoostValue = [double]$indexBoost[$relDoc] * $TreeBoostScale }
    }
    $scopeBoostValue = 0.0
    $scopePenaltyValue = 0.0
    $rolePriorValue = 0.0
    if ($aliasMode) {
        if ($d.Owner -and $aliasOwnerSet.ContainsKey($d.Owner.ToLower())) {
            $scopeBoostValue = $ScopeBoost
        } elseif ($d.Owner -and $ScopePenalty -gt 0) {
            $ownerDepth = ($d.Owner -split '\\').Count
            if ($ownerDepth -ge 4) { $scopePenaltyValue = $ScopePenalty }
        }
        if ($RolePrior -gt 0 -and $d.Role) {
            if ($d.Role -eq 'overview') { $rolePriorValue = $RolePrior }
            elseif ($d.Role -eq 'report' -or $d.Role -eq 'test') { $rolePriorValue = -$RolePrior }
        }
    } elseif ($ContextPath -and (Test-ScopeMatch $ContextPath $d.Owner)) {
        $scopeBoostValue = $WeakScopeBoost
    }

    # 稀有查询词覆盖数：用于锚点排序，避免“记忆/系统”这类泛词靠词频压过“演示/视频/风格”这类具体词
    $specificMatches = 0
    $titleDescMatches = 0
    $latinMatches = 0
    $latinTitleMatches = 0
    $titleText = ($d.Name + ' ' + $d.Desc + ' ' + $d.AliasText).ToLower()
    foreach ($t in $terms) {
        if (-not $t) { continue }
        if ($titleText.Contains($t)) { $titleDescMatches++ }
        if ($t -match '^[a-z0-9][a-z0-9_.\-]*$' -and $t.Length -ge 2) {
            if ($titleText.Contains($t)) { $latinTitleMatches++ }
            if ($d.SearchText.Contains($t)) { $latinMatches++ }
        }
        if ($df.ContainsKey($t) -and $df[$t] -gt 0 -and $df[$t] -le $gateMaxDf -and $d.SearchText.Contains($t)) { $specificMatches++ }
    }

    # 严格模式：多词查询要求至少两个词项在同一行共现；默认候选模式不做此过滤
    if ($Strict -and -not $NoLineGate -and @($terms).Count -ge 3 -and $maxLineMatches -lt 2) { continue }

    if ($Scorer -eq 'bm25') {
        $k1 = 1.5
        $b = 0.75
        $bm25 = 0.0
        foreach ($t in $terms) {
            if (-not $t) { continue }
            $dfCount = $df[$t]
            if ($dfCount -le 0) { continue }
            $tf = 3.0 * (Get-TermFreq $d.Name $t) + 2.0 * (Get-TermFreq $d.Desc $t) + (Get-TermFreq $d.Body $t)
            if ($tf -le 0) { continue }
            $idf = [math]::Log(($docCount - $dfCount + 0.5) / ($dfCount + 0.5) + 1.0)
            $denom = $tf + $k1 * (1.0 - $b + $b * ($d.WLen / $avgdl))
            $bm25 += $idf * ($tf * ($k1 + 1.0)) / $denom
        }
        if ($bm25 -le 0) { continue }
        # BM25 为主，先验只占 0.1 倍
        $score = $bm25 + 0.1 * $prior + $valueBoost + $treeBoostValue + $scopeBoostValue - $scopePenaltyValue + $rolePriorValue
        $semanticValue = $bm25
    } else {
        # 自定义打分：语义相关性门控；先验只做小幅加权（与 SCHEMA 的 0.10 一致）
        if ($semantic -le $MinRelevance) { continue }
        $score = $semantic + 0.1 * $prior + $valueBoost + $treeBoostValue + $scopeBoostValue - $scopePenaltyValue + $rolePriorValue
        $semanticValue = $semantic
    }

    $confidence = 'low'
    if (($maxLineMatches -ge 2) -or (@($terms).Count -lt 3)) {
        $confidence = 'high'
    } elseif ($matchedTerms.Count -ge 3) {
        $confidence = 'medium'
    }
    if ($latinMatches -ge 1 -and $matchedTerms.Count -ge 2) { $confidence = 'high' }

    $results.Add([pscustomobject]@{
        Score          = [math]::Round($score, 2)
        Semantic       = [math]::Round($semanticValue, 2)
        MatchedCount   = $matchedTerms.Count
        MaxLineMatches = $maxLineMatches
        SpecificMatches = $specificMatches
        TitleDescMatches = $titleDescMatches
        LatinMatches = $latinMatches
        LatinTitleMatches = $latinTitleMatches
        Confidence     = $confidence
        Matched        = @($matchedTerms)
        Name           = $d.Name
        Path           = $d.File.FullName.Substring($mem.Length + 1)
        Description    = $d.Desc
        Role           = $d.Role
        Scope          = [bool]($scopeBoostValue -gt 0)
        ScopeBoost     = [math]::Round($scopeBoostValue, 2)
        ScopePenalty   = [math]::Round($scopePenaltyValue, 2)
        RolePrior      = [math]::Round($rolePriorValue, 2)
        File           = $d.File
        Body           = $d.Body
    })
}

# 父级摘要（INDEX 行）作为独立候选：RAPTOR collapsed tree 的工程版
# 词面候选已覆盖的节点不重复加；其余按索引行匹配度给一个低分候选，confidence=low
if ($IndexCandidates -and $TreeBoost -and $indexBoost.Count -gt 0) {
    $docByRel = @{}
    foreach ($d in $docs) { $docByRel[$d.File.FullName.Substring($mem.Length + 1)] = $d }
    $existingPaths = @{}
    foreach ($r in $results) { $existingPaths[$r.Path] = $true }
    foreach ($rel in @($indexBoost.Keys)) {
        if ($existingPaths.ContainsKey($rel)) { continue }
        if (-not $docByRel.ContainsKey($rel)) { continue }
        $d = $docByRel[$rel]
        $score = [double]$indexBoost[$rel] * $TreeBoostScale
        if ($score -le 0) { continue }
        $results.Add([pscustomobject]@{
            Score          = [math]::Round($score, 2)
            Semantic       = 0.0
            MatchedCount   = 0
            MaxLineMatches = 0
            Confidence     = 'low'
            Matched        = @()
            Name           = $d.Name
            Path           = $rel
            Description    = $d.Desc
            Role           = $d.Role
            Scope          = $false
            ScopeBoost     = 0.0
            ScopePenalty   = 0.0
            RolePrior      = 0.0
            File           = $d.File
            Body           = $d.Body
        })
        $existingPaths[$rel] = $true
    }
}

$allSorted = @($results | Sort-Object Score -Descending)
$sorted = @($allSorted | Select-Object -First $Top)

# ---- 神经元层 v3：锚点候选（词面/别名 + 实体门槛），图扩散只进补充通道 ----
$anchorPool = @($allSorted)
$entityGateActive = $false
if ($NeuronV3 -and $EntityGate -and $topicTerms.Count -gt 0 -and $strongTopic.Count -gt 0) {
    $gated = New-Object System.Collections.Generic.List[object]
    foreach ($r in $anchorPool) {
        $dd = $null
        if ($docByNameAll.ContainsKey($r.Name.ToLower())) { $dd = $docByNameAll[$r.Name.ToLower()] }
        if (-not $dd) { $gated.Add($r); continue }
        $hitTopic = $false
        foreach ($tt in $topicTerms) {
            if ($dd.SearchText.Contains($tt)) { $hitTopic = $true; break }
        }
        if ($hitTopic) { $gated.Add($r) }
    }
    if ($gated.Count -gt 0) {
        $anchorPool = $gated.ToArray()
        $entityGateActive = $true
    }
}
if ($supersededBy.Count -gt 0) {
    # 已被取代的节点不进入锚点（仍可在 results 里以低分+supersededBy 标记出现）
    $anchorPool = @($anchorPool | Where-Object { -not $supersededBy.ContainsKey(([string]$_.Name).ToLower()) })
}
$anchorPool = @($anchorPool | Sort-Object -Property LatinTitleMatches, LatinMatches, TitleDescMatches, SpecificMatches, Score -Descending)
$anchorSnapshot = @($anchorPool | Select-Object -First ([Math]::Max($AnchorTop, 5)))
$maxAnchorScore = 0.0
foreach ($r in $anchorSnapshot) { if ([double]$r.Score -gt $maxAnchorScore) { $maxAnchorScore = [double]$r.Score } }
if ($maxAnchorScore -le 0) { $maxAnchorScore = 1.0 }
$anchorGap = 1.0
if ($anchorSnapshot.Count -gt 1) {
    $anchorGap = [math]::Round(([double]$anchorSnapshot[0].Score - [double]$anchorSnapshot[1].Score) / $maxAnchorScore, 3)
}
$anchors = New-Object System.Collections.Generic.List[object]
foreach ($a in $anchorSnapshot) {
    $anchors.Add([pscustomobject]@{
        Name           = $a.Name
        Path           = $a.Path
        Score          = $a.Score
        Match          = [math]::Round([double]$a.Score / $maxAnchorScore, 3)
        MatchedCount   = $a.MatchedCount
        MaxLineMatches = $a.MaxLineMatches
        SpecificMatches = $a.SpecificMatches
        TitleDescMatches = $a.TitleDescMatches
        LatinMatches = $a.LatinMatches
        LatinTitleMatches = $a.LatinTitleMatches
        Confidence     = $a.Confidence
        Matched        = @($a.Matched)
        Description    = $a.Description
        Role           = $a.Role
    })
}
$supplements = New-Object System.Collections.Generic.List[object]

# 神经元启发层——解析每条记忆的 synapses/关联，做 1–2 跳扩散激活（按设计默认开启）
if ($Graph -and $allSorted.Count -gt 0) {
    $docByName = @{}
    foreach ($d in $docs) {
        if ($d.Name) { $docByName[$d.Name.ToLower()] = $d }
    }

    # 关系类型化：parent/contains 有向；related/same_as 对称；derived_from/leads_to 有向；
    # contradicts 只标记、不参与正激活。无类型前缀的 [[链接]] 按 related 处理。
    $symmetricTypes = @('related', 'same_as')
    $nonPositiveTypes = @('contradicts')
    $linkPattern = '(?:(parent|contains|related|same_as|derived_from|leads_to|contradicts|supersedes)\s*[:：]?\s*)?\[\[([^\]]+)\]\](?:\s*([0-9.]+))?'
    $headerPattern = '^\s*[-*]?\s*(突触|synapses|关联|关系)\s*[:：]'
    $typedBulletPattern = '^\s*[-*]\s*(parent|contains|related|same_as|derived_from|leads_to|contradicts|supersedes)\s*[:：]'

    $edges = @{}
    foreach ($d in $docs) {
        if (-not $d.Name) { continue }
        $list = New-Object System.Collections.Generic.List[object]
        foreach ($line in ($d.Raw -split "`r?`n")) {
            if ($line -notmatch $headerPattern -and $line -notmatch $typedBulletPattern) { continue }
            foreach ($m in [regex]::Matches($line, $linkPattern, 'IgnoreCase')) {
                $rel = 'related'
                if ($m.Groups[1].Success) { $rel = $m.Groups[1].Value.ToLower() }
                $target = $m.Groups[2].Value.Trim().ToLower()
                if (-not $target -or $target -eq $d.Name.ToLower()) { continue }
                $w = 0.5
                if ($m.Groups[3].Success) {
                    try { $w = [double]$m.Groups[3].Value } catch { $w = 0.5 }
                }
                if ($w -gt 1.0) { $w = 1.0 }
                if ($w -lt 0.0) { $w = 0.0 }
                $list.Add([pscustomobject]@{ Target = $target; Weight = $w; Type = $rel })
            }
        }
        if ($list.Count -gt 0) { $edges[$d.Name.ToLower()] = $list }
    }

    # 同层关联对称：related / same_as 反向补一条同权边（仅在目标节点存在时）
    foreach ($src in @($edges.Keys)) {
        foreach ($e in $edges[$src]) {
            if ($symmetricTypes -notcontains $e.Type) { continue }
            if (-not $docByName.ContainsKey($e.Target)) { continue }
            if (-not $edges.ContainsKey($e.Target)) { $edges[$e.Target] = New-Object System.Collections.Generic.List[object] }
            $rev = $false
            foreach ($re in $edges[$e.Target]) {
                if ($re.Target -eq $src) { $rev = $true; if ($e.Weight -gt $re.Weight) { $re.Weight = $e.Weight }; break }
            }
            if (-not $rev) { $edges[$e.Target].Add([pscustomobject]@{ Target = $src; Weight = $e.Weight; Type = $e.Type }) }
        }
    }

    # 同源重复边去重（保留最大权重）
    foreach ($k in @($edges.Keys)) {
        $map = @{}
        foreach ($e in $edges[$k]) {
            if (-not $map.ContainsKey($e.Target) -or $e.Weight -gt $map[$e.Target].Weight) {
                $map[$e.Target] = [pscustomobject]@{ Weight = $e.Weight; Type = $e.Type }
            }
        }
        $dedup = New-Object System.Collections.Generic.List[object]
        foreach ($t in $map.Keys) { $dedup.Add([pscustomobject]@{ Target = $t; Weight = $map[$t].Weight; Type = $map[$t].Type }) }
        $edges[$k] = $dedup
    }

    # 合并 Hebbian 学习到的关联权重（sidecar，不修改节点文件）
    $learnedPath = Join-Path $mem 'synapses-learned.json'
    if (Test-Path -LiteralPath $learnedPath) {
        try {
            $learned = Get-Content -LiteralPath $learnedPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($le in @($learned)) {
                $s = ([string]$le.source).ToLower()
                $t = ([string]$le.target).ToLower()
                if (-not $s -or -not $t) { continue }
                if (-not $docByName.ContainsKey($s) -or -not $docByName.ContainsKey($t)) { continue }
                $w = [double]$le.weight
                if ($w -gt 1.0) { $w = 1.0 }
                if ($w -le 0) { continue }
                # 共激活本身对称：sidecar 只存一个方向，检索时补成双向
                $dirs = @(
                    [pscustomobject]@{ S = $s; T = $t },
                    [pscustomobject]@{ S = $t; T = $s }
                )
                foreach ($dir in $dirs) {
                    if (-not $edges.ContainsKey($dir.S)) { $edges[$dir.S] = New-Object System.Collections.Generic.List[object] }
                    $found = $false
                    foreach ($e in $edges[$dir.S]) {
                        if ($e.Target -eq $dir.T) {
                            if ($w -gt $e.Weight) { $e.Weight = $w }
                            $found = $true
                            break
                        }
                    }
                    if (-not $found) { $edges[$dir.S].Add([pscustomobject]@{ Target = $dir.T; Weight = $w; Type = 'related' }) }
                }
            }
        } catch { }
    }

    # ---- v3：以锚点为重启点的 PPR，只产“补充候选”，不改锚点排名 ----
    if ($NeuronV3 -and $anchors.Count -gt 0) {
        $seedList = @($anchors | Select-Object -First ([Math]::Max(1, $AnchorTop)))
        $seedNames = New-Object System.Collections.Generic.List[string]
        $seedWeights = @{}
        $sumSeedScore = 0.0
        foreach ($s in $seedList) { $sumSeedScore += [double]$s.Score }
        if ($sumSeedScore -le 0) { $sumSeedScore = 1.0 }
        foreach ($s in $seedList) {
            $sk = ([string]$s.Name).ToLower()
            if (-not $docByName.ContainsKey($sk)) { continue }
            if (-not $seedNames.Contains($sk)) {
                $seedNames.Add($sk)
                $seedWeights[$sk] = [double]$s.Score / $sumSeedScore
            }
        }

        $typeMul = @{ 'same_as' = 0.9; 'parent' = 0.8; 'contains' = 0.8; 'related' = 0.6; 'derived_from' = 0.5; 'leads_to' = 0.5; 'caused_by' = 0.5; 'supersedes' = 0.2; 'contradicts' = 0.0 }
        $adj = @{}
        foreach ($src in @($edges.Keys)) {
            $elist = New-Object System.Collections.Generic.List[object]
            foreach ($e in $edges[$src]) {
                if (-not $docByName.ContainsKey($e.Target)) { continue }
                $mul = 0.6
                if ($typeMul.ContainsKey($e.Type)) { $mul = [double]$typeMul[$e.Type] }
                if ($mul -le 0) { continue }
                $wEdge = [double]$e.Weight * $mul
                if ($wEdge -gt 1.0) { $wEdge = 1.0 }
                if ($wEdge -le 0) { continue }
                $elist.Add([pscustomobject]@{ Target = $e.Target; Weight = $wEdge; Type = $e.Type })
            }
            if ($elist.Count -gt 0) { $adj[$src] = $elist }
        }

        if ($seedNames.Count -gt 0 -and $adj.Count -gt 0) {
            $outSum = @{}
            foreach ($k in @($adj.Keys)) {
                $s = 0.0
                foreach ($e in $adj[$k]) { $s += [double]$e.Weight }
                $outSum[$k] = $s
            }
            $pNow = @{}
            foreach ($sk in $seedNames) { $pNow[$sk] = [double]$seedWeights[$sk] }
            for ($it = 0; $it -lt $PPRIterations; $it++) {
                $pNext = @{}
                foreach ($sk in $seedNames) { $pNext[$sk] = (1.0 - $PPRRestart) * [double]$seedWeights[$sk] }
                foreach ($src in @($adj.Keys)) {
                    $ps = 0.0
                    if ($pNow.ContainsKey($src)) { $ps = [double]$pNow[$src] }
                    if ($ps -le 0) { continue }
                    $denom = [double]$outSum[$src]
                    if ($denom -le 0) { continue }
                    foreach ($e in $adj[$src]) {
                        $add = $PPRRestart * $ps * ([double]$e.Weight / $denom)
                        if (-not $pNext.ContainsKey($e.Target)) { $pNext[$e.Target] = 0.0 }
                        $pNext[$e.Target] = [double]$pNext[$e.Target] + $add
                    }
                }
                $pNow = $pNext
            }

            $seedSet = @{}
            foreach ($sk in $seedNames) { $seedSet[$sk] = $true }
            $seenSupp = @{}
            foreach ($k in @($pNow.Keys)) {
                if ($seedSet.ContainsKey($k)) { continue }
                if ($supersededBy.ContainsKey($k)) { continue }
                if (-not $docByName.ContainsKey($k)) { continue }
                $act = [double]$pNow[$k]
                if ($act -lt $SupplementMinActivation) { continue }
                $via = ''
                foreach ($sk in $seedNames) {
                    if (-not $adj.ContainsKey($sk)) { continue }
                    foreach ($e in $adj[$sk]) {
                        if ($e.Target -eq $k) { $via = ("{0} --{1}--> {2}" -f $sk, $e.Type, $k); break }
                    }
                    if ($via) { break }
                }
                if (-not $via) { $via = 'ppr(2-hop)' }
                $dd = $docByName[$k]
                $conf = 'low'
                if ($act -ge 0.25) { $conf = 'high' } elseif ($act -ge 0.1) { $conf = 'medium' }
                $supplements.Add([pscustomobject]@{
                    Name = $dd.Name; Path = $dd.Rel; Activation = [math]::Round($act, 3); Via = $via; Confidence = $conf; Role = $dd.Role; Description = $dd.Desc
                })
                $seenSupp[$k] = $true
            }

            # 项目级 hub 补充：锚点属于 projects\<name>\ 时，保证同项目 overview 进入补充池
            $siblingCount = 0
            foreach ($sk in $seedNames) {
                $sd = $docByName[$sk]
                if (-not $sd) { continue }
                $rel = [string]$sd.File.FullName.Substring($mem.Length + 1)
                $mProj = [regex]::Match($rel, '^projects\\([^\\]+)\\')
                if (-not $mProj.Success) { continue }
                $proj = $mProj.Groups[1].Value
                $hub = $null
                foreach ($d in $docs) {
                    $drel = [string]$d.File.FullName.Substring($mem.Length + 1)
                    if ($drel -ieq ("projects\{0}\overview.md" -f $proj)) { $hub = $d; break }
                }
                if (-not $hub) { continue }
                $hk = $hub.Name.ToLower()
                if (-not $seedSet.ContainsKey($hk) -and $docByName.ContainsKey($hk)) {
                    $existing = @($supplements | Where-Object { $_.Name -ieq $hub.Name } | Select-Object -First 1)
                    if ($existing.Count -gt 0) {
                        if ([double]$existing[0].Activation -lt 0.25) {
                            $existing[0].Activation = 0.25
                            $existing[0].Via = ("{0} --project-overview--> {1}" -f $sk, $hk)
                            $existing[0].Confidence = 'high'
                        }
                    } elseif (-not $seenSupp.ContainsKey($hk)) {
                        $supplements.Add([pscustomobject]@{
                            Name = $hub.Name; Path = $hub.Rel; Activation = 0.25; Via = ("{0} --project-overview--> {1}" -f $sk, $hk); Confidence = 'high'; Role = $hub.Role; Description = $hub.Desc
                        })
                    }
                    $seenSupp[$hk] = $true
                }

                # 同项目兄弟节点（规则/历史/文档等）作为低权重补充，最多 2 个（跨锚点合计）
                foreach ($d in $docs) {
                    if ($siblingCount -ge 2) { break }
                    $drel = [string]$d.File.FullName.Substring($mem.Length + 1)
                    $prefix = "projects\{0}\" -f $proj
                    if (-not $drel.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
                    $bk = $d.Name.ToLower()
                    if ($seedSet.ContainsKey($bk) -and $bk -eq $hk) { continue }
                    if ($supersededBy.ContainsKey($bk)) { continue }
                    $existing = @($supplements | Where-Object { $_.Name -ieq $d.Name } | Select-Object -First 1)
                    if ($existing.Count -gt 0) {
                        if ([double]$existing[0].Activation -lt 0.12) {
                            $existing[0].Activation = 0.12
                            $existing[0].Via = ("{0} --project-sibling--> {1}" -f $sk, $bk)
                            $existing[0].Confidence = 'medium'
                        }
                        $seenSupp[$bk] = $true
                        continue
                    }
                    if ($seenSupp.ContainsKey($bk)) { continue }
                    $supplements.Add([pscustomobject]@{
                        Name = $d.Name; Path = $d.Rel; Activation = 0.12; Via = ("{0} --project-sibling--> {1}" -f $sk, $bk); Confidence = 'medium'; Role = $d.Role; Description = $d.Desc
                    })
                    $seenSupp[$bk] = $true
                    $siblingCount++
                }
            }

            $supplements = @($supplements | Sort-Object Activation -Descending | Select-Object -First $SupplementTop)
        }
    }

    $scoreMap = @{}
    foreach ($r in $allSorted) { $scoreMap[$r.Name.ToLower()] = $r }
    $maxScore = [double]$allSorted[0].Score
    if ($maxScore -le 0) { $maxScore = 1.0 }
    $seeds = @($allSorted | Select-Object -First ([Math]::Max(1, $GraphSeeds)))
    $seedKeys = @{}
    $frontier = @{}
    foreach ($seed in $seeds) {
        $key = $seed.Name.ToLower()
        if (-not $edges.ContainsKey($key)) { continue }
        $seedKeys[$key] = $true
        $act = [double]$seed.Score / $maxScore
        if ($act -ge $GraphMinActivation) { $frontier[$key] = $act }
    }

    # 扩散激活：1–2 跳，逐跳衰减，阈值 + 扇出限制
    $activation = @{}
    for ($hop = 0; $hop -lt $GraphHops; $hop++) {
        $next = @{}
        foreach ($src in @($frontier.Keys)) {
            $act = [double]$frontier[$src]
            if ($act -lt $GraphMinActivation) { continue }
            if (-not $edges.ContainsKey($src)) { continue }
            $fan = [Math]::Max(1, $edges[$src].Count)
            $fanFactor = 1.0
            if ($GraphFanPenalty -gt 0) { $fanFactor = [Math]::Max(0.0, 1.0 - $GraphFanPenalty * [Math]::Log($fan)) }
            $out = @($edges[$src] | Sort-Object Weight -Descending | Select-Object -First $GraphFanout)
            foreach ($e in $out) {
                if (-not $docByName.ContainsKey($e.Target)) { continue }
                if ($seedKeys.ContainsKey($e.Target)) { continue }
                if ($nonPositiveTypes -contains $e.Type) { continue }
                $add = $act * [double]$e.Weight * $GraphDecay * $fanFactor
                if ($add -lt $GraphMinActivation) { continue }
                if (-not $next.ContainsKey($e.Target)) { $next[$e.Target] = 0.0 }
                if ($GraphCombine -eq 'max') {
                    if ($add -gt $next[$e.Target]) { $next[$e.Target] = $add }
                } elseif ($GraphCombine -eq 'noisyor') {
                    $next[$e.Target] = 1.0 - (1.0 - $next[$e.Target]) * (1.0 - $add)
                } else {
                    $next[$e.Target] += $add
                }
            }
        }
        foreach ($k in @($next.Keys)) {
            if (-not $activation.ContainsKey($k)) { $activation[$k] = 0.0 }
            $activation[$k] += $next[$k]
        }
        $frontier = $next
        if ($frontier.Count -eq 0) { break }
    }

    foreach ($name in @($activation.Keys)) {
        $add = [double]$activation[$name]
        if ($add -lt $GraphMinActivation) { continue }
        if ($scoreMap.ContainsKey($name)) {
            $obj = $scoreMap[$name]
            $obj.Score = [math]::Round([double]$obj.Score + $add, 2)
        } else {
            $d = $docByName[$name]
            $r = [pscustomobject]@{
                Score          = [math]::Round($add, 2)
                Semantic       = 0.0
                MatchedCount   = 0
                MaxLineMatches = 0
                Confidence     = 'low'
                Matched        = @()
                Name           = $d.Name
                Path           = $d.File.FullName.Substring($mem.Length + 1)
                Description    = $d.Desc
                Role           = $d.Role
                Scope          = $false
                ScopeBoost     = 0.0
                ScopePenalty   = 0.0
                RolePrior      = 0.0
                File           = $d.File
                Body           = $d.Body
            }
            $results.Add($r)
            $scoreMap[$name] = $r
        }
    }

    $allSorted = @($results | Sort-Object Score -Descending)
    $sorted = @($allSorted | Select-Object -First $Top)
}

# v3.1 时效/冲突：superseded 结果降权（在 results JSON 里用 supersededBy/contradicts 字段标注）
if ($supersededBy.Count -gt 0) {
    foreach ($r in $results) {
        $rk = ([string]$r.Name).ToLower()
        if ($supersededBy.ContainsKey($rk)) {
            $r.Score = [math]::Round([double]$r.Score * 0.35, 2)
        }
    }
    $allSorted = @($results | Sort-Object Score -Descending)
    $sorted = @($allSorted | Select-Object -First $Top)
}

# 可选：对词面召回的候选池做本地 embedding 重排（只重排，不扩展召回）
if ($Rerank -and $allSorted.Count -gt 0) {
    $candCount = [Math]::Max($Top, $RerankCandidates)
    $cand = @($allSorted | Select-Object -First $candCount)

    $needIdx = New-Object System.Collections.Generic.List[int]
    $needTexts = New-Object System.Collections.Generic.List[string]
    $vectors = @{}
    for ($i = 0; $i -lt $cand.Count; $i++) {
        $key = Get-EmbeddingCacheKey $cand[$i]
        $v = Read-EmbeddingCache $key
        if ($null -eq $v) {
            $needIdx.Add($i)
            $needTexts.Add((Get-EmbeddingText $cand[$i]))
        } else {
            $vectors[$i] = $v
        }
    }

    $toEmbed = New-Object System.Collections.Generic.List[string]
    $toEmbed.Add($Query)
    foreach ($t in $needTexts) { $toEmbed.Add($t) }
    $emb = Get-Embeddings $toEmbed.ToArray()
    $queryVec = [double[]]$emb[0]
    for ($j = 0; $j -lt $needIdx.Count; $j++) {
        $i = $needIdx[$j]
        $vec = [double[]]$emb[$j + 1]
        $vectors[$i] = $vec
        Write-EmbeddingCache (Get-EmbeddingCacheKey $cand[$i]) $vec
    }

    $lexScores = @($cand | ForEach-Object { [double]$_.Score })
    $minLex = ($lexScores | Measure-Object -Minimum).Minimum
    $maxLex = ($lexScores | Measure-Object -Maximum).Maximum
    for ($i = 0; $i -lt $cand.Count; $i++) {
        $sim = Get-Cosine $queryVec ([double[]]$vectors[$i])
        if ($maxLex -gt $minLex) {
            $normLex = ([double]$cand[$i].Score - $minLex) / ($maxLex - $minLex)
        } else {
            $normLex = 1.0
        }
        if ($RerankBlend -gt 0) {
            $final = (1.0 - $RerankBlend) * $normLex + $RerankBlend * $sim
        } else {
            $final = $sim
        }
        $cand[$i] | Add-Member -NotePropertyName RerankSimilarity -NotePropertyValue ([math]::Round($sim, 4)) -Force
        $cand[$i] | Add-Member -NotePropertyName RerankScore -NotePropertyValue ([math]::Round($final, 4)) -Force
    }

    $reranked = @($cand | Sort-Object -Property @{ Expression = 'RerankScore'; Descending = $true }, @{ Expression = 'Score'; Descending = $true })
    $sorted = @($reranked | Select-Object -First $Top)
}

if ($Json) {
    [ordered]@{
        query        = $Query
        context      = $ContextPath
        useAliases   = [bool]$UseAliases
        termCount    = @($terms).Count
        scopeBoost   = $ScopeBoost
        scopePenalty = $ScopePenalty
        rolePrior    = $RolePrior
        anchorGap    = $anchorGap
        entityGate   = [bool]$entityGateActive
        topicTerms   = @($topicTerms)
        anchors = @($anchors | ForEach-Object {
            [ordered]@{
                name           = $_.Name
                path           = $_.Path
                score          = $_.Score
                match          = $_.Match
                matchedCount   = $_.MatchedCount
                maxLineMatches = $_.MaxLineMatches
                specificMatches = $_.SpecificMatches
                titleDescMatches = $_.TitleDescMatches
                latinMatches = $_.LatinMatches
                latinTitleMatches = $_.LatinTitleMatches
                confidence     = $_.Confidence
                role           = $_.Role
                matched        = @($_.Matched)
                description    = $_.Description
            }
        })
        supplements = @($supplements | ForEach-Object {
            [ordered]@{
                name        = $_.Name
                path        = $_.Path
                activation  = $_.Activation
                via         = $_.Via
                confidence  = $_.Confidence
                role        = $_.Role
                description = $_.Description
            }
        })
        results = @($sorted | ForEach-Object {
            $item = [ordered]@{
                name         = $_.Name
                path         = $_.Path
                score        = $_.Score
                semantic       = $_.Semantic
                matchedCount   = $_.MatchedCount
                maxLineMatches = $_.MaxLineMatches
                specificMatches = $_.SpecificMatches
                titleDescMatches = $_.TitleDescMatches
                latinMatches = $_.LatinMatches
                latinTitleMatches = $_.LatinTitleMatches
                confidence     = $_.Confidence
                role           = $_.Role
                scope          = [bool]($_.Scope)
                scopeBoost     = $_.ScopeBoost
                scopePenalty   = $_.ScopePenalty
                rolePrior      = $_.RolePrior
                matched        = @($_.Matched)
                supersededBy   = [string]$(if ($supersededBy.ContainsKey(([string]$_.Name).ToLower())) { $supersededBy[([string]$_.Name).ToLower()] } else { '' })
                contradicts    = @(if ($contradictMap.ContainsKey(([string]$_.Name).ToLower())) { $contradictMap[([string]$_.Name).ToLower()] } else { @() })
                description  = $_.Description
            }
            if ($Rerank) {
                $item['similarity'] = $_.RerankSimilarity
                $item['rerankScore'] = $_.RerankScore
            }
            $item
        })
    } | ConvertTo-Json -Depth 5
} elseif ($sorted.Count -gt 0) {
    if ($Rerank) {
        $sorted | Select-Object Score, @{ Name = 'Sim'; Expression = { $_.RerankSimilarity } }, Name, Path, Confidence, Description | Format-Table -AutoSize | Out-String -Width 200
    } else {
        $sorted | Select-Object Score, Name, Path, Confidence, Description | Format-Table -AutoSize | Out-String -Width 200
    }
} else {
    Write-Output '无匹配记忆'
}

if (-not $NoLog) {
    try {
        $privateMode = Test-Path -LiteralPath (Join-Path $mem '.private-mode')
        $q = [string]$Query
        if ($privateMode) {
            $q = '[已隐藏]'
        } else {
            $q = [regex]::Replace($q, 'sk-[A-Za-z0-9]{16,}', 'sk-***')
            $q = [regex]::Replace($q, '(?i)Bearer\s+[A-Za-z0-9._\-]{8,}', 'Bearer ***')
            $q = [regex]::Replace($q, '(?i)(password|passwd|pwd|api[_-]?key|auth[_-]?token)\s*[:=]\s*[^\s,;]+', '$1=***')
            if ($q.Length -gt 500) { $q = $q.Substring(0, 500) + '…' }
        }

        $entry = [ordered]@{
            time       = (Get-Date).ToString('s')
            query      = $q
            private    = $privateMode
            root       = $mem
            top        = $Top
            scorer     = $Scorer
            strict     = [bool]$Strict
            graph      = [bool]$Graph
            rerank     = [bool]$Rerank
            elapsedMs  = $retrievalSw.ElapsedMilliseconds
            resultCount = @($sorted).Count
            anchors    = @(if ($privateMode) { @() } else {
                $anchors | ForEach-Object { [ordered]@{ name = $_.Name; path = $_.Path; score = $_.Score; match = $_.Match } }
            })
            supplements = @(if ($privateMode) { @() } else {
                $supplements | ForEach-Object { [ordered]@{ name = $_.Name; path = $_.Path; activation = $_.Activation; via = $_.Via } }
            })
            results    = @(if ($privateMode) { @() } else {
                $sorted | ForEach-Object {
                    [ordered]@{ name = $_.Name; path = $_.Path; score = $_.Score; confidence = $_.Confidence }
                }
            })
        } | ConvertTo-Json -Compress -Depth 5

        $logDir = Join-Path $mem 'logs'
        New-Item -ItemType Directory -Force -Path $logDir | Out-Null
        $logPath = Join-Path $logDir ("retrieval-{0}.jsonl" -f (Get-Date).ToString('yyyy-MM-dd'))
        [IO.File]::AppendAllText($logPath, $entry + "`n", (New-Object Text.UTF8Encoding($false)))

        # 日志轮换：只保留最近 30 天
        $old = Get-ChildItem -LiteralPath $logDir -Filter 'retrieval-*.jsonl' -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -Skip 30
        foreach ($f in $old) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
    } catch { }
}
