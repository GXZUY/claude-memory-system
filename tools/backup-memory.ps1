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
$zipItem = Get-Item -LiteralPath $zip -ErrorAction SilentlyContinue
if (-not $zipItem -or $zipItem.Length -le 0) {
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    throw "备份失败：生成的 zip 为空（$zip）"
}

# 清理历史空包，避免占用 Keep 名额
Get-ChildItem -LiteralPath $backupDir -Filter 'memory-*.zip' -File | Where-Object { $_.Length -le 0 } | ForEach-Object {
    Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue
}

$old = Get-ChildItem -LiteralPath $backupDir -Filter 'memory-*.zip' -File |
    Sort-Object LastWriteTime -Descending |
    Select-Object -Skip $Keep
foreach ($f in $old) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
}

Write-Output "备份完成：$zip"
Write-Output "大小：$([math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 2)) MB"
