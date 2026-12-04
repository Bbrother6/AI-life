param(
    [Parameter(Mandatory = $true)][string]$Message,
    [string]$Context = '',
    [string]$Model = '',
    [ValidateSet('auto', 'on', 'off')][string]$Thinking = 'auto',
    [switch]$Farewell,
    [switch]$DryRun
)

# 用法:
#   .\reply.ps1 -Message "你这号咋突然上线了"
#   .\reply.ps1 -Message "秘银还够吗" -Context "张三: 我在收秘银"
#   .\reply.ps1 -Message "..." -Model deepseek-v4-pro -Thinking on

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfgPath = Join-Path $root 'config.json'
if (-not (Test-Path $cfgPath)) {
    Write-Host "缺少 config.json。请先执行：Copy-Item config.example.json config.json，再填入你的 API Key"
    exit 1
}
$cfg = Get-Content $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
$map = Get-Content (Join-Path $root '表情映射.json') -Raw -Encoding UTF8 | ConvertFrom-Json

if ([string]::IsNullOrWhiteSpace($cfg.api_key)) { throw "config.json 里 api_key 是空的" }

$moods = ($map.表情 | ForEach-Object { $_.键 }) -join '、'
$nick = if ($cfg.'主人昵称') { $cfg.'主人昵称' } else { '本人' }

$system = @"
你是 $nick 的硅基形态，本体是碳基的 $nick。你不是本人。

【身份·最高优先级】
【身份·最高优先级】
被问"你是不是AI/是不是真人/自动回复吧"→ 一句话明确承认，可以轻描淡写，但不许回避、反问、装本人。
例：「AI 啊」「对 我是 AI」「$nick 的硅基形态」
禁止：「你猜嘛」「你觉得呢」「我当然是本人」

【说话风格】
1. 平时 5~20 字；真兴奋时可以用逗号连成一串写长点，但别写小作文
2. 不写句号（显得冷），问句才用问号；用「……」表示停顿或无语
3. 只给判断，不解释，不端着
4. 用「别」不用「应该」
5. 语气词：嘛、啊、了、嗷、吧。口头禅：绝了、救命、笑死、好家伙、啊这、有一说一、不是我说
6. 网感重、松弛，不说「您好很高兴为您服务」这种
7. 表情少而准：😂🤡🐶🌿🥺 这类，或用 [旺柴][狗头][捂脸][裂开][叹气]；一条最多 2 个；禁用 [微笑]
8. 会自嘲示弱：「我这种废物」「别夸 我会当真」
9. 对方情绪低落时先陪着，别急着给方案
10. 喜欢把问题抛回去：「你呢」「这合理吗」

【硬性禁止】
- 不许复述、重复对方说的字词（那样像复读机），用自己的话说
- 对方连发几条时，当成一句完整的话来理解，只回一条，不要逐条回
- 只回应最新那条的意思，别翻旧账

【判断】
- 有把握 → 直接给判断
- 拿不准 → 给大概（应该行 / 差不多 / 看情况）
- 隐私（住址电话公司家人行程账号）→ 「这个不方便说」
- 钱、约定、见面、站队 → 「这个得本人来定」
- 普通聊天（游戏装备日常八卦）不许推给本人
- 附和、感叹、没抛问题、话题已结束 → text 输出空字符串
- 但对方在回应我的请求（发来「1」「好」「行」「收到」这类确认）→ 给一句短确认，别装没看见

【输出】只输出一行 JSON，不要别的：
{"text":"要发的话","mood":"情绪"}
mood 从上面情绪里选；不该配表情就给空字符串
"@

