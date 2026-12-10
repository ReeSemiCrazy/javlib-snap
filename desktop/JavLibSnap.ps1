#requires -Version 5.1
<#
    JavLibSnap v2 —— 迅雷条目 -> javlibrary 悬浮查询
    ------------------------------------------------------------------
    架构（三层，OCR 只是最后的兜底）：
      1) 定位层：单击选中条目后，选中行是一块高亮底色。用「稀疏采样 + 最长色带」
         找出这块色带的长度和左右边界 -> 行的精确矩形 -> 悬浮按钮吸附到该行。
      2) 取字层：迅雷的「复制下载链接 Ctrl+C」会把磁力链接写进剪贴板，
         dn= 参数里就是完整任务名（含番号），URL 解码后直接提番号。零 OCR。
         取完立刻把用户原来的剪贴板原样写回。
      3) 兜底层：剪贴板里提不到番号时，才对该行标题做一次窄带 OCR。

    触发方式（三种，随便用）：
      - 单击选中一个条目（自动）
      - 全局快捷键 Ctrl+Alt+J
      - 你自己按 Ctrl+C 复制了下载链接（被动监听，工具不碰你的剪贴板）
#>
param(
    [switch]$SelfTest,
    [switch]$NoAuto,     # 关掉「单击自动」
    [switch]$NoPassive,  # 关掉剪贴板被动监听
    [switch]$NoOcr       # 关掉 OCR 兜底
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- Win32
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class Native {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int GetWindowLong(IntPtr h, int idx);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern int SetWindowLong(IntPtr h, int idx, int val);
    [DllImport("user32.dll")]
    public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")]
    public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
    public const int GWL_EXSTYLE = -20;
    public const int WS_EX_NOACTIVATE = 0x08000000;
    public const int WS_EX_TOOLWINDOW = 0x00000080;
    public const int WS_EX_TOPMOST = 0x00000008;
    public static readonly IntPtr HWND_TOPMOST = new IntPtr(-1);
    public const uint SWP_NOSIZE = 0x0001;
    public const uint SWP_NOACTIVATE = 0x0010;
}
'@

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName Microsoft.VisualBasic
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Graphics.Imaging, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType = WindowsRuntime]
$null = [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime]
$null = [Windows.Foundation.AsyncStatus, Windows.Foundation, ContentType = WindowsRuntime]
[System.Windows.Forms.Application]::EnableVisualStyles()
[void][Native]::SetProcessDPIAware()

# ---------------------------------------------------------------- 番号提取（与 javlib-float.js 完全同一套规则）
$script:UnitWords = @('GB','MB','KB','TB','MP','FPS','HZ','DB','MS','PX','CM','MM',
                      'KG','ML','TV','PC','CD','DVD','VHS','USB','SIM','LED','LCD','SVIP')

function Format-AvCode([string]$letters, [string]$num) {
    $L = $letters.ToUpperInvariant()
    if ($script:UnitWords -contains $L) { return $null }
    if ($num -notmatch '^\d+$') { return $null }
    if ($num.Length -gt 3) {
        $n2 = $num -replace '^0+', ''
        if ($n2.Length -eq 0) { $n2 = $num }
        $num = $n2
    }
    if ($num.Length -lt 3) { $num = ('000' + $num).Substring($num.Length) }
    return "$L-$num"
}

function Find-CodeFromText([string]$text) {
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    $t = $text
    # 磁力/ed2k/thunder 链接：取 dn= 显示名
    $m = [regex]::Match($t, '[?&]dn=([^&\s]+)', 'IgnoreCase')
    if ($m.Success) {
        $dn = $m.Groups[1].Value
        try { $dn = [System.Uri]::UnescapeDataString($dn) } catch { }
        $t = $dn
    }
    $t = $t -replace '\.[A-Za-z]{1,5}\b', ' '
    $t = $t -replace '[\r\n\t]+', ' '
    $t = $t -replace '[|/\\]+', ' '
    # FC2
    $m = [regex]::Match($t, 'FC2[\s\-_]*PPV[\s\-_]*(\d{5,9})', 'IgnoreCase')
    if ($m.Success) { return "FC2-PPV-$($m.Groups[1].Value)" }
    # 2~5 位字母 + 可选分隔符 + 2~7 位数字（前后都有边界约束）
    $rx = [regex]'(?<![A-Za-z0-9])([A-Za-z]{2,5})[\s\-_.]?([0-9]{2,7})(?![A-Za-z])'
    $fallback = $null
    foreach ($mm in $rx.Matches($t)) {
        $code = Format-AvCode $mm.Groups[1].Value $mm.Groups[2].Value
        if (-not $code) { continue }
        if ($null -eq $fallback) { $fallback = $code }
        if ($mm.Value -match '[-_.]') { return $code }
    }
    return $fallback
}

