param(
    [int]$GateSeconds = 300,        # 消息到达后等多久才回
    [int]$IdleSeconds = 300,        # 电脑空闲多久才动手
    [int]$ActionIdleSeconds = 180,  # 电脑空闲多久才允许动鼠标
    [int]$StaleSeconds = 7200,      # 超过多久作废
    [int]$MaxReplies = 20,          # 单个会话最多回几条（到顶前一句道别）
    [string]$StartTime = '07:00',
    [string]$EndTime = '24:00',
    [switch]$Test,
    [switch]$NoSend,
    [int]$Seconds = 0,              # 0 = 一直跑
    [int]$AssumeIdle = 0,           # 测试用：假装已经空闲这么久
    [int]$AwayMinutes = 20          # 离开多久回来就出报告
)

# 微信 AI 分身主循环
#   1) 看左侧聊天图标上的红点
#   2) 有红点 → 点输入框；红点没了说明就是当前会话
#   3) 没没 → 双击图标 → 滚到顶 → 在列表里找红点那一行 → 点开（找不到点首行，最多两次）
#   4) 读标题判断私聊/群聊，群聊必须 @主人昵称
#   5) 读最后一条 → 黑名单/广告过滤 → 进队列
#   6) 门控到期 → 核对标题 → 生成 → 发送（到上限前一句道别）

$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$autoScript = Join-Path $root 'auto.ps1'
if ($Test) { $GateSeconds = 15; $IdleSeconds = 5 }

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Runtime.WindowsRuntime
[Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
[Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime] | Out-Null
[Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
[Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime] | Out-Null

Add-Type -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
public class App {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO li);
    [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);
    [DllImport("kernel32.dll")] public static extern uint GetTickCount();
    [DllImport("shell32.dll")] public static extern int SHQueryUserNotificationState(out int state);
    [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    public static void Restore(IntPtr h) { if (IsIconic(h)) ShowWindow(h, 9); }
    public static void Minimize(IntPtr h) { ShowWindow(h, 6); }
    [DllImport("user32.dll")] public static extern IntPtr FindWindow(string c, string n);
    // 扫任务栏，看微信图标的底色是否变红。返回偏红像素数；-1 表示没找到图标
    public static int TaskbarPink() {
        IntPtr tb = FindWindow("Shell_TrayWnd", null);
        if (tb == IntPtr.Zero) return -1;
        RECT r; GetWindowRect(tb, out r);
        int w = r.Right - r.Left, ht = r.Bottom - r.Top;
        using (Bitmap b = new Bitmap(w, ht)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(r.Left, r.Top, 0, 0, new Size(w, ht));
            int minX = w, maxX = -1, minY = ht, maxY = -1;
            for (int x = 0; x < w; x += 2)
                for (int y = 0; y < ht; y += 2) {
                    Color c = b.GetPixel(x, y);
                    if (Math.Abs(c.R - 7) < 30 && Math.Abs(c.G - 193) < 30 && Math.Abs(c.B - 96) < 30) {
                        if (x < minX) minX = x; if (x > maxX) maxX = x;
                        if (y < minY) minY = y; if (y > maxY) maxY = y;
                    }
                }
            if (maxX < 0) return -1;
            int cx = (minX + maxX) / 2, cy = (minY + maxY) / 2, rad = 22, pink = 0;
            for (int x = Math.Max(0, cx - rad); x <= Math.Min(w - 1, cx + rad); x++)
                for (int y = Math.Max(0, cy - rad); y <= Math.Min(ht - 1, cy + rad); y++) {
                    Color c = b.GetPixel(x, y);
                    bool isGreen = Math.Abs(c.R - 7) < 40 && Math.Abs(c.G - 193) < 40;
                    bool isWhite = c.R > 200 && c.G > 200 && c.B > 200;
                    if (!isGreen && !isWhite && c.R > 170 && (c.R - c.G) > 25 && (c.R - c.B) > 25) pink++;
                }
            return pink;
        }
    }    public static int Quns() { int s; SHQueryUserNotificationState(out s); return s; }
    public static bool ForeFullscreen() {
        IntPtr h = GetForegroundWindow();
        if (h == IntPtr.Zero) return false;
        RECT r; GetWindowRect(h, out r);
        return (r.Left <= 0 && r.Top <= 0 && r.Right >= GetSystemMetrics(0) && r.Bottom >= GetSystemMetrics(1));
    }
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint a);
    public static bool PointOn(IntPtr h, int x, int y) {
        POINT p; p.X = x; p.Y = y;
        IntPtr w = WindowFromPoint(p);
        return w != IntPtr.Zero && GetAncestor(w, 2) == h;
    }
    public struct RECT { public int Left, Top, Right, Bottom; }
    public struct POINT { public int X; public int Y; }
    public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }

    public static IntPtr Find() {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h)) return true;
            RECT r; GetWindowRect(h, out r);
            if (!IsIconic(h) && (r.Right - r.Left < 600)) return true;
            var c = new StringBuilder(256); GetClassName(h, c, 256);
            if (c.ToString().IndexOf("Qt51514") < 0) return true;
            found = h; return false;
        }, IntPtr.Zero);
        return found;
    }
    static DateTime _lastSelf = DateTime.MinValue;
    static void MarkSelf() { _lastSelf = DateTime.Now; }
    public static bool UserActive() {
        LASTINPUTINFO li = new LASTINPUTINFO();
        li.cbSize = (uint)Marshal.SizeOf(li);
        if (!GetLastInputInfo(ref li)) return false;
        uint nowT = (uint)Environment.TickCount;
        double idle = (nowT - li.dwTime) / 1000.0;
        double since = (_lastSelf == DateTime.MinValue) ? 9999 : (DateTime.Now - _lastSelf).TotalSeconds;
        return (idle < since - 0.3) && (idle < 3.0);
    }
    public static void Click(int x, int y) {
        MarkSelf();
        SetCursorPos(x, y); System.Threading.Thread.Sleep(170);
        mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(80);
        mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
    }
    public static void DblClick(int x, int y) {
        Click(x, y); System.Threading.Thread.Sleep(60);
        mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(60);
        mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
    }
    public static void Wheel(int delta) { MarkSelf(); mouse_event(0x0800, 0, 0, (uint)delta, IntPtr.Zero); }
    public static int[] RGB(int x, int y) {
        using (Bitmap b = new Bitmap(1, 1)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, new Size(1, 1));
            Color c = b.GetPixel(0, 0);
            return new int[]{ c.R, c.G, c.B };
        }
    }
    public static string CursorKey() { POINT p; GetCursorPos(out p); return p.X + "," + p.Y; }
    public static IntPtr Fore() { return GetForegroundWindow(); }
    public static int[] SaveCursor() { POINT p; GetCursorPos(out p); return new int[]{ p.X, p.Y }; }
    public static void RestoreCursor(int x, int y) { SetCursorPos(x, y); }
    public static int RedPixels(int x, int y, int w, int ht) {
        using (Bitmap b = new Bitmap(w, ht)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            int n = 0;
            for (int yy = 0; yy < ht; yy += 2)
                for (int xx = 0; xx < w; xx += 2) {
                    Color c = b.GetPixel(xx, yy);
                    if (c.R > 180 && c.G < 100 && c.B < 100) n++;
                }
            return n;
        }
    }
    public static void KeepAwake() { SetThreadExecutionState(0x80000000 | 0x00000001 | 0x00000002); }
    public static int Idle() {
        LASTINPUTINFO li = new LASTINPUTINFO();
        li.cbSize = (uint)Marshal.SizeOf(li);
        if (!GetLastInputInfo(ref li)) return 0;
        uint nowU = GetTickCount();
        return (int)((nowU - li.dwTime) / 1000);
    }
    public static string Grab(int x, int y, int w, int ht, string p) {
        using (Bitmap b = new Bitmap(w, ht)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            b.Save(p, ImageFormat.Png);
        }
        return "ok";
    }
}
"@ -ReferencedAssemblies System.Drawing

