# e2e-desktop.ps1 : start JavLibSnap, click a task row, wait, screenshot (expect the snapped green button)
# 输出写到 tests\_out\，日志在 desktop\JavLibSnap.log
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class E2 {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    public const byte VK_MENU = 0x12;
    public const byte VK_LBUTTON = 0x01;
    public const uint KEYEVENTF_KEYUP = 0x0002;
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint dx, uint dy, uint d, UIntPtr e);
    public const uint LEFTDOWN = 0x0002;
    public const uint LEFTUP = 0x0004;
}
"@
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[void][E2]::SetProcessDPIAware()
$root = Split-Path -Parent $PSScriptRoot          # 项目根
$exe = Join-Path $root 'desktop\JavLibSnap.exe'
$ps1 = Join-Path $root 'desktop\JavLibSnap.ps1'
# 有 exe 就用 exe（编译版），否则退回 ps1
$toolPath = if (Test-Path $exe) { $exe } else { $ps1 }
Write-Output ('target: ' + $toolPath)
$log = Join-Path $root 'desktop\JavLibSnap.log'
$out = Join-Path $PSScriptRoot '_out'
if (-not (Test-Path $out)) { New-Item -ItemType Directory -Path $out | Out-Null }
$ThunderTitle = ([string][char]0x8FC5 + [char]0x96F7)

function FullShot([string]$path) {
    $bmp = New-Object System.Drawing.Bitmap(2162, 1400)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen(1643, 57, 0, 0, (New-Object System.Drawing.Size(2162, 1400)), [System.Drawing.CopyPixelOperation]::SourceCopy)
    $g.Dispose(); $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
}

# locate thunder
$main = [IntPtr]::Zero
$pids = @((Get-Process thunder -ErrorAction SilentlyContinue).Id)
$cb = [E2+EnumProc]{
    param($h, $l)
    $pp = 0
    [E2]::GetWindowThreadProcessId($h, [ref]$pp) | Out-Null
    if ($pids -contains $pp) {
        $sb = New-Object System.Text.StringBuilder 256
        [E2]::GetWindowText($h, $sb, 256) | Out-Null
        if ($sb.ToString() -eq $ThunderTitle -and [E2]::IsWindowVisible($h)) { $script:main = $h }
    }
    return $true
}
[void][E2]::EnumWindows($cb, [IntPtr]::Zero)
if ($main -eq [IntPtr]::Zero) { Write-Output 'thunder not found'; exit 1 }

# start the tool
if (Test-Path $log) { Remove-Item $log -Force }
if ($toolPath -like '*.exe') {
    $toolProc = Start-Process $toolPath -PassThru
} else {
    $toolProc = Start-Process powershell -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$toolPath) -PassThru
}
Write-Output "tool pid=$($toolProc.Id)"
Start-Sleep -Seconds 5
[void][E2]::SetForegroundWindow($main)
Start-Sleep -Milliseconds 900
# close any leftover page-rendered context menu
for ($i = 0; $i -lt 3; $i++) { [System.Windows.Forms.SendKeys]::SendWait('{ESC}'); Start-Sleep -Milliseconds 350 }
[void][E2]::SetCursorPos(3000, 260)
Start-Sleep -Milliseconds 400
FullShot (Join-Path $out 'e2e-pre.png')
Write-Output ('saved ' + (Join-Path $out 'e2e-pre.png'))

# find a row by pixel band scan
$RX = 2100; $RY = 300; $RW = 1700; $RH = 1300
$bmp = New-Object System.Drawing.Bitmap($RW, $RH)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($RX, $RY, 0, 0, (New-Object System.Drawing.Size($RW, $RH)), [System.Drawing.CopyPixelOperation]::SourceCopy)
$g.Dispose()
$r = New-Object System.Drawing.Rectangle(0,0,$RW,$RH)
$bd = $bmp.LockBits($r, [System.Drawing.Imaging.ImageLockMode]::ReadOnly, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$bytes = New-Object byte[] ($bd.Stride * $RH)
[System.Runtime.InteropServices.Marshal]::Copy($bd.Scan0, $bytes, 0, $bytes.Length)
$bmp.UnlockBits($bd); $bmp.Dispose()

$bands = @(); $run = -1
for ($y = 0; $y -lt $RH; $y++) {
    $c = 0; $off = $y * $bd.Stride
    for ($x = 0; $x -lt $RW; $x += 2) {
        $i = $off + $x * 4
        if ((($bytes[$i+2]*30 + $bytes[$i+1]*59 + $bytes[$i]*11)/100) -gt 135) { $c++ }
    }
    if ($c -gt 4) { if ($run -lt 0) { $run = $y } } else { if ($run -ge 0) { if (($y-$run) -ge 14) { $bands += $run }; $run = -1 } }
}
Write-Output "band tops (abs y): $((($bands | Select-Object -First 8) | ForEach-Object { $_ + $RY }) -join ', ')"
if ($bands.Count -eq 0) { Write-Output 'no band'; exit 1 }
$pick = -1
foreach ($b in $bands) { if (($RY + $b) -gt ($RY + 260)) { $pick = $b; break } }
if ($pick -lt 0) { $pick = $bands[0] }
$clickY = $RY + $pick + 12
$clickX = 2300
Write-Output "clicking at ($clickX,$clickY)"

[void][E2]::SetCursorPos($clickX, $clickY)
Start-Sleep -Milliseconds 500
[E2]::mouse_event([E2]::LEFTDOWN, 0, 0, 0, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 90
[E2]::mouse_event([E2]::LEFTUP, 0, 0, 0, [UIntPtr]::Zero)

Start-Sleep -Seconds 9
FullShot (Join-Path $out 'e2e-click.png')
Write-Output ('saved ' + (Join-Path $out 'e2e-click.png'))
if (Test-Path $log) {
    Write-Output '--- JavLibSnap.log ---'
    Get-Content $log | ForEach-Object { Write-Output $_ }
} else { Write-Output 'no log file' }

Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.Id -eq $toolProc.Id } | ForEach-Object { Write-Output 'tool still running' }
Get-Process powershell -ErrorAction SilentlyContinue | Where-Object { $_.Id -eq $toolProc.Id } | Stop-Process -Force
Write-Output 'tool stopped'