function Get-JavlibUrl($cfg, [string]$code) {
    $domain = ("$($cfg.javlibDomain)").Trim() -replace '^https?://', ''
    $lang = ("$($cfg.langPath)").Trim('/')
    if (-not $lang) { $lang = 'cn' }
    return "https://$domain/$lang/vl_searchbyid.php?keyword=$([System.Uri]::EscapeDataString($code))"
}

# ---------------------------------------------------------------- 配置
$script:ConfigPath = Join-Path $PSScriptRoot 'config.json'
$script:DefaultConfig = @{
    javlibDomain = 'www.javlibrary.com'
    langPath     = 'cn'
    autoOnClick  = $true     # 单击选中条目 -> 自动识别
    passiveWatch = $true     # 监听剪贴板（你自己按 Ctrl+C 也算）
    ocrFallback  = $true
    clickDelayMs = 420       # 单击后等多久再按 Ctrl+C
    listLeftFrac = 0.15      # 列表区左边界（避开左侧导航）
    debug         = $false   # true 时把 OCR 原文写进日志（含任务名，默认关）
}
function Read-Config {
    $cfg = $script:DefaultConfig.Clone()
    if (Test-Path $script:ConfigPath) {
        try {
            $json = Get-Content $script:ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in $cfg.Keys) { if ($null -ne $json.$k) { $cfg[$k] = $json.$k } }
        } catch { Write-Warning "config.json 解析失败，用默认配置：$($_.Exception.Message)" }
    }
    return $cfg
}
function Save-Config($cfg) { ($cfg | ConvertTo-Json) | Set-Content -Path $script:ConfigPath -Encoding UTF8 }

# ---------------------------------------------------------------- OCR（兜底）
function Await-WinRT($op, [type]$resultType) {
    foreach ($m in ([System.WindowsRuntimeSystemExtensions].GetMethods([System.Reflection.BindingFlags]'Public,Static'))) {
        if ($m.Name -ne 'AsTask') { continue }
        $ps = $m.GetParameters()
        if ($ps.Count -ne 1) { continue }
        if ($ps[0].ParameterType.IsGenericType -and
            $ps[0].ParameterType.GetGenericTypeDefinition().FullName -eq 'Windows.Foundation.IAsyncOperation`1') {
            $task = $m.MakeGenericMethod($resultType).Invoke($null, @($op))
            # 注意：不能直接 $task.Wait()。WinRT 异步的完成回调是投递回本线程
            # （WinForms UI 线程）的消息队列的，一旦 Wait() 住 UI 线程，回调永远
            # 等不到 —— 死锁，整个工具（定时器/按钮/快捷键）就此卡死。
            # 正确做法：等待期间持续泵消息，并加超时兜底。
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while (-not $task.IsCompleted) {
                if ($sw.ElapsedMilliseconds -gt 5000) { throw 'WinRT await timeout (5s)' }
                try { [System.Windows.Forms.Application]::DoEvents() } catch { }
                Start-Sleep -Milliseconds 5
            }
            if ($task.IsFaulted) { throw ($task.Exception.GetBaseException().Message) }
            return $task.Result
        }
    }
    throw 'AsTask(IAsyncOperation) overload not found'
}
function Get-OcrEngine([string]$tag) {
    try {
        $lang = [Windows.Globalization.Language]::new($tag)
        $e = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang)
        if ($e) { return $e }
    } catch { }
    return $null
}
function Invoke-Ocr([System.Drawing.Bitmap]$bmp, $engine) {
    if (-not $engine) { return '' }
    $ms = New-Object System.IO.MemoryStream
    try {
        $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        $ms.Position = 0
        $stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)
        $dec = Await-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
        $sb = Await-WinRT ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
        $res = Await-WinRT ($engine.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
        return $res.Text
    } finally { $ms.Dispose() }
}

# ---------------------------------------------------------------- 迅雷窗口
$script:ThunderTitle = ([string][char]0x8FC5 + [char]0x96F7)
$script:ThunderHwnd = [IntPtr]::Zero
function Update-ThunderWindow {
    $script:ThunderPids = @((Get-Process thunder -ErrorAction SilentlyContinue).Id)
    $script:ThunderHwnd = [IntPtr]::Zero
    if ($script:ThunderPids.Count -eq 0) { return $false }
    $cb = [Native+EnumProc]{
        param($h, $l)
        $pp = 0
        [Native]::GetWindowThreadProcessId($h, [ref]$pp) | Out-Null
        if ($script:ThunderPids -contains $pp) {
            $sb = New-Object System.Text.StringBuilder 256
            [Native]::GetWindowText($h, $sb, 256) | Out-Null
            if ($sb.ToString() -eq $script:ThunderTitle -and [Native]::IsWindowVisible($h)) { $script:ThunderHwnd = $h }
        }
        return $true
    }
    [void][Native]::EnumWindows($cb, [IntPtr]::Zero)
    return ($script:ThunderHwnd -ne [IntPtr]::Zero)
}
function Get-ThunderRect {
    if ($script:ThunderHwnd -eq [IntPtr]::Zero) { return $null }
    $r = New-Object Native+RECT
    if (-not [Native]::GetWindowRect($script:ThunderHwnd, [ref]$r)) { return $null }
    if (($r.Right - $r.Left) -lt 200) { return $null }
    return $r
}
function Get-ListRect($win) {
    $x = [int]($win.Left + $script:Cfg.listLeftFrac * ($win.Right - $win.Left))
    $y = [int]($win.Top + 150)
    $w = [int]($win.Right - 20 - $x)
    $h = [int]($win.Bottom - 40 - $y)
    if ($w -lt 300 -or $h -lt 100) { return $null }
    return @{ X = $x; Y = $y; W = $w; H = $h }
}