[void][App]::SetProcessDpiAwarenessContext([IntPtr](-4))
$h = [App]::Find()
if ($h -eq [IntPtr]::Zero) { Write-Host "找不到微信窗口"; exit 1 }

$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
function Await($op, $t) {
    $m = $asTaskGeneric.MakeGenericMethod($t); $task = $m.Invoke($null, @($op))
    $task.Wait(-1) | Out-Null; $task.Result
}
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('zh-Hans-CN'))
$tmp = Join-Path $env:TEMP ("run_{0}.png" -f (Get-Random))

function Flat([string]$s) { return ($s -replace '(?<=[\u4e00-\u9fff])\s+(?=[\u4e00-\u9fff])', '').Trim() }

function Get-Rect {
    $r = New-Object App+RECT
    [void][App]::GetWindowRect($h, [ref]$r)
    return $r
}

function Ocr-Shot($x, $y, $w, $ht) {
    [void][App]::Grab($x, $y, $w, $ht, $tmp)
    $fs = [System.IO.File]::OpenRead($tmp)
    $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($fs)
    $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bmp = Await ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $fs.Dispose()
    return Await ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
}

function Safe-ClickPx($r, $offX, $fy, $label) {
    # 横向用固定像素（左侧栏宽度不随窗口缩放），纵向用比例
    if ([App]::UserActive()) { Write-Host "[让路] 你在操作，这次不动鼠标"; return $false }
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    $x = $r.Left + $offX
    $y = $r.Top + [int]($ht * $fy)
    if (-not [App]::PointOn($h, $x, $y)) {
        [void][App]::SetForegroundWindow($h)
        Start-Sleep -Milliseconds 400
        if (-not [App]::PointOn($h, $x, $y)) { Write-Host "[挡住] $label 那个点不属于微信，跳过"; return $false }
    }
    [App]::Click($x, $y)
    return $true
}
function Safe-Click($r, $fx, $fy, $label) {
    if ([App]::UserActive()) { Write-Host "[让路] 你在操作，这次不动鼠标"; return $false }
    # 只有确认这个点属于微信才点，否则先抬窗口再试，仍不行就放弃
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    $x = $r.Left + [int]($w * $fx)
    $y = $r.Top + [int]($ht * $fy)
    if (-not [App]::PointOn($h, $x, $y)) {
        [void][App]::SetForegroundWindow($h)
        Start-Sleep -Milliseconds 400
        if (-not [App]::PointOn($h, $x, $y)) {
            Write-Host "[挡住] $label 那个点不属于微信，跳过不点"
            return $false
        }
    }
    [App]::Click($x, $y)
    return $true
}
function Count-Red($r) {
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    if ($w -lt 300 -or $ht -lt 300) { return 0 }
    return [App]::RedPixels(($r.Left + 40), ($r.Top + [int]($ht*0.100)), 48, 48)
}

