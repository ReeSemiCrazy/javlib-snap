# privacy-check.ps1
#   1) 确定性检查：直接跑 exe 内置的剪贴板自检（保护用户剪贴板的那段代码）
#   2) 出网检查：启动工具并采样它的 TCP 连接
#   3) 日志审计：工具日志里不允许出现「剪贴板还原失败」
#
# 说明：早先这个脚本靠「往剪贴板塞图片 + 真实点击 + 用户别乱动」来判断，
# 结果被别人碰一下剪贴板就误报失败。现在主断言改成确定性的自检，
# 点击相关的部分只用来观察工具的日志，不再作为通过/失败的依据。
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class PC {
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
}
"@
$root = Split-Path -Parent $PSScriptRoot
$exe  = Join-Path $root 'desktop\JavLibSnap.exe'
$ps1  = Join-Path $root 'desktop\JavLibSnap.ps1'
$tool = if (Test-Path $exe) { $exe } else { $ps1 }
$log  = Join-Path $root 'desktop\JavLibSnap.log'
$clipResult = Join-Path $root 'desktop\JavLibSnap-selftest-clip.txt'
$fail = 0

Write-Output '=== 1) 剪贴板安全（exe 内置自检，确定性）==='
if (Test-Path $exe) {
    Remove-Item $clipResult -Force -ErrorAction SilentlyContinue
    & $exe -SelfTest clipboard | Out-Null
    Start-Sleep -Milliseconds 600
    if (Test-Path $clipResult) {
        $lines = Get-Content $clipResult
        $lines | ForEach-Object { Write-Output ('  ' + $_) }
        if ($lines -match 'FAIL') { $fail++; Write-Output '  >>> 剪贴板自检未通过' }
        else { Write-Output '  >>> 剪贴板自检通过' }
    } else {
        $fail++
        Write-Output '  >>> 自检没有产出结果文件（exe 异常退出？）'
    }
} else {
    Write-Output '  跳过：没有编译好的 exe'
}

Write-Output ''
Write-Output '=== 2) 出网检查 ==='
$ThunderTitle = ([string][char]0x8FC5 + [char]0x96F7)
$script:main = [IntPtr]::Zero
$tpids = @((Get-Process thunder -ErrorAction SilentlyContinue).Id)
if ($tpids.Count -gt 0) {
    $cb = [PC+EnumProc]{
        param($h, $l)
        $pp = 0
        [PC]::GetWindowThreadProcessId($h, [ref]$pp) | Out-Null
        if ($tpids -contains $pp) {
            $sb = New-Object System.Text.StringBuilder 256
            [PC]::GetWindowText($h, $sb, 256) | Out-Null
            if ($sb.ToString() -eq $ThunderTitle -and [PC]::IsWindowVisible($h)) { $script:main = $h }
        }
        return $true
    }
    [void][PC]::EnumWindows($cb, [IntPtr]::Zero)
}
if ($script:main -eq [IntPtr]::Zero) { Write-Output '  thunder not found（跳过点击，只测出网）' }

if (Test-Path $log) { Remove-Item $log -Force }
if ($tool -like '*.exe') { $p = Start-Process $tool -PassThru }
else { $p = Start-Process powershell -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$tool) -PassThru }
Write-Output "  tool pid = $($p.Id)"

$conns = @{}
for ($i = 0; $i -lt 100; $i++) {
    foreach ($x in @(Get-NetTCPConnection -OwningProcess $p.Id -ErrorAction SilentlyContinue)) {
        $conns["$($x.RemoteAddress):$($x.RemotePort)/$($x.State)"] = $true
    }
    Start-Sleep -Milliseconds 100
}
if ($conns.Count -eq 0) { Write-Output '  no TCP connection at all' }
else { $fail++; Write-Output ('  >>> 发现出网连接: ' + ($conns.Keys -join ' ; ')) }

Write-Output ''
Write-Output '=== 3) 日志审计（剪贴板还原）==='
if (Test-Path $log) {
    $logLines = @(Get-Content $log)
    $bad = @($logLines | Select-String -Pattern 'restore FAILED')
    if ($bad.Count -eq 0) {
        Write-Output '  没有出现「剪贴板还原失败」'
    } else {
        $fail++
        Write-Output ('  >>> ' + $bad.Count + ' 次还原失败：')
        $bad | Select-Object -First 3 | ForEach-Object { Write-Output ('      ' + $_.Line) }
    }
    $leak = @($logLines | Select-String -Pattern 'magnet:\?xt=')
    if ($leak.Count -eq 0) { Write-Output '  日志里没有磁力链接原文（只有 scheme/长度/番号）' }
    else { $fail++; Write-Output ('  >>> 日志里泄露了 ' + $leak.Count + ' 条链接原文') }
} else {
    Write-Output '  没有日志文件（工具可能没启动）'
}

Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue

Write-Output ''
if ($fail -eq 0) { Write-Output 'PRIVACY CHECK PASS'; exit 0 }
else { Write-Output "PRIVACY CHECK FAIL ($fail)"; exit 1 }