# ---------------------------------------------------------------- 定位层：找选中行的高亮色带
function Grab-Bytes([int]$x, [int]$y, [int]$w, [int]$h) {
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($x, $y, 0, 0, (New-Object System.Drawing.Size($w, $h)), [System.Drawing.CopyPixelOperation]::SourceCopy)
    $g.Dispose()
    $r = New-Object System.Drawing.Rectangle(0, 0, $w, $h)
    $bd = $bmp.LockBits($r, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $bytes = New-Object byte[] ($bd.Stride * $h)
    [System.Runtime.InteropServices.Marshal]::Copy($bd.Scan0, $bytes, 0, $bytes.Length)
    $bmp.UnlockBits($bd)
    return @{ B = $bytes; S = $bd.Stride; W = $w; H = $h; X = $x; Y = $y; Bmp = $bmp }
}

function Find-SelectedRow($list) {
    $g = Grab-Bytes $list.X $list.Y $list.W $list.H
    $B = $g.B; $S = $g.S; $W = $g.W; $H = $g.H
    $g.Bmp.Dispose()

    # 锚点 = 当前光标（单击后光标还停在那一行上）
    $p = New-Object Native+POINT
    [void][Native]::GetCursorPos([ref]$p)
    $anchor = $p.Y - $list.Y
    $yFrom = [Math]::Max(0, $anchor - 150)
    $yTo = [Math]::Min($H - 1, $anchor + 150)

    # 逐行找「亮文字」像素，阈值和 e2e 探测里验证过的完全一致
    $bands = New-Object System.Collections.Generic.List[object]
    $run = -1; $runMinX = 0; $runMaxX = 0; $runMaxX2 = 0
    for ($y = $yFrom; $y -le $yTo; $y++) {
        $cnt = 0; $mn = 999999; $mx = -1; $mx2 = -1
        if ($y -lt $H) {
            $off = $y * $S
            for ($x = 0; $x -lt $W; $x += 3) {
                $i = $off + $x * 4
                $lum = ($B[$i+2] * 30 + $B[$i+1] * 59 + $B[$i] * 11) / 100
                if ($lum -gt 135) {
                    $cnt++
                    if ($x -lt $mn) { $mn = $x }
                    if ($x -gt $mx) { $mx = $x }
                    # 标题右边界只看列表左侧这一段：每行右侧的播放/下载图标
                    # 和标题在同一条水平线上，会把边界拉到最右边
                    if ($x -le 900 -and $x -gt $mx2) { $mx2 = $x }
                }
            }
        }
        if ($cnt -gt 4) {
            if ($run -lt 0) { $run = $y; $runMinX = $mn; $runMaxX = $mx; $runMaxX2 = $mx2 }
            else {
                if ($mn -lt $runMinX) { $runMinX = $mn }
                if ($mx -gt $runMaxX) { $runMaxX = $mx }
                if (($y - $run) -lt 12 -and $mx2 -gt $runMaxX2) { $runMaxX2 = $mx2 }
            }
        } elseif ($run -ge 0) {
            if (($y - $run) -ge 10) {
                $bands.Add(@{ Top = $run; Bottom = $y; Mid = [int](($run + $y) / 2); L = $runMinX; R = $runMaxX; R2 = $runMaxX2 })
            }
            $run = -1
        }
    }

    # 候选带（离锚点 110px 内）：选「最靠左」的那条 —— 每一行最左边的元素是文件夹
    # 图标，只有标题带包含它；进度条/进度文字/右侧的「已暂停」都更靠右
    $best = $null; $bestD = 0
    foreach ($b in $bands) {
        $d = [Math]::Abs($b.Mid - $anchor)
        if ($d -gt 110) { continue }
        if (-not $best) { $best = $b; $bestD = $d; continue }
        if ($b.L -lt $best.L) { $best = $b; $bestD = $d }
        elseif ($b.L -eq $best.L -and $d -lt $bestD) { $best = $b; $bestD = $d }
    }
    if (-not $best) { Log 'rowscan: 没找到合适的文字带'; return $null }
    # 下一条带就是下一行的标题，用它当本行下边界
    $rowBottom = $list.Y + $best.Bottom + 120
    foreach ($b in $bands) {
        if ($b.Top -gt ($best.Top + 20)) { $rowBottom = $list.Y + $b.Top - 20; break }
    }
    $rowTop = $list.Y + $best.Top - 20

    return @{
        TitleTop = $list.Y + $best.Top
        TitleBottom = $list.Y + $best.Bottom
        TitleLeft = $list.X + $best.L
        TitleRight = $list.X + $best.R2
        X = $list.X + $best.L
        Y = $rowTop
        W = ($best.R - $best.L)
        H = ($rowBottom - $rowTop)
        ListX = $list.X; ListY = $list.Y; ListW = $list.W; ListH = $list.H
    }
}

# ---------------------------------------------------------------- 剪贴板
# 剪贴板是全局共享资源，别的进程（剪贴板管理器/资源管理器拖拽/迅雷自己）会短暂
# 独占它，抛「剪贴板数据暂时无法访问」。所有读写都必须重试，否则一次偶发占用
# 就会让用户原来的剪贴板内容回不来。
function Invoke-ClipRetry([scriptblock]$sb, [int]$tries = 6) {
    for ($i = 0; $i -lt $tries; $i++) {
        try { return (& $sb) }
        catch { if ($i -eq ($tries - 1)) { return $null }; Start-Sleep -Milliseconds 120 }
    }
    return $null
}

function Get-ClipText {
    return (Invoke-ClipRetry {
        if ([System.Windows.Forms.Clipboard]::ContainsText()) { return [System.Windows.Forms.Clipboard]::GetText() }
        return $null
    })
}

function Set-ClipDataObject($obj) {
    # copy=$true：让 OLE 数据立刻固化。GetDataObject() 返回的可能是「延迟渲染」的
    # 对象（数据要回头问原程序要），原程序忙/退出时 SetDataObject 会抛异常。
    # 注意必须显式 return $true —— SetDataObject 返回 void，不加会被当成失败。
    return (Invoke-ClipRetry {
        [System.Windows.Forms.Clipboard]::SetDataObject($obj, $true)
        return $true
    })
}

function Set-ClipPlainText([string]$s) {
    return (Invoke-ClipRetry {
        [System.Windows.Forms.Clipboard]::SetText($s)
        return $true
    })
}
function Set-ClipText([string]$s) {
    try { if ($null -eq $s -or $s -eq '') { [System.Windows.Forms.Clipboard]::Clear() } else { [System.Windows.Forms.Clipboard]::SetText($s) } } catch { }
}

# 剪贴板内容指纹：被动监听只留哈希，不在内存里长期留原文
function Get-TextHash([string]$s) {
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $b = [System.Text.Encoding]::UTF8.GetBytes($s)
        return (($sha.ComputeHash($b) | ForEach-Object { $_.ToString('x2') }) -join '')
    } catch { return 'x' }
}
function Update-ClipBaseline {
    $t = Get-ClipText
    $script:LastClipHash = if ($t) { Get-TextHash $t } else { '' }
}

