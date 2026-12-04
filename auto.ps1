param(
    [Parameter(Mandatory = $true)][string]$Message,
    [string]$Context = '',
    [string]$Title = '',
    [switch]$Farewell
)

# 端到端：一句话 → 模型判断 → 发文字，按节奏挑一条合适的配表情
# 节奏：随机每 1~5 条文字配 1 次表情；在这几条里挑情绪最明确的那句来配

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$replyScript = Join-Path $root 'reply.ps1'
$sendScript = Join-Path $root 'send.ps1'
$stateFile = Join-Path $root 'state.json'

if (Test-Path $stateFile) {
    $state = Get-Content $stateFile -Raw -Encoding UTF8 | ConvertFrom-Json
} else {
    $state = [pscustomobject]@{ sinceSticker = 0; threshold = (Get-Random -Minimum 1 -Maximum 6); pendingMood = ''; pendingText = '' }
}
if (-not ($state.PSObject.Properties.Name -contains 'pendingMood')) {
    $state | Add-Member -NotePropertyName pendingMood -NotePropertyValue '' -Force
    $state | Add-Member -NotePropertyName pendingText -NotePropertyValue '' -Force
}

Write-Host "收到: $Message"

$out = & $replyScript -Message $Message -Context $Context -Farewell:$Farewell
if (-not $out) { Write-Host "模型未产出，放弃"; exit 0 }
try { $r = $out | ConvertFrom-Json } catch { Write-Host "解析失败: $out"; exit 1 }

$text = "$($r.text)".Trim()
$mood = "$($r.mood)".Trim()
if ($text -eq '') { Write-Host "判断为不该回，跳过"; exit 0 }

# 收尾告别：只发文字，不配表情包
if ($Farewell) {
    Write-Host "决定（收尾）: text='$text'"
    Add-Content -Path (Join-Path $root '代回记录.txt') -Value ((Get-Date -Format 'MM-dd HH:mm') + '|' + $Title + '|' + $Message + '|' + $text) -Encoding UTF8
    & $sendScript -Text $text
    exit 0
}

# 文字里已经带了微信表情码（[旺柴] 这种），就不额外甩表情包，避免重复表达；
# 同时把节奏重置，因为这次已经"配过表情"了
if ($text -match '\[[^\]]{1,6}\]') {
    $state.sinceSticker = 0
    $state.threshold = Get-Random -Minimum 1 -Maximum 6
    $state.pendingMood = ''
    $state.pendingText = ''
    Write-Host "决定: text='$text' 已含表情码，不再配表情包（节奏重置）"
    $state | ConvertTo-Json -Compress | Set-Content -Path $stateFile -Encoding UTF8
    & $sendScript -Text $text
    exit 0
}

# 有情绪的就记成候选，后面配表情时从这里挑
if ($mood -ne '') {
    $state.pendingMood = $mood
    $state.pendingText = $text
}

$state.sinceSticker = [int]$state.sinceSticker + 1
$sendMood = ''

if (([int]$state.sinceSticker -ge [int]$state.threshold) -and ($state.pendingMood -ne '')) {
    $sendMood = $state.pendingMood
    Write-Host ("决定: text='{0}' → 配表情 '{1}'（取自「{2}」，本轮共 {3} 条）" -f $text, $sendMood, $state.pendingText, $state.sinceSticker)
    $state.sinceSticker = 0
    $state.threshold = Get-Random -Minimum 1 -Maximum 6
    $state.pendingMood = ''
    $state.pendingText = ''
} else {
    Write-Host ("决定: text='{0}' 不配表情（{1}/{2}，候选={3}）" -f $text, $state.sinceSticker, $state.threshold, $(if ($state.pendingMood) { $state.pendingMood } else { '无' }))
}

Add-Content -Path (Join-Path $root '代回记录.txt') -Value ((Get-Date -Format 'MM-dd HH:mm') + '|' + $Title + '|' + $Message + '|' + $text) -Encoding UTF8
$state | ConvertTo-Json -Compress | Set-Content -Path $stateFile -Encoding UTF8

$sendParams = @{ Text = $text }
if ($sendMood -ne '') { $sendParams['Mood'] = $sendMood }
& $sendScript @sendParams
