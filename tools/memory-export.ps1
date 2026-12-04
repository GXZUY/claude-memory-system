param(
    [string]$Output = '',
    [switch]$IncludeSessions,
    [switch]$IncludeBackups,
    [switch]$IncludeTools,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
if (-not $Output) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $Output = Join-Path $mem "backups\memory-export-$stamp.zip"
}
$outDir = Split-Path -Parent $Output
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }

$exclude = @('backups')
$items = Get-ChildItem -LiteralPath $mem -Force | Where-Object { $exclude -notcontains $_.Name }
if (-not $IncludeSessions) { $items = $items | Where-Object { $_.Name -ne 'sessions' } }
if (-not $IncludeBackups) { $items = $items | Where-Object { $_.Name -ne 'backups' } }
if (-not $IncludeTools) { $items = $items | Where-Object { $_.Name -ne 'tools' } }

$paths = @($items | ForEach-Object { $_.FullName })
if ($paths.Count -eq 0) { throw '没有可导出的内容' }
Compress-Archive -Path $paths -DestinationPath $Output -CompressionLevel Optimal -Force
$size = [math]::Round((Get-Item -LiteralPath $Output).Length / 1MB, 2)
Write-Output "导出完成：$Output（$size MB，$($paths.Count) 个顶层条目）"