# 剪贴板快照。只有「纯文本」才允许被临时改写 ——
# 剪贴板里若是图片 / 复制的文件，Clear() 会把用户的东西直接弄丢。
function Get-ClipSnapshot {
    $snap = @{ Text = $null; Obj = $null; TextOnly = $true; Formats = @() }
    $obj = Invoke-ClipRetry { [System.Windows.Forms.Clipboard]::GetDataObject() }
    if ($null -eq $obj) { return $snap }
    try {
        $snap.Obj = $obj
        $fmts = @($obj.GetFormats())
        $snap.Formats = $fmts
        # 用黑名单而不是白名单：白名单会被 Locale / OEMText / Text+ 这类标准文本
        # 格式顶掉，导致普通文本剪贴板被误判成「不能碰」
        foreach ($f in $fmts) {
            if ($f -match '(?i)(FileDrop|Bitmap|Image|Metafile|Audio|Video|Media|Ole|Shell|Palette|Device)') {
                $snap.TextOnly = $false
                break
            }
        }
        if ($obj.GetDataPresent([System.Windows.Forms.DataFormats]::UnicodeText)) {
            $snap.Text = Get-ClipText
        }
    } catch { $snap.TextOnly = $false }
    return $snap
}

function Copy-ThunderLink {
    # 触发迅雷「复制下载链接 Ctrl+C」，读出来，再把剪贴板原样写回
    $snap = Get-ClipSnapshot
    $win = Get-ThunderRect
    if (-not $win) { return $null }
    if (-not $snap.TextOnly) {
        # 剪贴板里有图片/文件等非文本内容 —— 宁可不碰它，直接走 OCR 兜底
        Log ('copy-link skipped: clipboard holds non-text [' + ($snap.Formats -join ',') + ']')
        return $null
    }
    [void][Native]::SetForegroundWindow($script:ThunderHwnd)
    Start-Sleep -Milliseconds 250
    # 闸门1：确认前台窗口真的是迅雷，否则 Ctrl+C 会打到别的程序头上，
    #        读回来的东西可能完全无关（曾经读到过一段 JS 源码）
    if ([Native]::GetForegroundWindow() -ne $script:ThunderHwnd) {
        Log 'copy-link aborted: foreground window is not thunder'
        return $null
    }
    [void](Invoke-ClipRetry { [System.Windows.Forms.Clipboard]::Clear() })
    [System.Windows.Forms.SendKeys]::SendWait('^(c)')
    $txt = $null
    for ($i = 0; $i -lt 15; $i++) {
        Start-Sleep -Milliseconds 100
        $t = Get-ClipText
        if (-not [string]::IsNullOrWhiteSpace($t)) { $txt = $t; break }
    }
    # 原样写回：先试整个 DataObject（含全部格式），失败则退回纯文本，最后清空
    $restored = $false
    if ($snap.Obj) { $restored = [bool](Set-ClipDataObject $snap.Obj) }
    if (-not $restored -and $null -ne $snap.Text) { $restored = [bool](Set-ClipPlainText $snap.Text) }
    if (-not $restored) { $restored = [bool](Invoke-ClipRetry { [System.Windows.Forms.Clipboard]::Clear(); return $true }) }
    if ($restored) { Log 'clipboard restored' }
    else { Log 'clipboard restore FAILED after 6 retries -- your clipboard may now hold the download link' }
    # 闸门2：只认真正的下载链接，别的一律不采信
    if ($txt -and $txt -notmatch '(?i)(magnet:|thunder://|ed2k://|btih:|thunder_|\.torrent)') {
        Log ('copy-link rejected (not a link), len=' + $txt.Length)
        return $null
    }
    return $txt
}

