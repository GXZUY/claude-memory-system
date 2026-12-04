param(
    [switch]$On,
    [switch]$Off,
    [switch]$Status,
    [string]$AddTopic,
    [string]$RemoveTopic,
    [switch]$ListTopics,
    [string]$Root = (Join-Path $env:USERPROFILE '.claude\memory')
)

$ErrorActionPreference = 'Stop'
$mem = $Root
$flag = Join-Path $mem '.private-mode'
$topicFile = Join-Path $mem 'private-topics.json'

function Read-Topics {
    if (-not (Test-Path -LiteralPath $topicFile)) { return @() }
    try {
        $v = Get-Content -LiteralPath $topicFile -Raw -Encoding UTF8 | ConvertFrom-Json
        return @($v | ForEach-Object { [string]$_ } | Where-Object { $_ })
    } catch { return @() }
}

function Write-Topics([string[]]$topics) {
    $arr = @($topics | Where-Object { $_ })
    $json = '[' + (($arr | ForEach-Object { $_ | ConvertTo-Json -Compress }) -join ',') + ']'
    [IO.File]::WriteAllText($topicFile, $json, (New-Object Text.UTF8Encoding($false)))
}

if ($On) {
    [IO.File]::WriteAllText($flag, "enabled $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')", (New-Object Text.UTF8Encoding($false)))
    Write-Output '私人模式已开启：本次会话结束时只归档元数据，不保存对话内容。'
}
if ($Off) {
    Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
    Write-Output '私人模式已关闭。'
}
if ($AddTopic) {
    $topics = @(Read-Topics)
    if ($topics -notcontains $AddTopic) { $topics += $AddTopic }
    Write-Topics $topics
    Write-Output "已加入敏感主题：$AddTopic（归档时会替换为 [已隐藏]）"
}
if ($RemoveTopic) {
    $topics = @(Read-Topics | Where-Object { $_ -ne $RemoveTopic })
    Write-Topics $topics
    Write-Output "已移除敏感主题：$RemoveTopic"
}
if ($ListTopics -or (-not $On -and -not $Off -and -not $AddTopic -and -not $RemoveTopic)) {
    $state = if (Test-Path -LiteralPath $flag) { 'on' } else { 'off' }
    $topics = @(Read-Topics)
    Write-Output "私人模式：$state"
    if ($topics.Count -eq 0) {
        Write-Output '敏感主题：无'
    } else {
        Write-Output ('敏感主题：' + ($topics -join '、'))
    }
}

exit 0
