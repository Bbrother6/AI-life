param(
    [string]$Text = '',
    [string]$Mood = '',
    [switch]$NoSend
)

# 用法:
#   .\send.ps1 -Text "行行行你厉害" -Mood "嘲讽"
#   .\send.ps1 -Mood "无语"                    # 只发表情
#   .\send.ps1 -Text "就这" -NoSend             # 只填不发送

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$mapFile = Join-Path $root '表情映射.json'
$map = Get-Content $mapFile -Raw -Encoding UTF8 | ConvertFrom-Json

Add-Type -AssemblyName System.Drawing, System.Windows.Forms
if (-not ('Bot' -as [type])) {
Add-Type -TypeDefinition @"
using System;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public class Bot {
    [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, IntPtr e);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, IntPtr extra);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static long Sig(int x, int y, int w, int ht) {
        using (Bitmap b = new Bitmap(w, ht)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            long s = 0;
            for (int yy = 0; yy < ht; yy += 6)
                for (int xx = 0; xx < w; xx += 6) {
                    Color c = b.GetPixel(xx, yy);
                    s += (c.R + c.G + c.B) / 3;
                }
            return s;
        }
    }
    public struct RECT { public int Left, Top, Right, Bottom; }
    public static void Click(int x, int y) {
        SetCursorPos(x, y); System.Threading.Thread.Sleep(160);
        mouse_event(0x0002, 0, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(80);
        mouse_event(0x0004, 0, 0, 0, IntPtr.Zero);
    }
    public static void CtrlV() {
        keybd_event(0x11, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(60);
        keybd_event(0x56, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(60);
        keybd_event(0x56, 0, 2, IntPtr.Zero); System.Threading.Thread.Sleep(60);
        keybd_event(0x11, 0, 2, IntPtr.Zero);
    }
    public static void Wheel(int delta) {
        mouse_event(0x0800, 0, 0, (uint)delta, IntPtr.Zero);
    }
    public static void Enter() {
        keybd_event(0x0D, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(60);
        keybd_event(0x0D, 0, 2, IntPtr.Zero);
    }
}
"@ -ReferencedAssemblies System.Drawing, System.Windows.Forms
}

[void][Bot]::SetProcessDpiAwarenessContext([IntPtr](-4))

# 找微信主窗口（Qt 类名 + 标题"微信"）
$h = [IntPtr]::Zero
$proc = Get-Process | Where-Object { $_.ProcessName -eq 'Weixin' } | Select-Object -First 1
if ($proc) {
    Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Text;
public class WinFind {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    public static long Sig(int x, int y, int w, int ht) {
        using (Bitmap b = new Bitmap(w, ht)) {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            long s = 0;
            for (int yy = 0; yy < ht; yy += 6)
                for (int xx = 0; xx < w; xx += 6) {
                    Color c = b.GetPixel(xx, yy);
                    s += (c.R + c.G + c.B) / 3;
                }
            return s;
        }
    }
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    public struct RECT { public int Left, Top, Right, Bottom; }
    public static IntPtr Find(string title) {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, l) => {
            if (!IsWindowVisible(h)) return true;
            RECT r; GetWindowRect(h, out r);
            if (r.Right - r.Left < 600) return true;
            var c = new StringBuilder(256); GetClassName(h, c, 256);
            if (c.ToString().IndexOf("Qt51514") < 0) return true;
            var t = new StringBuilder(256); GetWindowText(h, t, 256);
            if (t.ToString() != title) return true;
            found = h; return false;
        }, IntPtr.Zero);
        return found;
    }
}
"@ -ReferencedAssemblies System.Drawing -ErrorAction SilentlyContinue
    $h = [WinFind]::Find('微信')
}
if ($h -eq [IntPtr]::Zero) { throw "找不到微信主窗口" }

[void][Bot]::SetForegroundWindow($h)
Start-Sleep -Milliseconds 500

$r = New-Object Bot+RECT
[void][Bot]::GetWindowRect($h, [ref]$r)
$w = $r.Right - $r.Left; $ht = $r.Bottom - $r.Top
Write-Host "窗口 $w x $ht @ $($r.Left),$($r.Top)"

# 输入框与表情按钮按比例定位
$inputX = $r.Left + [int]($w * 0.69)
$inputY = $r.Top + [int]($ht * 0.93)
$emojiX = $r.Left + [int]($w * 0.377)
$emojiY = $r.Top + [int]($ht * 0.956)
$panelX = $r.Left + [int]($w * 0.33)
$panelY = $r.Top + [int]($ht * 0.66)

if ($Text -ne '') {
    $boxX = $r.Left + [int]($w * 0.34)
    $boxY = $r.Top + [int]($ht * 0.87)
    $boxW = [int]($w * 0.62)
    $boxH = [int]($ht * 0.09)

    [Bot]::Click($inputX, $inputY)
    Start-Sleep -Milliseconds 900
    $sigBefore = [Bot]::Sig($boxX, $boxY, $boxW, $boxH)

    Set-Clipboard -Value $Text
    Start-Sleep -Milliseconds 400
    [Bot]::CtrlV()
    Start-Sleep -Milliseconds 1600

    $sigAfter = [Bot]::Sig($boxX, $boxY, $boxW, $boxH)
    $changed = [Math]::Abs($sigAfter - $sigBefore)
    Write-Host ("输入框变化量: {0}（粘贴前后对比）" -f $changed)

    if ($NoSend) {
        Write-Host "[演练] 不发送，内容已粘贴"
    } elseif ($changed -lt 200) {
        Write-Host "[中止] 输入框像是什么都没变，可能没粘上，不按回车"
    } else {
        Start-Sleep -Milliseconds 1200
        [Bot]::Enter()
        Start-Sleep -Milliseconds 1400
        Write-Host "已发送文字: $Text"
        try { Add-Content -Path (Join-Path $PSScriptRoot '已发.txt') -Value $Text -Encoding UTF8 } catch { }
    }
}

if ($Mood -ne '') {
    $entry = $map.表情 | Where-Object { $_.键 -eq $Mood } | Select-Object -First 1
    if (-not $entry) { Write-Host "没有这个情绪: $Mood"; exit 1 }

    # 表情坐标是绝对坐标，只在标定时的窗口尺寸下成立。
    # 尺寸不对就拒绝点表情——点偏了会发出无关的图，比不配图糟得多。
    $calW = [int]$map.标定窗口.width
    $calH = [int]$map.标定窗口.height
    if ($w -ne $calW -or $ht -ne $calH) {
        Write-Host "窗口尺寸 $w x $ht 与标定尺寸 $calW x $calH 不一致，跳过表情（只发文字）"
        exit 0
    }

    [Bot]::Click($emojiX, $emojiY)
    Start-Sleep -Milliseconds 900
    # 面板可滚动，必须先归位到顶，坐标才可复现
    [Bot]::SetCursorPos($panelX, $panelY)
    Start-Sleep -Milliseconds 200
    for ($i = 0; $i -lt 12; $i++) { [Bot]::Wheel(1200); Start-Sleep -Milliseconds 60 }
    Start-Sleep -Milliseconds 500
    $x = $r.Left + [int]$entry.偏移[0]; $y = $r.Top + [int]$entry.偏移[1]
    [Bot]::Click($x, $y)
    Start-Sleep -Milliseconds 800
    Write-Host "已发送表情: $Mood ($($entry.描述))"
}