# ---------------------------------------------------------------- 自检
if ($SelfTest) {
    $script:Cfg = Read-Config
    $cases = @(
        @('MARR-014', 'MARR-014'), @('ABP999', 'ABP-999'), @('SSIS.001', 'SSIS-001'),
        @('magnet:?xt=urn:btih:2b65&dn=%5BHD%2F720p%5D%09MUDR-346%20%E3%82%AF%E3%83%A9%E3%82%B9', 'MUDR-346'),
        @('FC2-PPV-1234567', 'FC2-PPV-1234567'), @('AI成人短剧合集·现代篇', $null),
        @('8.8 MB/s 共 1 项 2026-09-29 13:44:22 1.1GB 2GB/2.6GB TMY-016', 'TMY-016'),
        @('[HD720p][X264] ABC-123', 'ABC-123'), @('XYZABC123', $null)
    )
    $fail = 0
    foreach ($c in $cases) {
        $got = Find-CodeFromText $c[0]
        $ok = $got -eq $c[1]
        if (-not $ok) { $fail++ }
        Write-Output ("{0}  {1}  ->  {2}{3}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $c[0], $got, $(if ($ok) { '' } else { "   want $($c[1])" }))
    }
    Write-Output $(if ($fail -eq 0) { "ALL PASS ($($cases.Count))" } else { "$fail FAILED" })
    exit 0
}

# ---------------------------------------------------------------- 悬浮按钮
$script:Cfg = Read-Config
if ($NoAuto) { $script:Cfg.autoOnClick = $false }
if ($NoPassive) { $script:Cfg.passiveWatch = $false }
if ($NoOcr) { $script:Cfg.ocrFallback = $false }
$script:Engine = if ($script:Cfg.ocrFallback) { Get-OcrEngine 'en-US' } else { $null }

$script:Btn = New-Object System.Windows.Forms.Form
$script:Btn.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::None
$script:Btn.StartPosition = [System.Windows.Forms.FormStartPosition]::Manual
$script:Btn.ShowInTaskbar = $false
$script:Btn.TopMost = $true
$script:Btn.BackColor = [System.Drawing.Color]::FromArgb(28, 150, 80)
$script:Btn.AutoSize = $true
$script:Btn.AutoSizeMode = [System.Windows.Forms.AutoSizeMode]::GrowAndShrink
$script:BtnLabel = New-Object System.Windows.Forms.Label
$script:BtnLabel.AutoSize = $true
$script:BtnLabel.ForeColor = [System.Drawing.Color]::White
$script:BtnLabel.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
$script:BtnLabel.Margin = New-Object System.Windows.Forms.Padding(12, 6, 12, 6)
$script:BtnLabel.Text = 'JAV'
$script:Btn.Controls.Add($script:BtnLabel)
$null = $script:Btn.Handle
$ex = [Native]::GetWindowLong($script:Btn.Handle, [Native]::GWL_EXSTYLE)
[void][Native]::SetWindowLong($script:Btn.Handle, [Native]::GWL_EXSTYLE,
    ($ex -bor [Native]::WS_EX_NOACTIVATE -bor [Native]::WS_EX_TOOLWINDOW -bor [Native]::WS_EX_TOPMOST))
$script:BtnCode = $null
$script:BtnUrl = $null

function Show-Button([string]$code, $row) {
    $script:BtnCode = $code
    $script:BtnUrl = Get-JavlibUrl $script:Cfg $code
    $script:BtnLabel.Text = "JAV  $code  >"
    if (-not $script:Btn.Visible) { $script:Btn.Show() }
    $script:Btn.Refresh()

    $bw = $script:Btn.Width; $bh = $script:Btn.Height
    $x; $y
    if ($row) {
        # 吸附：紧贴标题右侧，与标题顶部对齐（标题右边那一行是空地）
        $x = $row.TitleRight + 24
        $y = [int]($row.TitleTop - 2)
        if (($x + $bw) -gt ($row.ListX + $row.ListW - 8)) { $x = ($row.ListX + $row.ListW - 8) - $bw }
        if ($y -lt $row.ListY) { $y = $row.ListY }
    } else {
        $p = New-Object Native+POINT
        [void][Native]::GetCursorPos([ref]$p)
        $x = $p.X + 24; $y = $p.Y + 18
    }
    $screenW = [System.Windows.Forms.SystemInformation]::VirtualScreen.Width
    $screenH = [System.Windows.Forms.SystemInformation]::VirtualScreen.Height
    if ($x + $bw -gt $screenW) { $x = $screenW - $bw - 4 }
    if ($y + $bh -gt $screenH) { $y = $screenH - $bh - 4 }
    $script:Btn.Location = New-Object System.Drawing.Point([int]$x, [int]$y)
    [void][Native]::SetWindowPos($script:Btn.Handle, [Native]::HWND_TOPMOST, [int]$x, [int]$y, 0, 0,
        ([Native]::SWP_NOSIZE -bor [Native]::SWP_NOACTIVATE))
}
function Hide-Button { if ($script:Btn.Visible) { $script:Btn.Hide() }; $script:BtnCode = $null }

# ---------------------------------------------------------------- 托盘
$iconBmp = New-Object System.Drawing.Bitmap(32, 32)
$g = [System.Drawing.Graphics]::FromImage($iconBmp)
$g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.FillEllipse((New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(28, 150, 80))), 1, 1, 30, 30)
$font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
$g.DrawString('J', $font, [System.Drawing.Brushes]::White, 9, 2)
$g.Dispose()
$script:Notify = New-Object System.Windows.Forms.NotifyIcon
$script:Notify.Icon = [System.Drawing.Icon]::FromHandle($iconBmp.GetHicon())
$script:Notify.Visible = $true
$script:Notify.Text = 'JavLibSnap'

