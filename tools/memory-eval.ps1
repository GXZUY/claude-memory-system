param(
    [int]$Top = 3,
    [string]$CasesFile = '',
    [ValidateSet('custom', 'bm25')][string]$Scorer = 'custom',
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [string]$ContextPath = '',
    [ValidateRange(0.0, 10.0)][double]$ScopeBoost = 6.0,
    [ValidateRange(0.0, 10.0)][double]$WeakScopeBoost = 3.5,
    [ValidateRange(0.0, 10.0)][double]$ScopePenalty = 3.0,
    [ValidateRange(0.0, 10.0)][double]$RolePrior = 3.0,
    [switch]$Strict,
    [switch]$UseAliases,
    [switch]$NoLineGate,
    [switch]$Rerank,
    [int]$RerankCandidates = 12,
    [ValidateRange(0.0, 1.0)][double]$RerankBlend = 0,
    [string]$EmbedModel = 'bge-m3',
    [string]$OllamaHost = 'http://127.0.0.1:11434',
    [bool]$Graph = $true,
    [int]$GraphSeeds = 8,
    [ValidateRange(1, 2)][int]$GraphHops = 1,
    [int]$GraphFanout = 8,
    [ValidateRange(0.0, 1.0)][double]$GraphMinActivation = 0.02,
    [ValidateRange(0.0, 1.0)][double]$GraphDecay = 0.3,
    [ValidateRange(0.0, 1.0)][double]$GraphFanPenalty = 0.05,
    [ValidateSet('sum', 'max', 'noisyor')][string]$GraphCombine = 'max',
    [bool]$ValueWeights = $true,
    [ValidateRange(0.0, 2.0)][double]$ValueScale = 0.3,
    [bool]$TreeBoost = $true,
    [ValidateRange(0.0, 2.0)][double]$TreeBoostScale = 0.3,
    [bool]$IndexCandidates = $true
)

$ErrorActionPreference = 'Stop'
$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$retriever = Join-Path $scriptDir 'memory-retrieve.ps1'
if (-not $CasesFile) { $CasesFile = Join-Path $scriptDir 'memory-eval-cases.json' }

$jsonText = [IO.File]::ReadAllText($CasesFile, [Text.Encoding]::UTF8)
$cases = $jsonText | ConvertFrom-Json