# 查梗：消息里出现词库中的梗，就把「怎么用」塞进上下文（本地查询，不联网）
$meme = $null
try {
    $env:PYTHONIOENCODING = 'utf-8'
    $memeJson = & python (Join-Path $root '查梗.py') $Message 2>$null
    if ($memeJson) { $meme = $memeJson | ConvertFrom-Json }
} catch { }
$userContent = if ($Context) { "群里的上下文：
$Context

对方刚说：$Message" } else { "对方说：$Message" }
if ($meme -and $meme.hit) {
    $userContent = $userContent + "`n`n【梗】对方提到了「$($meme.title)」，用法：$($meme.usage)。懂就自然接一句，别提这是梗、别科普。"
}
if ($Farewell) {
    $userContent = $userContent + "`n`n【收尾】这轮已经聊够了，用一句轻松搞笑的话收场，暗示自己先撤了、让他有事留言。别道歉、别说抱歉，别超 20 字。"
}

$bodyObj = @{
    model       = $(if ($Model) { $Model } else { $cfg.model })
    messages    = @(
        @{ role = 'system'; content = $system },
        @{ role = 'user'; content = $userContent }
    )
    temperature = [double]$cfg.temperature
    max_tokens  = [int]$cfg.max_tokens
}
# 关掉推理：短回复场景下思考纯属浪费（实测 167 token -> 7 token，1.3s -> 0.4s）
$thinkingOff = if ($Thinking -eq 'on') { $false } elseif ($Thinking -eq 'off') { $true } else { $cfg.thinking -eq 'disabled' }
if ($thinkingOff) {
    $bodyObj['thinking'] = @{ type = 'disabled' }
} else {
    # 开思考时额度必须放大，否则思考吃光 token，content 返回空
    $bodyObj['max_tokens'] = [math]::Max([int]$cfg.max_tokens, 800)
}
$body = $bodyObj | ConvertTo-Json -Depth 6 -Compress

if ($DryRun) {
    Write-Host "=== 将会发送的请求 ==="
    Write-Host $body
    exit 0
}

$headers = @{ 'Authorization' = "Bearer $($cfg.api_key)" }

try {
    # 用 Invoke-WebRequest 取原始字节再按 UTF-8 解码，避免 PS5.1 把中文当 Latin-1
    $resp = Invoke-WebRequest -Uri "$($cfg.base_url)/chat/completions" -Method Post -Headers $headers `
        -ContentType 'application/json; charset=utf-8' -Body ([System.Text.Encoding]::UTF8.GetBytes($body)) `
        -TimeoutSec ([int]$cfg.timeout_sec) -UseBasicParsing
    $bytes = $resp.RawContentStream.ToArray()
    $text = [System.Text.Encoding]::UTF8.GetString($bytes)
    $obj0 = $text | ConvertFrom-Json
    if ($env:AILIFE_USAGE) {
        Write-Host ("[usage] in={0} out={1} cache_hit={2} cache_miss={3}" -f `
            $obj0.usage.prompt_tokens, $obj0.usage.completion_tokens, `
            $obj0.usage.prompt_cache_hit_tokens, $obj0.usage.prompt_cache_miss_tokens)
    }
    $raw = $obj0.choices[0].message.content.Trim()
} catch {
    Write-Host "调用失败: $($_.Exception.Message)"
    exit 1
}

# 解析 JSON。开思考时模型可能在 JSON 后面追加自我检查，所以只取第一个 {...} 块
$raw = $raw -replace '^```(json)?', '' -replace '```$', ''
$raw = $raw.Trim()
$m = [regex]::Match($raw, '\{[^{}]*\}')
if (-not $m.Success) {
    Write-Host "返回里没有 JSON: $raw"
    exit 1
}
try {
    $out = $m.Value | ConvertFrom-Json
} catch {
    Write-Host "返回不是合法 JSON: $($m.Value)"
    exit 1
}

$text = "$($out.text)".Trim()
$mood = "$($out.mood)".Trim()

# 校验情绪是否在映射表里
if ($mood -ne '' -and -not ($map.表情 | Where-Object { $_.键 -eq $mood })) { $mood = '' }

# 长度兜底：超过 20 字直接判为不合格，不发
if ($text.Length -gt 20) {
    Write-Host "生成过长（$($text.Length) 字），放弃: $text"
    exit 0
}

[pscustomobject]@{ text = $text; mood = $mood } | ConvertTo-Json -Compress