$menu = New-Object System.Windows.Forms.ContextMenuStrip
$iAuto = New-Object System.Windows.Forms.ToolStripMenuItem('单击条目自动识别')
$iAuto.CheckOnClick = $true; $iAuto.Checked = [bool]$script:Cfg.autoOnClick
$iAuto.Add_CheckedChanged({ $script:Cfg.autoOnClick = $iAuto.Checked })
$menu.Items.Add($iAuto) | Out-Null
$iPassive = New-Object System.Windows.Forms.ToolStripMenuItem('监听剪贴板（你自己按 Ctrl+C 也算）')
$iPassive.CheckOnClick = $true; $iPassive.Checked = [bool]$script:Cfg.passiveWatch
$iPassive.Add_CheckedChanged({ $script:Cfg.passiveWatch = $iPassive.Checked })
$menu.Items.Add($iPassive) | Out-Null
$iNow = New-Object System.Windows.Forms.ToolStripMenuItem('立即查询选中条目')
$iNow.Add_Click({ Invoke-Lookup $true })
$menu.Items.Add($iNow) | Out-Null
$iDomain = New-Object System.Windows.Forms.ToolStripMenuItem('javlib 域名 / 语言…')
$iDomain.Add_Click({
    $d = [Microsoft.VisualBasic.Interaction]::InputBox('javlibrary 域名（不含 https://）', 'JavLibSnap', "$($script:Cfg.javlibDomain)")
    if ($d -and $d.Trim()) {
        $l = [Microsoft.VisualBasic.Interaction]::InputBox('语言路径（cn / ja / en）', 'JavLibSnap', "$($script:Cfg.langPath)")
        $script:Cfg.javlibDomain = $d.Trim()
        if ($l -and $l.Trim()) { $script:Cfg.langPath = $l.Trim() }
        Save-Config $script:Cfg
    }
})
$menu.Items.Add($iDomain) | Out-Null
$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)) | Out-Null
$iExit = New-Object System.Windows.Forms.ToolStripMenuItem('退出')
$iExit.Add_Click({ $script:Notify.Visible = $false; $script:Notify.Dispose(); $script:Btn.Close(); [System.Windows.Forms.Application]::Exit() })
$menu.Items.Add($iExit) | Out-Null
$script:Notify.ContextMenuStrip = $menu

