param(
    [string]$AddFile = '',
    [string]$AddText = '',
    [string]$Source = 'untrusted',
    [switch]$List,
    [string]$Remove = '',
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$quarantine = Join-Path $mem 'quarantine'
New-Item -ItemType Directory -Force -Path $quarantine | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

if ($AddFile) {
    if (-not (Test-Path -LiteralPath $AddFile)) { throw "文件不存在：$AddFile" }
    $leaf = Split-Path -Leaf $AddFile
    $dest = Join-Path $quarantine ("$stamp-$leaf")
    Copy-Item -LiteralPath $AddFile -Destination $dest -Force
    $header = "<!-- quarantine | source=$Source | added=$((Get-Date).ToString('s')) | original=$AddFile -->`n"
    $ext = [IO.Path]::GetExtension($dest).ToLower()
    if ($ext -in @('.md', '.txt', '.json', '.csv', '.log')) {
        $content = [IO.File]::ReadAllText($dest, [Text.Encoding]::UTF8)
        [IO.File]::WriteAllText($dest, $header + $content, (New-Object Text.UTF8Encoding($false)))
    } else {
        [IO.File]::AppendAllText((Join-Path $quarantine 'QUARANTINE-LOG.md'), "- $((Get-Date).ToString('s')) | file | $leaf | source=$Source | 原路径=$AddFile`n", (New-Object Text.UTF8Encoding($false)))
    }
    Write-Output "已隔离：$dest"
    Write-Output "注意：隔离区不参与检索；确认可信后需人工审阅并手动移入对应域。"
}
elseif ($AddText) {
    $dest = Join-Path $quarantine ("$stamp-manual.md")
    $content = "<!-- quarantine | source=$Source | added=$((Get-Date).ToString('s')) -->`n`n# 隔离内容`n`n$AddText`n"
    [IO.File]::WriteAllText($dest, $content, (New-Object Text.UTF8Encoding($false)))
    Write-Output "已隔离文本：$dest"
    Write-Output "注意：隔离区不参与检索；确认可信后需人工审阅并手动移入对应域。"
}
elseif ($List) {
    $items = @(Get-ChildItem -LiteralPath $quarantine -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($items.Count -eq 0) {
        Write-Output '隔离区为空。'
    } else {
        Write-Output "隔离区：$($items.Count) 个文件"
        $items | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize | Out-String -Width 160
    }
}
elseif ($Remove) {
    $target = Get-ChildItem -LiteralPath $quarantine -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq $Remove } | Select-Object -First 1
    if (-not $target) { throw "隔离区找不到：$Remove" }
    Remove-Item -LiteralPath $target.FullName -Force
    [IO.File]::AppendAllText((Join-Path $quarantine 'DELETIONS.md'), "- $((Get-Date).ToString('s')) | removed | $Remove`n", (New-Object Text.UTF8Encoding($false)))
    Write-Output "已删除隔离文件：$Remove（审计写入 quarantine/DELETIONS.md）"
}
else {
    Write-Output '用法：-AddFile <路径> | -AddText <文本> | -List | -Remove <文件名>；可加 -Source <来源>。'
}
