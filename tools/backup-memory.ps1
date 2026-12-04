param(
    [int]$Keep = 10,
    [switch]$IncludeSessions,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$backupDir = Join-Path $mem 'backups'
New-Item -ItemType Directory -Force -Path $backupDir | Out-Null

$items = Get-ChildItem -LiteralPath $mem -Force | Where-Object {
    $_.Name -notin @('backups', 'tools', 'LINT-REPORT.md')
}
if (-not $IncludeSessions) {
    $items = $items | Where-Object { $_.Name -ne 'sessions' }
}

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$zip = Join-Path $backupDir "memory-$stamp.zip"
Compress-Archive -Path ($items | ForEach-Object { $_.FullName }) -DestinationPath $zip -CompressionLevel Optimal -Force

$old = Get-ChildItem -LiteralPath $backupDir -Filter 'memory-*.zip' -File |
    Sort-Object LastWriteTime -Descending |
    Select-Object -Skip $Keep
foreach ($f in $old) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
}

Write-Output "备份完成：$zip"
Write-Output "大小：$([math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 2)) MB"