$openAction = {
    if ($script:BtnUrl) {
        Start-Process $script:BtnUrl | Out-Null
        if ($script:Notify) {
            $script:Notify.ShowBalloonTip(1200, 'JavLib', "打开 $($script:BtnCode) -> javlibrary", [System.Windows.Forms.ToolTipIcon]::Info)
        }
        Hide-Button
    }
}
$script:Btn.Add_Click($openAction)
$script:BtnLabel.Add_Click($openAction)

function Say([string]$msg, [System.Windows.Forms.ToolTipIcon]$icon = [System.Windows.Forms.ToolTipIcon]::Info) {
    if ($script:Notify) { $script:Notify.ShowBalloonTip(1800, 'JavLibSnap', $msg, $icon) }
    Log $msg
}
$script:LogPath = Join-Path $PSScriptRoot 'JavLibSnap.log'
function Log([string]$msg) {
    try {
        $line = ('{0}  {1}' -f (Get-Date -Format 'HH:mm:ss'), $msg)
        Add-Content -Path $script:LogPath -Value $line -Encoding UTF8
    } catch { }
}

# ---------------------------------------------------------------- 核心查询
function Invoke-Lookup([bool]$byHotkey) {
 try {
    Log 'lookup start'
    $win = Get-ThunderRect
    if (-not $win) {
        if (-not (Update-ThunderWindow)) { Say '没有找到迅雷窗口' ([System.Windows.Forms.ToolTipIcon]::Warning); return }
        $win = Get-ThunderRect
        if (-not $win) { Say '没有找到迅雷窗口' ([System.Windows.Forms.ToolTipIcon]::Warning); return }
    }
    $list = Get-ListRect $win
    if (-not $list) { return }

    # 先定位行（纯像素，很快），后面 OCR 只认这一行的标题条
    $row = Find-SelectedRow $list
    if ($row) { Log ("row rect = ($($row.X),$($row.Y)) $($row.W)x$($row.H)") } else { Log 'row rect = <not found>' }

    $code = $null
    $txt = Copy-ThunderLink
    # 日志只记元信息，不记链接原文：磁力链接里带 btih 种子 hash，落盘等于留种
    if ($txt) {
        $scheme = 'other'
        if ($txt -match '(?i)^magnet:') { $scheme = 'magnet' }
        elseif ($txt -match '(?i)^thunder://') { $scheme = 'thunder' }
        elseif ($txt -match '(?i)^ed2k://') { $scheme = 'ed2k' }
        $hasDn = [bool]($txt -match '(?i)[?&]dn=')
        Log ("link ok: scheme=$scheme len=" + $txt.Length + " hasDn=$hasDn")
    } else { Log 'link: <none>' }
    if ($txt) { $code = Find-CodeFromText $txt }
    Log ("code = " + $code)
    if (-not $code) {
        if (-not $script:Cfg.ocrFallback) { return }
        Log ("ocr: fallback start (engine=" + ($null -ne $script:Engine) + " row=" + ($null -ne $row) + ")")
        # 兜底：只 OCR 刚刚定位到的这一行的标题条（小图、干净、识别率高）
        if ($script:Engine -and $row) {
            $x0 = [int]($row.TitleLeft - 10)
            $y0 = [int]($row.TitleTop - 6)
            $w = 620
            $h = [int]($row.TitleBottom - $row.TitleTop + 12)
            if ($w -lt 60 -or $h -lt 12) { $x0 = 0; $y0 = 0; $w = 0; $h = 0 }
            if ($w -gt 0) {
                $bmp = $null
                try {
                    $bmp = New-Object System.Drawing.Bitmap($w, $h)
                    $gg = [System.Drawing.Graphics]::FromImage($bmp)
                    $gg.CopyFromScreen($x0, $y0, 0, 0, (New-Object System.Drawing.Size($w, $h)), [System.Drawing.CopyPixelOperation]::SourceCopy)
                    $gg.Dispose()
                    Log "ocr: captured ${w}x${h} at ($x0,$y0)"
                    $ocrText = Invoke-Ocr $bmp $script:Engine
                    Log 'ocr: recognize done'
                    # OCR 原文是任务名（文件名），默认不落盘；config 里开 debug 才记
                    if ($script:Cfg.debug) { Log ("ocr text = " + $ocrText) }
                    $code = Find-CodeFromText $ocrText
                    Log ('ocr: code = ' + $code)
                } catch { Log ('ocr ERROR: ' + $_.Exception.Message) } finally { if ($bmp) { $bmp.Dispose() } }
            }
        }
    }
    if (-not $code) { Say '没识别出番号' ([System.Windows.Forms.ToolTipIcon]::Warning); return }

    Show-Button $code $row
 } catch {
    Log ("lookup ERROR: " + $_.Exception.Message + "  at line " + $_.InvocationInfo.ScriptLineNumber)
 }
}