function Invoke-Retrieve([string]$q, [string]$ctx = '') {
    $raw = & $retriever -Query $q -Top $Top -NoLog -Json -Root $Root -Scorer $Scorer -Strict:$Strict -UseAliases:$UseAliases -NoLineGate:$NoLineGate `
        -Rerank:$Rerank -RerankCandidates $RerankCandidates -RerankBlend $RerankBlend -EmbedModel $EmbedModel -OllamaHost $OllamaHost `
        -Graph:$Graph -GraphSeeds $GraphSeeds -GraphHops $GraphHops -GraphFanout $GraphFanout -GraphMinActivation $GraphMinActivation -GraphDecay $GraphDecay -GraphFanPenalty $GraphFanPenalty -GraphCombine $GraphCombine `
        -ValueWeights:$ValueWeights -ValueScale $ValueScale -TreeBoost:$TreeBoost -TreeBoostScale $TreeBoostScale -IndexCandidates:$IndexCandidates -ContextPath $ctx -ScopeBoost $ScopeBoost -WeakScopeBoost $WeakScopeBoost -ScopePenalty $ScopePenalty -RolePrior $RolePrior
    return ($raw | ConvertFrom-Json)
}

Write-Output ("root={0} scorer={1} strict={2} rerank={3} candidates={4} blend={5}" -f $Root, $Scorer, $Strict, $Rerank, $RerankCandidates, $RerankBlend)

$rows = @()
$top1 = 0
$top2 = 0
$mrr = 0.0

foreach ($case in $cases.positives) {
    $ctx = [string]$case.context
    if (-not $ctx) { $ctx = $ContextPath }
    $r = Invoke-Retrieve $case.query $ctx
    $names = @($r.results | ForEach-Object { $_.name })
    $rank = 0
    for ($i = 0; $i -lt $names.Count; $i++) {
        if ($case.expect -contains $names[$i]) { $rank = $i + 1; break }
    }
    if ($rank -eq 1) { $top1++ }
    if ($rank -ge 1 -and $rank -le 2) { $top2++ }
    if ($rank -ge 1) { $mrr += 1.0 / $rank }

    $topName = ''
    $topScore = 0
    $topConf = ''
    $topSim = ''
    if ($names.Count -gt 0) {
        $topName = $names[0]
        $topScore = $r.results[0].score
        $topConf = $r.results[0].confidence
        if ($r.results[0].PSObject.Properties.Name -contains 'similarity') { $topSim = $r.results[0].similarity }
    }
    $hit = 'N'
    if ($rank -ge 1 -and $rank -le 2) { $hit = 'Y' }
    $rankText = 'miss'
    if ($rank -gt 0) { $rankText = $rank }

    $rows += [pscustomobject]@{
        Id         = $case.id
        Query      = $case.query
        Expect     = ($case.expect -join '/')
        Top1       = $topName
        Rank       = $rankText
        Top2Hit    = $hit
        Confidence = $topConf
        Score      = $topScore
        Sim        = $topSim
    }
}

$negRows = @()
$falseRecall = 0
foreach ($q in $cases.negatives) {
    $r = Invoke-Retrieve $q
    $results = @($r.results)
    if ($results.Count -gt 0) { $falseRecall++ }
    $topName = ''
    $topScore = 0
    $topConf = ''
    if ($results.Count -gt 0) {
        $topName = $results[0].name
        $topScore = $results[0].score
        $topConf = $results[0].confidence
    }
    $negRows += [pscustomobject]@{
        Query      = $q
        Hits       = $results.Count
        Top1       = $topName
        Confidence = $topConf
        Score      = $topScore
    }
}

$hardCases = @()
if ($cases.PSObject.Properties.Name -contains 'hardNegatives') { $hardCases = @($cases.hardNegatives) }

$hardRows = @()
$hardFalseRecall = 0
foreach ($q in $hardCases) {
    $r = Invoke-Retrieve $q
    $results = @($r.results)
    if ($results.Count -gt 0) { $hardFalseRecall++ }
    $topName = ''
    $topScore = 0
    $topConf = ''
    if ($results.Count -gt 0) {
        $topName = $results[0].name
        $topScore = $results[0].score
        $topConf = $results[0].confidence
    }
    $hardRows += [pscustomobject]@{
        Query      = $q
        Hits       = $results.Count
        Top1       = $topName
        Confidence = $topConf
        Score      = $topScore
    }
}

Write-Output '=== Positive ==='
$rows | Format-Table -AutoSize | Out-String -Width 200
Write-Output '=== Negative ==='
$negRows | Format-Table -AutoSize | Out-String -Width 200
if ($hardRows.Count -gt 0) {
    Write-Output '=== Hard Negative ==='
    $hardRows | Format-Table -AutoSize | Out-String -Width 200
}
Write-Output '=== Summary ==='
$posCount = @($cases.positives).Count
$negCount = @($cases.negatives).Count
Write-Output ("positive={0} top1={1}/{0} ({2:N1}%) top2={3}/{0} ({4:N1}%) mrr={5:N3}" -f $posCount, $top1, (100.0 * $top1 / $posCount), $top2, (100.0 * $top2 / $posCount), ($mrr / $posCount))
Write-Output ("negative={0} falseRecall={1}/{0}" -f $negCount, $falseRecall)
if ($hardRows.Count -gt 0) {
    Write-Output ("hardNegative={0} falseRecall={1}/{0}" -f $hardRows.Count, $hardFalseRecall)
}