function Get-Title($r) {
    # 窗口刚恢复时可能还没画完，读不到就再试
    for ($i = 0; $i -lt 3; $i++) {
        $v = Get-TitleOnce $r
        if ($v) { return $v }
        Start-Sleep -Milliseconds 400
    }
    return ""
}

function Get-TitleOnce($r) {
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    $x = $r.Left + [int]($w*0.32); $y = $r.Top + [int]($ht*0.040)
    $cw = [int]($w*0.46); $ch = [int]($ht*0.040)
    $src = New-Object System.Drawing.Bitmap($cw, $ch)
    $g = [System.Drawing.Graphics]::FromImage($src)
    $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size($cw, $ch)))
    $g.Dispose()
    $dst = New-Object System.Drawing.Bitmap(($cw*2), ($ch*2))
    $g2 = [System.Drawing.Graphics]::FromImage($dst)
    $g2.InterpolationMode = 'HighQualityBicubic'
    $g2.DrawImage($src, 0, 0, $dst.Width, $dst.Height)
    $g2.Dispose()
    $dst.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png)
    $dst.Dispose(); $src.Dispose()
    $fs = [System.IO.File]::OpenRead($tmp)
    $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($fs)
    $dec = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bmp = Await ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $fs.Dispose()
    $res = Await ($engine.RecognizeAsync($bmp)) ([Windows.Media.Ocr.OcrResult])
    if ($null -eq $res -or $null -eq $res.Lines -or $res.Lines.Count -eq 0) { return "" }
    return Flat "$($res.Lines[0].Text)"
}

function Find-RedRow($r) {
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    if ($w -lt 300 -or $ht -lt 300) { return $null }
    $x0 = $r.Left + [int]($w*0.02); $y0 = $r.Top + [int]($ht*0.06)
    $xw = [int]($w*0.28); $yh = [int]($ht*0.88)
    $bmp = New-Object System.Drawing.Bitmap($xw, $yh)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x0, $y0, 0, 0, (New-Object System.Drawing.Size($xw, $yh)))
    $g.Dispose()
    $rows = @{}
    for ($yy = 0; $yy -lt $yh; $yy += 2) {
        $cnt = 0
        for ($xx = 0; $xx -lt $xw; $xx += 2) {
            $c = $bmp.GetPixel($xx, $yy)
            if ($c.R -gt 180 -and $c.G -lt 100 -and $c.B -lt 100) { $cnt++ }
        }
        if ($cnt -ge 3) { $rows[$yy] = $cnt }
    }
    $bmp.Dispose()
    if ($rows.Count -eq 0) { return $null }
    $first = ($rows.Keys | Sort-Object)[0]
    return $y0 + $first + 8
}

function Read-Last($r) {
    $w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
    $x = $r.Left + [int]($w*0.32); $y = $r.Top + [int]($ht*0.06)
    $cw = [int]($w*0.66); $ch = [int]($ht*0.80)
    $res = Ocr-Shot $x $y $cw $ch
    if ($null -eq $res -or $null -eq $res.Lines) { return $null }
    $last = $null
    foreach ($l in $res.Lines) {
        $w0 = @($l.Words)[0]; $bb = $w0.BoundingRect
        $t = Flat "$($l.Text)"
        if ($t.Length -lt 1) { continue }
        $bare = $t -replace '\s', ''
        if ($bare -match '^\d{1,2}[:：]\d{2}$') { continue }
        if ($bare -match '^\d{1,2}\D\d{2}$') { continue }
        if ($bare -match '^(星期|周)[一二三四五六日天]$') { continue }
        if ($t -match '年|月|日|昨天|星期|今天') { continue }
        if ($t -match '撤回了一条消息|拍了拍|加入了群聊|退出了群聊|修改群名|邀请') { continue }
        if ($t -match '直播|关注|推荐|订阅|展开全部|查看更多|收起|加载中') { continue }
        # 去掉数字和标点后剩不下字的，基本都是时间戳，跳过
        if (($t -replace '[\d\s:：\.．,，]+', '').Length -le 1) { continue }
        $right = [int]$bb.X + [int]$bb.Width
        # 自己发的是绿气泡，别人是白/灰气泡——取文字左侧的气泡底色判断
        $px = [int]($x + $bb.X) - 6
        $py = [int]($y + $bb.Y) + [int]($bb.Height / 2)
        $rgb = [App]::RGB($px, $py)
        $isSelf = ($rgb[1] -gt 140 -and $rgb[1] -gt $rgb[0] -and $rgb[1] -gt $rgb[2])
        $cand = [pscustomobject]@{ Text = $t; Self = $isSelf; Y = [int]$bb.Y }
        if (-not $last -or $cand.Y -gt $last.Y) { $last = $cand }
    }
    return $last
}