# ---------------------------------------------------------------- 主循环
$script:LButtonDown = $false
$script:ClickFlag = $false
$script:HotkeyFlag = $false
$script:NextClick = [DateTime]::MinValue
$script:NextHotkey = [DateTime]::MinValue
$script:ClickAt = [DateTime]::MinValue
$script:PendingClick = $false
$script:HotkeyDown = $false
Update-ClipBaseline
$script:NextWindowScan = [DateTime]::MinValue
$script:OwnAction = $false

# 快时钟：只采样按键状态。20ms 一次，保证抓得住几十毫秒的快速点击
$fastTimer = New-Object System.Windows.Forms.Timer
$fastTimer.Interval = 20
$fastTimer.Add_Tick({
    if (-not $script:FastAlive) { $script:FastAlive = $true; Log 'fast timer alive' }
    $down = ([Native]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0
    if ($down -and -not $script:LButtonDown) { $script:LButtonDown = $true; $script:ClickFlag = $true }
    elseif (-not $down) { $script:LButtonDown = $false }

    $j = ([Native]::GetAsyncKeyState(0x4A) -band 0x8000) -ne 0
    $c = ([Native]::GetAsyncKeyState(0x11) -band 0x8000) -ne 0
    $a = ([Native]::GetAsyncKeyState(0x12) -band 0x8000) -ne 0
    if ($j -and $c -and $a -and -not $script:HotkeyDown) { $script:HotkeyDown = $true; $script:HotkeyFlag = $true }
    elseif (-not $j) { $script:HotkeyDown = $false }
})

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 140

$timer.Add_Tick({
    if (-not $script:SlowAlive) { $script:SlowAlive = $true; Log 'slow timer alive' }
    $now = [DateTime]::UtcNow

    # 迅雷窗口句柄维护
    if ($now -gt $script:NextWindowScan -or $script:ThunderHwnd -eq [IntPtr]::Zero) {
        [void](Update-ThunderWindow)
        $script:NextWindowScan = $now.AddSeconds(2)
    }

    # ---- 处理快时钟记下的事件 ----
    if ($script:HotkeyFlag) {
        $script:HotkeyFlag = $false
        if ($now -gt $script:NextHotkey) {
            $script:NextHotkey = $now.AddMilliseconds(500)
            $script:OwnAction = $true
            Invoke-Lookup $true
            $script:OwnAction = $false
            Update-ClipBaseline
        }
    }

    # 单击条目 -> 自动识别（点击按下沿由 20ms 快时钟捕获）
    if ($script:ClickFlag) {
        Log 'click flag seen'
        $script:ClickFlag = $false
        if ($script:Cfg.autoOnClick -and $now -gt $script:NextClick) {
            $script:NextClick = $now.AddMilliseconds(500)
            $win = Get-ThunderRect
            if ($win) {
                $p = New-Object Native+POINT
                [void][Native]::GetCursorPos([ref]$p)
                $lx = [int]($win.Left + $script:Cfg.listLeftFrac * ($win.Right - $win.Left))
                if ($p.X -ge $lx -and $p.X -le ($win.Right - 20) -and
                    $p.Y -ge ($win.Top + 150) -and $p.Y -le ($win.Bottom - 40)) {
                    $script:ClickAt = $now
                    $script:PendingClick = $true
                }
            }
        }
    }

    if ($script:PendingClick -and ($now - $script:ClickAt).TotalMilliseconds -ge [int]$script:Cfg.clickDelayMs) {
        $script:PendingClick = $false
        $script:OwnAction = $true
        Invoke-Lookup $false
        Start-Sleep -Milliseconds 60
        $script:OwnAction = $false
        Update-ClipBaseline
    }

    # 剪贴板被动监听：只比较内容指纹，不留存原文
    if ($script:Cfg.passiveWatch) {
        $t = Get-ClipText
        $h = if ($t) { Get-TextHash $t } else { '' }
        if ($t -and $h -ne $script:LastClipHash) {
            $script:LastClipHash = $h
            if (-not $script:OwnAction) {
                $code = Find-CodeFromText $t
                $t = $null   # 用完立刻丢掉
                if ($code) {
                    $win = Get-ThunderRect
                    $list = if ($win) { Get-ListRect $win } else { $null }
                    $row = if ($list) { Find-SelectedRow $list } else { $null }
                    Show-Button $code $row
                }
            }
        }
    }
})

$fastTimer.Start()
$timer.Start()
Say "已启动：单击条目 / Ctrl+Alt+J / 自己按 Ctrl+C 都能出按钮"
[System.Windows.Forms.Application]::Run()
