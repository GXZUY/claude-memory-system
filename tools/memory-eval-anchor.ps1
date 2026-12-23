param(
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory'),
    [string]$CasesFile = '',
    [switch]$Json
)

# Anchor + supplement evaluation (v3). Positive cases require at least one expected anchor
# in the injected top-2 anchors and all expected supplements in the supplement list.
$ErrorActionPreference = 'Stop'
$toolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $CasesFile) { $CasesFile = Join-Path $toolDir 'memory-eval-anchor.json' }
$retriever = Join-Path $toolDir 'memory-retrieve.ps1'
$data = Get-Content -LiteralPath $CasesFile -Raw -Encoding UTF8 | ConvertFrom-Json

function Match-Node($items, [string]$expected) {
    foreach ($it in @($items)) {
        if ([string]$it.name -ieq $expected) { return $true }
        if ([string]$it.path -ieq $expected) { return $true }
    }
    return $false
}

$rows = @()
$anchorHit = 0
$suppNeed = 0
$suppHit = 0
$negPass = 0
$negTotal = 0
foreach ($case in @($data.cases)) {
    $raw = & $retriever -Query ([string]$case.query) -Top 3 -Root $Root -Json -UseAliases -NoLog -AnchorTop 2 -SupplementTop 4
    $r = $raw | ConvertFrom-Json
    $anchors = @($r.anchors | Where-Object { ([double]$_.score -ge 7.5) -and ([double]$_.match -ge 0.25) -and ([string]$_.confidence -eq 'high') -and ([int]$_.matchedCount -ge 2) } | Select-Object -First 3)
    $supps = @($r.supplements | Where-Object { [double]$_.activation -ge 0.07 })
    $anchorNames = @($anchors | ForEach-Object { $_.name }) -join ' | '
    $suppNames = @($supps | ForEach-Object { $_.name }) -join ' | '
    $okAnchor = $true
    $okSupp = $true
    $okForbid = $true
    if ([bool]$case.negative) {
        $negTotal++
        $okAnchor = ($anchors.Count -eq 0)
        if ($okAnchor) { $negPass++ }
    } else {
        $okAnchor = $false
        foreach ($exp in @($case.expectAnchors)) { if (Match-Node $anchors $exp) { $okAnchor = $true; break } }
        foreach ($bad in @($case.forbidAnchors)) { if (Match-Node $anchors $bad) { $okForbid = $false; break } }
        if ($okAnchor -and $okForbid) { $anchorHit++ }
        $exps = @($case.expectSupplements)
        if ($exps.Count -gt 0) {
            $suppNeed++
            foreach ($exp in $exps) { if (-not (Match-Node $supps $exp)) { $okSupp = $false } }
            if ($okSupp) { $suppHit++ }
        }
    }
    $rows += [pscustomobject]@{
        Id = $case.id
        Query = $case.query
        Anchors = $anchorNames
        Supplements = $suppNames
        AnchorOK = ($okAnchor -and $okForbid)
        SuppOK = if ($suppNeed -gt 0 -and @($case.expectSupplements).Count -gt 0) { $okSupp } else { $true }
        Pass = ($okAnchor -and $okForbid -and $okSupp)
    }
}

if ($Json) {
    [ordered]@{
        anchorHit = $anchorHit
        positive = @($data.cases | Where-Object { -not $_.negative }).Count
        supplementHit = $suppHit
        supplementNeed = $suppNeed
        negativePass = $negPass
        negativeTotal = $negTotal
        rows = @($rows)
    } | ConvertTo-Json -Depth 6
    exit 0
}

$rows | Format-Table -AutoSize | Out-String -Width 260
"anchorHit=$anchorHit / $(@($data.cases | Where-Object { -not $_.negative }).Count)"
"supplementHit=$suppHit / $suppNeed"
"negativePass=$negPass / $negTotal"