function New-Report {
    $repFile = Join-Path $root '代回记录.txt'
    $grpFile = Join-Path $root '群消息记录.txt'
    $outTxt = Join-Path $root '早报.txt'
    $outHtml = Join-Path $root '早报.html'

    $reps = @()
    if (Test-Path $repFile) { $reps = @(Get-Content $repFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }
    $grps = @()
    if (Test-Path $grpFile) { $grps = @(Get-Content $grpFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' }) }

    # 什么都没发生就不打扰
    if ($reps.Count -eq 0 -and $grps.Count -eq 0) { return $false }

    $sb = New-Object System.Text.StringBuilder
    if ($reps.Count -gt 0) {
        [void]$sb.AppendLine('=== 我代你回的 ===')
        [void]$sb.AppendLine('')
        $byChat = @{}
        foreach ($l in $reps) {
            $q = $l -split '\|'
            if ($q.Count -lt 4) { continue }
            $k = if ($q[1]) { $q[1] } else { '(未知会话)' }
            if (-not $byChat.ContainsKey($k)) { $byChat[$k] = @() }
            $byChat[$k] += [pscustomobject]@{ 时间 = $q[0]; 对方 = $q[2]; 回复 = $q[3] }
        }
        foreach ($k in $byChat.Keys) {
            [void]$sb.AppendLine("【$k】")
            foreach ($m in $byChat[$k]) {
                [void]$sb.AppendLine("  $($m.时间)  对方：$($m.对方)")
                [void]$sb.AppendLine("              我回：$($m.回复)")
            }
            [void]$sb.AppendLine('')
        }
    } else {
        [void]$sb.AppendLine('这次没有任何人私聊你、群里也没人 @你，我一句话都没回。')
        [void]$sb.AppendLine('')
    }

    if ($grps.Count -gt 0) {
        [void]$sb.AppendLine('=== 群里有动静（我没回）===')
        [void]$sb.AppendLine('')
        $byGroup = @{}
        foreach ($l in $grps) {
            $q = $l -split '\|'
            if ($q.Count -lt 3) { continue }
            $k = $q[1]
            if (-not $byGroup.ContainsKey($k)) { $byGroup[$k] = @() }
            $byGroup[$k] += [pscustomobject]@{ 时间 = $q[0]; 内容 = $q[2] }
        }
        foreach ($k in ($byGroup.Keys | Sort-Object { -$byGroup[$_].Count })) {
            $f = $byGroup[$k][0].时间
            $l2 = $byGroup[$k][-1].时间
            [void]$sb.AppendLine("【$k】$($byGroup[$k].Count) 条　$f ~ $l2")
        }
        [void]$sb.AppendLine('')
    }

    $head = if ($reps.Count -gt 0) { 'AI 分身 · 代回记录' } else { 'AI 分身 · 群消息汇总' }
    $summary = "生成于 $((Get-Date).ToString('yyyy-MM-dd HH:mm'))　代回 $($reps.Count) 条　群消息 $($grps.Count) 条"
    [System.IO.File]::WriteAllText($outTxt, ($head + "`r`n" + $summary + "`r`n`r`n" + $sb.ToString()), (New-Object System.Text.UTF8Encoding($true)))

    # 网页版
    $body = New-Object System.Text.StringBuilder
    if ($reps.Count -gt 0) {
        foreach ($k in $byChat.Keys) {
            [void]$body.AppendLine("<div class='chat'><h2>$k</h2>")
            foreach ($m in $byChat[$k]) {
                [void]$body.AppendLine("<div class='row'><div class='t'>$($m.时间)</div><div class='m'><div class='in'>$($m.对方)</div><div class='out'>$($m.回复)</div></div></div>")
            }
            [void]$body.AppendLine('</div>')
        }
    }
    if ($grps.Count -gt 0) {
        foreach ($k in ($byGroup.Keys | Sort-Object { -$byGroup[$_].Count })) {
            $f = $byGroup[$k][0].时间
            $l2 = $byGroup[$k][-1].时间
            [void]$body.AppendLine("<div class='chat grp'><h2>$k <span class='cnt'>$($byGroup[$k].Count) 条</span></h2><div class='span'>$f ~ $l2</div></div>")
        }
    }
    $page = @"
<!doctype html><meta charset='utf-8'>
<title>$head</title>
<style>
body{margin:0;padding:28px 32px;background:#f6f7f9;font:15px/1.7 "Microsoft YaHei UI",system-ui;color:#222}
h1{font-size:20px;margin:0 0 4px}
.sub{color:#888;font-size:13px;margin-bottom:22px}
.chat{background:#fff;border-radius:12px;padding:16px 20px;margin-bottom:16px;box-shadow:0 1px 3px rgba(0,0,0,.06)}
.chat h2{font-size:15px;margin:0 0 10px;color:#07c160}
.chat.grp h2{color:#666}
.cnt{color:#aaa;font-weight:400;font-size:13px}`r`n.span{color:#999;font-size:13px}
.row{display:flex;gap:14px;padding:7px 0;border-top:1px solid #f0f1f3}
.row:first-of-type{border-top:0}
.t{color:#999;font-size:13px;width:82px;flex:none;padding-top:2px}
.in{color:#333}
.out{color:#07a352;margin-top:2px}
.out:before{content:"我回：";color:#bbb}
</style>
<h1>$head</h1>
<div class='sub'>$summary</div>
$($body.ToString())
"@
    [System.IO.File]::WriteAllText($outHtml, $page, (New-Object System.Text.UTF8Encoding($true)))

    Remove-Item $repFile, $grpFile -Force -ErrorAction SilentlyContinue
    return $true
}

function Test-IsGroup($title) {
    $t2 = ($title -replace '\s', '')
    return ($t2 -match '[（(]\d+[)）]')
}

function Test-ShouldReply($title, $text) {
    $t2 = ($title -replace '\s', '')
    $isGroup = ($t2 -match '[（(]\d+[)）]')
    if (-not $isGroup) { return $true }
    $m = [regex]::Escape(($mention -replace '@', ''))
    return ($text -match "@\s*$m")
}

$blackFile = Join-Path $root '黑名单.txt'
$blacklist = @()
if (Test-Path $blackFile) {
    $blacklist = Get-Content $blackFile -Encoding UTF8 | Where-Object { $_.Trim() -ne '' -and $_ -notmatch '^#' }
}
$adWords = '直播|推荐|元|优惠|限时|领取|点击|红包|活动|折扣|包邮|特价|秒杀|券|外卖|返利|抽奖|小程序|会员|充值'

$pending = $null
$lastSeen = ''
$script:lastActivity = Get-Date
$script:lastMsgAt = Get-Date
$script:takenOver = $false
$script:activeChat = ''
$script:activeAt = (Get-Date).AddMinutes(-10)
$script:lastRedCheck = (Get-Date).AddMinutes(-10)
$script:lastCursor = [App]::CursorKey()
$script:lastFore = [App]::Fore().ToString()
$lastOpenTry = (Get-Date).AddMinutes(-10)
$counts = @{}
$sendScript = Join-Path $root 'send.ps1'
$cfgLocal = Get-Content (Join-Path $root 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$nick = if ($cfgLocal.'主人昵称') { $cfgLocal.'主人昵称' } else { '本人' }
$mention = if ($cfgLocal.'群聊触发词') { $cfgLocal.'群聊触发词' } else { "@$nick" }
$firstLine = "这里是 $nick 的硅基形态，托管模式已启动。碳基个体当前不在服务区，消息我会完整转达。"

# 自己发过的话（用来区分“我发的”和“本人在手机上发的”）
$sentSet = @{}
function Load-Sent {
    $f = Join-Path $root '已发.txt'
    if (Test-Path $f) {
        foreach ($line in (Get-Content $f -Encoding UTF8)) {
            $k = ($line -replace '\s', '')
            if ($k) { $sentSet[$k] = $true }
        }
    }
}
Load-Sent
$triggers = 0
if ($Seconds -le 0) { $deadline = [DateTime]::MaxValue } else { $deadline = (Get-Date).AddSeconds($Seconds) }
[App]::KeepAwake()
# 后台运行时没有窗口，把输出记到日志里
try {
    $logFile = Join-Path $root '日志.txt'
    if ((Test-Path $logFile) -and ((Get-Item $logFile).Length -gt 2MB)) { Remove-Item $logFile -Force }
    Start-Transcript -Path $logFile -Append | Out-Null
} catch { }

Write-Host "启动：红点触发 / 门控 ${GateSeconds}s / 空闲 ${IdleSeconds}s / 单会话上限 $MaxReplies"

while ((Get-Date) -lt $deadline) {
    # 你离开一会儿又回来（动鼠标键盘）时，如果有可报的内容就出报告
    $k1 = [App]::CursorKey(); $k2 = [App]::Fore().ToString()
    if ($k1 -ne $script:lastCursor -or $k2 -ne $script:lastFore) {
        $gapMin = [int](((Get-Date) - $script:lastActivity).TotalMinutes)
        $script:lastCursor = $k1
        $script:lastFore = $k2
        $script:lastActivity = Get-Date
        # 只要代回过消息，回来就必须报；只有群消息时才看离开时长
        $repPath = Join-Path $root '代回记录.txt'
        $hasReplies = ((Test-Path $repPath) -and ((Get-Item $repPath).Length -gt 0))
        if ($hasReplies -or ($gapMin -ge $AwayMinutes)) {
            Write-Host "[回来] 离开了 $gapMin 分钟，看看有没有要报的"
            if (New-Report) {
                Write-Host "[早报] 已生成，弹窗给你看"
                try { Start-Process (Join-Path $root '早报.html') } catch { }
            }
        }
    }

    # 非工作时段（00:00–07:00）什么都不做：不读屏、不动鼠标、不回消息
    $nowHM = (Get-Date).ToString('HH:mm')
    $inWindow = ($nowHM -ge $StartTime) -and ($nowHM -lt $EndTime)
    if (-not $inWindow) {
        if (-not $script:nightLogged) {
            Write-Host "[休息] 不在 $StartTime-$EndTime 时段，全部停手（屏幕上有实时时间）"
            $script:nightLogged = $true
        }
        [Console]::Write(("`r[休息] 现在 {0:HH:mm:ss}　{1}-{2} 之外　" -f (Get-Date), $StartTime, $EndTime))
        Start-Sleep -Milliseconds 1000
        continue
    }
    $script:nightLogged = $false

    Load-Sent

    $r = Get-Rect

    if ($pending) {
        $age = ((Get-Date) - $pending.Time).TotalSeconds
        $idle = [App]::Idle()
        $inWin = ((Get-Date).ToString('HH:mm') -ge $StartTime) -and ((Get-Date).ToString('HH:mm') -lt $EndTime)
        $cnt = 0
        if ($pending.Title -and $counts.ContainsKey($pending.Title)) { $cnt = [int]$counts[$pending.Title] }

        if ($age -gt $StaleSeconds) {
            Write-Host "作废（超时）: $($pending.Text)"
            $pending = $null
        } elseif ($cnt -ge $MaxReplies) {
            Write-Host "[封顶] 本场已回 $cnt 条，不再接：$($pending.Title)"
            $pending = $null
        } elseif ($age -ge $(if ($cnt -eq 0) { $GateSeconds } else { 10 }) -and $idle -ge 0 -and $inWin) {
            Write-Host "[触发] 回「$($pending.Text)」（等 $([int]$age)s / 空闲 ${idle}s / 本场第 $($cnt+1) 条）"
            $nowTitle = Get-Title (Get-Rect)
            if (-not $nowTitle -or -not $pending.Title -or $nowTitle -ne $pending.Title) {
                Write-Host "[中止] 会话对不上（读消息时: $($pending.Title) / 现在: $nowTitle），不发"
                $pending = $null
                continue
            }
            $msg = $pending.Text
            $key = $pending.Title
            $pending = $null
            [App]::Restore($h)
            Start-Sleep -Milliseconds 300
            $isTakeover = ($cnt -eq 0)
            $isLast = ($cnt + 1) -ge $MaxReplies
            if ($key) { $counts[$key] = $cnt + 1 }
            if ($NoSend) {
                if ($isTakeover) { Write-Host "[演练] 本该先发固定首句" }
                else { Write-Host "[演练] 本该回复：$msg（$nowTitle）" }
            } elseif ($isTakeover) {
                Write-Host "[接管] 先发固定首句"
                try { & $sendScript -Text $firstLine } catch { Write-Host "失败: $($_.Exception.Message)" }
                # 紧接着再回一句对方刚才说的话
                Start-Sleep -Seconds 2
                try { & $autoScript -Message $msg -Title $nowTitle } catch { Write-Host "失败: $($_.Exception.Message)" }
            } else {
                if ($isLast) { Write-Host "[收尾] 本场最后一条，会道别" }
                try { & $autoScript -Message $msg -Title $nowTitle -Farewell:$isLast } catch { Write-Host "失败: $($_.Exception.Message)" }
            }
            Start-Sleep -Seconds 2
            $script:lastMsgAt = Get-Date
            continue
        }
    }

    if (-not $pending) {
        # 系统空闲计数会被无关程序重置，改用“光标/前台窗口有没有动”判断
        # 全屏看视频/直播/演示时人可能在电脑前，不能当成离开
        $watching = (([App]::Quns()) -in 1, 2, 3) -or [App]::ForeFullscreen()
        $ck = [App]::CursorKey()
        $fk = [App]::Fore().ToString()
        if ($ck -ne $script:lastCursor -or $fk -ne $script:lastFore -or $watching) {
            $script:lastCursor = $ck
            $script:lastFore = $fk
            $script:lastActivity = Get-Date
        }
        if ($watching -and -not $script:watchingLogged) {
            Write-Host "[在看] 检测到全屏视频/直播，先不接管"
            $script:watchingLogged = $true
        } elseif (-not $watching) { $script:watchingLogged = $false }
        $idleNow = [int]((Get-Date) - $script:lastActivity).TotalSeconds
        if ($AssumeIdle -gt 0 -and $idleNow -lt $AssumeIdle) { $idleNow = $AssumeIdle }

        # 第一次需要等你离开；之后再也不用等，10 秒一轮直接巡检
        $needIdle = if ($script:takenOver) { 0 } else { $ActionIdleSeconds }
        if ($idleNow -lt $needIdle) {
            $left = $ActionIdleSeconds - $idleNow
            [Console]::Write(("`r{0:HH:mm:ss} [待机] 空闲 {1}s / 需 {2}s，还差 {3}s　" -f (Get-Date), $idleNow, $ActionIdleSeconds, $left))
            $script:waiting = $true
            Start-Sleep -Milliseconds 1000
            continue
        }
        if ($script:waiting) { Write-Host ""; $script:waiting = $false }

        # 第一次等待结束就算接管开始，之后每 20 秒巡检一次，不再等 180 秒
        if (-not $script:takenOver) {
            $script:takenOver = $true
            Write-Host "[接管] 开始 20 秒一轮巡检"
        }
        # 正在全屏看视频/直播，人在电脑前，什么都不做
        if ($watching) {
            if ($script:takenOver) { Start-Sleep -Seconds 20 } else { Start-Sleep -Seconds 5 }
            continue
        }
        # 只看两处红点：①窗口左上角绿色聊天图标 ②会话列表每一行
        # 窗口缩着时看不到这两处，先用任务栏图标判断要不要恢复出来
        if ([App]::IsIconic($h)) {
            $pink = [App]::TaskbarPink()
            if (-not (($pink -ge 50))) {
                if (-not $script:quietLogged) { Write-Host "[安静] 没有新消息，保持最小化"; $script:quietLogged = $true }
                if ($script:takenOver) { Start-Sleep -Seconds 20 } else { Start-Sleep -Seconds 3 }
                continue
            }
            [App]::Restore($h)
            Start-Sleep -Milliseconds 1200
            $r = Get-Rect
        }

        $r = Get-Rect
        $iconRed = Count-Red $r
        $rowRed = Find-RedRow $r
        $pink = [App]::TaskbarPink()
        $hasUnread = (($iconRed -gt 20) -or ($rowRed -ne $null) -or ($pink -ge 50))
        if (-not $hasUnread) {
            if (-not $script:quietLogged) { Write-Host "[安静] 左上角图标和会话列表都没有红点"; $script:quietLogged = $true }
            if ($script:takenOver) { Start-Sleep -Seconds 20 } else { Start-Sleep -Seconds 3 }
            continue
        }
        $script:quietLogged = $false
        Write-Host "[红点] 图标 $iconRed px / 列表行 $(if ($rowRed) { "y=$rowRed" } else { "无" }) / 任务栏 $pink px"
        # 有红点：把窗口恢复出来干活，干完再缩回去
        [App]::Restore($h)
        Start-Sleep -Milliseconds 1200
        $r = Get-Rect
        $w0 = $r.Right - $r.Left; $h0 = $r.Bottom - $r.Top
        # 尺寸检查：只有 1298x1537 下表情包坐标才有效
        if (($w0 -ne 1298 -or $h0 -ne 1537) -and -not $script:sizeWarned) {
            Write-Host "[尺寸] 当前 ${w0}x${h0}，建议调成 1298x1537（否则只发文字、不发表情包）"
            $script:sizeWarned = $true
        }
        $visible = [App]::PointOn($h, ($r.Left + 200), ($r.Top + [int]($h0*0.40)))
        if (-not $visible) {
            if (-not $script:warned) {
                Write-Host "[等待] 微信被遮挡，先露出来才能看消息"
                $script:warned = $true
            }
            Start-Sleep -Milliseconds 1500
            continue
        }
        $script:warned = $false

        $target = $null
        $red = Count-Red $r
        if ($rowRed) { $red = [Math]::Max($red, 25) }   # 列表有红点也算有未读
        $redDue = ((Get-Date) - $script:lastRedCheck).TotalSeconds -ge 5
        # 正在跟某人聊，1 分钟内不去点别的红点
        $busy = $script:activeChat -and (((Get-Date) - $script:activeAt).TotalSeconds -lt 60)
        if ($busy -and -not $script:busyLogged) {
            Write-Host "[专注] 正在跟 $($script:activeChat) 聊，先不点别的红点"
            $script:busyLogged = $true
        } elseif (-not $busy) { $script:busyLogged = $false }
        if ($red -gt 20 -and $redDue -and (-not $busy)) {
            $script:lastRedCheck = Get-Date
            # 有红点：点输入框看看是不是本会话；不是就去列表里找红点那一行
            $cur0 = [App]::SaveCursor()
            [void](Safe-ClickPx $r ($r.Right - $r.Left - 140) 0.92 '输入框')
            Start-Sleep -Milliseconds 600
            [App]::RestoreCursor($cur0[0], $cur0[1])
            $red2 = Count-Red $r

            if ($red2 -lt 20) {
                Write-Host "[红点] 消失 → 未读就在当前会话"
                $target = $r
            } elseif (((Get-Date) - $lastOpenTry).TotalSeconds -gt 20) {
                $lastOpenTry = Get-Date
                $triggers++
                $cur1 = [App]::SaveCursor()
                for ($try = 1; $try -le 2; $try++) {
                    if ([App]::UserActive()) { Write-Host "[让路] 你在操作，暂停双击"; break }
                    [App]::DblClick(($r.Left + 62), ($r.Top + [int]($h0*0.119)))
                    Start-Sleep -Milliseconds 3000
                    $rowY = Find-RedRow $r
                    if (-not $rowY) {
                        [void][App]::SetCursorPos(($r.Left + 200), ($r.Top + [int]($h0*0.40)))
                        Start-Sleep -Milliseconds 150
                        for ($k = 0; $k -lt 6; $k++) {
                            [App]::Wheel(800)
                            Start-Sleep -Milliseconds 400
                            $rowY = Find-RedRow $r
                            if ($rowY) { break }
                        }
                    }
                    if ($rowY) {
                        [App]::Click(($r.Left + 200), $rowY)
                        Write-Host "[双击] 第 $try 次：找到红点行 y=$rowY"
                    } else {
                        [App]::Click(($r.Left + 200), ($r.Top + [int]($h0*0.115)))
                        Write-Host "[双击] 第 $try 次：滚了也没找到红点，退回点首行"
                    }
                    Start-Sleep -Milliseconds 900
                    if ((Count-Red $r) -lt 20) { Write-Host "[双击] 第 $try 次清掉了红点"; break }
                }
                [App]::RestoreCursor($cur1[0], $cur1[1])
                $target = Get-Rect
            }
        }

        # 没有红点也看当前会话：对方最后一条我还没回，就该回
        if (-not $target) { $target = $r }

        if ($target) {
            $last = Read-Last $target
            $title = Get-Title $target


            # 只要打开的是群，就记下“这个群有消息”——红点被我点掉后，你手机上就看不到了
            if ($title -and (Test-IsGroup $title) -and $last -and $last.Text -ne $lastSeen) {
                Add-Content -Path (Join-Path $root '群消息记录.txt') -Value ((Get-Date -Format 'MM-dd HH:mm') + '|' + $title + '|' + $last.Text) -Encoding UTF8
            }
            # 绿色气泡是我这边发的；如果内容不是我生成的，那就是本人在手机上回了
            # 绿色气泡是这边发的；内容不是我生成的就当作本人回了，重新计时
            if ($last -and $last.Self) {
                $norm = ($last.Text -replace '\s', '')
                if ($norm -and -not $sentSet.ContainsKey($norm)) {
                    if ($last.Text -ne $lastSeen) {
                        Write-Host "[你在回] 检测到本人发言「$($last.Text)」，重新计时"
                    }
                    $script:lastActivity = Get-Date
                    $pending = $null
                }
            }

            if (-not $last -or $last.Self) {
                if ($last) { Write-Host "[跳过] 最后一条是自己: $($last.Text)" }
                else { Write-Host "[跳过] 没读到消息" }
            } elseif ($last.Text -eq $lastSeen) {
                Write-Host "[跳过] 同一条已处理过"
            } elseif ($title -and ($blacklist | Where-Object { $title -like "*$_*" })) {
                Write-Host "[过滤] 黑名单会话：$title"
                $lastSeen = $last.Text
            } elseif ($last.Text -match $adWords) {
                Write-Host "[过滤] 像广告：$($last.Text)"
                $lastSeen = $last.Text
            } elseif (-not (Test-ShouldReply $title $last.Text)) {
                Write-Host "[群聊] 没 @$nick，不回：$($last.Text)（$title）"
                $lastSeen = $last.Text
            } else {
                $lastSeen = $last.Text
                $away = if ($AssumeIdle -gt 0) { $GateSeconds } else { [Math]::Min([int]$idleNow, $GateSeconds) }
                $pending = [pscustomobject]@{ Text = $last.Text; Time = (Get-Date).AddSeconds(-$away); Title = $title }
                $script:lastMsgAt = Get-Date
                $script:activeChat = $title
                $script:activeAt = Get-Date
            $script:takenOver = $true
                Write-Host "[收到] $($last.Text)（$title）"
            }
        }
    }
    # 左上角图标和会话列表都没红点、且 5 分钟没新消息，才最小化
    $quietMin = ((Get-Date) - $script:lastMsgAt).TotalSeconds / 60
    $iconNow = Count-Red $r
    $rowNow = Find-RedRow $r
    $allClear = (($iconNow -lt 20) -and (-not $rowNow))
    if ((-not $pending) -and $allClear -and ($quietMin -ge 5)) {
        if (-not $script:minimized) {
            [App]::Minimize($h)
            $script:minimized = $true
            Write-Host ("[缩回] 红点全清、已 {0:N1} 分钟没新消息，收进最小化" -f $quietMin)
        }
    } else {
        $script:minimized = $false
    }
    if ($script:takenOver) { Start-Sleep -Seconds 20 } else { Start-Sleep -Milliseconds 1500 }
}

Remove-Item $tmp -Force -ErrorAction SilentlyContinue
Write-Host "结束：触发 $triggers 次"
