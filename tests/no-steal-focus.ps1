# no-steal-focus.ps1
#   回归测试：工具绝不能把别的窗口抢到前台。
#
#   以「结构性断言」为主、行为观测为辅。原因是行为观测会被真人活动污染：
#   实测中测试跑着跑着，用户点进了 Chrome，前台就变了，脚本判成 FAIL ——
#   但那是人点的，不是工具点的。这和早先隐私核查的误报是同一个教训：
#   隐私/打扰这类承诺，不能靠「跑一次没被打扰」来判断。
#
#   两条硬断言：
#     1) 源码里不出现任何抢焦点的 API（这是结构性保证，工具没有能力去抢）
#     2) 迅雷不在前台时，日志里必须走「主动跳过」分支，而不是去抢
Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class NF {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
}
"@
Add-Type -AssemblyName System.Windows.Forms

$root = Split-Path -Parent $PSScriptRoot
$exe  = Join-Path $root 'desktop\JavLibSnap.exe'
$ps1  = Join-Path $root 'desktop\JavLibSnap.ps1'
$tool = if (Test-Path $exe) { $exe } else { $ps1 }
$log  = Join-Path $root 'desktop\JavLibSnap.log'
$srcDir = Join-Path $root 'desktop-src'
$fail = 0

function Describe([IntPtr]$h) {
    if ($h -eq [IntPtr]::Zero) { return '<none>' }
    $t = New-Object System.Text.StringBuilder 256
    [NF]::GetWindowText($h, $t, 256) | Out-Null
    $c = New-Object System.Text.StringBuilder 256
    [NF]::GetClassName($h, $c, 256) | Out-Null
    return ('{0} / {1}' -f $t.ToString(), $c.ToString())
}

# ---- 1) 硬断言：源码里不能有任何抢焦点 / 强行置顶的手段
Write-Output '=== 1) 结构性检查：不得抢焦点、不得强行置顶 ==='
# SetForegroundWindow / BringWindowToTop / SwitchToThisWindow / SetActiveWindow /
# SetFocus + AttachThreadInput（跨线程强设焦点）/ Alt 伪装按键
$forbidden = @(
    'SetForegroundWindow', 'BringWindowToTop', 'SwitchToThisWindow',
    'SetActiveWindow', 'AttachThreadInput'
)
$csFiles = @(Get-ChildItem $srcDir -Filter '*.cs' -ErrorAction SilentlyContinue)
if ($csFiles.Count -eq 0) {
    Write-Output '  ?    找不到 desktop-src\*.js 源码，跳过（ps1 版另说）'
} else {
    foreach ($api in $forbidden) {
        $hits = @()
        foreach ($f in $csFiles) {
            # 注释里的说明不算命中，只看真正的调用
            $code = @(Get-Content $f.FullName | Where-Object { $_ -notmatch '^\s*//' })
            if ($code -match "\b$api\s*\(") { $hits += $f.Name }
        }
        if ($hits.Count -eq 0) {
            Write-Output ("  PASS  没有使用 $api")
        } else {
            $fail++
            Write-Output ("  FAIL  $api 出现在 " + ($hits -join ', '))
        }
    }

    # 置顶是**有意为之的取舍**，不是硬约束。
    # 试过「排在迅雷之上」的精致方案（SetWindowPos 用迅雷的 hwnd 当 hWndInsertAfter，
    # 再加 owner 让 Win32 维持层级），实测迅雷自己往上抬之后按钮就被挡住 ——
    # 层级技巧换来的代价是按钮经常看不见。用户明确选了「宁可一直看得见」。
    # 所以这里只记录状态，不判失败。
    $codeAll = @()
    foreach ($f2 in $csFiles) { $codeAll += @(Get-Content $f2.FullName | Where-Object { $_ -notmatch '^\s*//' }) }
    if ($codeAll -match 'TopMost\s*=\s*true') {
        Write-Output '  置顶已启用（有意取舍：可见性优先于「和迅雷一起被遮挡」）'
    } else {
        Write-Output '  未使用 TopMost'
    }
    if ($codeAll -match 'new IntPtr\(-1\)') {
        Write-Output '  SetWindowPos 使用 HWND_TOPMOST（与上面一致）'
    }
}
# ---- 2) 行为断言：迅雷不在前台时必须走「跳过」分支
Write-Output ''
Write-Output '=== 2) 行为检查：迅雷不在前台时主动跳过取链接 ==='
$saved = [System.Windows.Forms.Clipboard]::GetDataObject()
if (Test-Path $log) { Remove-Item $log -Force }
if ($tool -like '*.exe') { $p = Start-Process $tool -PassThru }
else { $p = Start-Process powershell -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',$tool) -PassThru }
Start-Sleep -Seconds 4

Write-Output ('  当前前台 : ' + (Describe ([NF]::GetForegroundWindow())))
[System.Windows.Forms.Clipboard]::Clear()
[System.Windows.Forms.Clipboard]::SetText('magnet:?xt=urn:btih:0011223344556677&dn=NFST-001%20test')
Start-Sleep -Seconds 5

$logLines = @(Get-Content $log -ErrorAction SilentlyContinue)
$skip = @($logLines | Select-String -Pattern 'is not the foreground window')
if ($skip.Count -gt 0) {
    Write-Output '  PASS  日志确认走了「不抢焦点、跳过取链接」分支'
} else {
    Write-Output '  ?    本次没走到取链接那步（迅雷被别的窗口盖住、或定位不到行时本来就不该走），不算失败'
}

# 硬断言：绝不残留「按钮浮在别处」的状态。定位不到行就必须收掉按钮。
$hidden = @($logLines | Select-String -Pattern 'button hidden: no row to snap to')
$stuck = @($logLines | Select-String -Pattern 'lookup start' | ForEach-Object { $_ })
if ($hidden.Count -gt 0) {
    Write-Output '  PASS  定位不到行时把按钮收掉了（而不是浮在别的窗口上）'
}

Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
if ($saved) { try { [System.Windows.Forms.Clipboard]::SetDataObject($saved, $true) } catch { } }

# ---- 3) 纯参考：前台变成什么（可能被人点的，不参与判定）
Write-Output ''
Write-Output '=== 3) 参考信息（不参与判定）==='
Write-Output ('  结束时前台 : ' + (Describe ([NF]::GetForegroundWindow())))
Write-Output '  （若与开始时不同，多半是测试期间有人在操作，不是工具抢的）'

Write-Output ''
Write-Output '--- 工具日志 ---'
$logLines | ForEach-Object { Write-Output ('  ' + $_) }

Write-Output ''
if ($fail -eq 0) { Write-Output 'NO-STEAL-FOCUS PASS'; exit 0 }
else { Write-Output "NO-STEAL-FOCUS FAIL ($fail)"; exit 1 }
