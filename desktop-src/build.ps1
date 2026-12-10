# build.ps1 : 把 desktop-src\*.cs 编译成 desktop\JavLibSnap.exe
# 用法：powershell -File build.ps1
# 需要：.NET Framework 4.8 参考程序集 + （可选但强烈建议）Windows Kits 的合并版 Windows.winmd
#       缺 Windows.winmd 时会自动退化为「无 OCR」版本（/define:NO_OCR）
$ErrorActionPreference = 'Stop'
$src = $PSScriptRoot
$root = Split-Path -Parent $src
$out = Join-Path $root 'desktop\JavLibSnap.exe'

# ---------- 找编译器 ----------
function Find-Csc {
    $cands = @()
    $cands += Get-ChildItem 'C:\Program Files (x86)\Microsoft Visual Studio' -Recurse -Filter 'csc.exe' -ErrorAction SilentlyContinue |
              Where-Object { $_.FullName -like '*Roslyn*' } | Select-Object -Expand FullName
    $cands += 'C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    throw '找不到 C# 编译器（csc.exe）。装 Visual Studio Build Tools 即可。'
}

# ---------- 找 .NET Framework 4.8 参考程序集 ----------
function Find-RefAsm {
    $cands = @(
        "${env:ProgramFiles(x86)}\Reference Assemblies\Microsoft\Framework\.NETFramework\v4.8",
        (Join-Path $env:TEMP 'opencode\net48refs\pkg\build\.NETFramework\v4.8')
    )
    foreach ($c in $cands) { if (Test-Path (Join-Path $c 'mscorlib.dll')) { return $c } }
    # 也接受从 NuGet 包解出来的任意位置
    $hit = Get-ChildItem (Join-Path $env:TEMP 'opencode') -Recurse -Filter 'mscorlib.dll' -ErrorAction SilentlyContinue |
           Where-Object { $_.FullName -like '*\.NETFramework\v4.8\*' } | Select-Object -First 1
    if ($hit) { return (Split-Path (Split-Path (Split-Path $hit.FullName -Parent) -Parent) -Parent) }
    throw ("找不到 .NET Framework 4.8 参考程序集。装一下 targeting pack，或执行：" +
           "`n  Invoke-WebRequest 'https://api.nuget.org/v3-flatcontainer/microsoft.netframework.referenceassemblies.net48/1.0.3/microsoft.netframework.referenceassemblies.net48.1.0.3.nupkg' -OutFile pkg.zip`n  Expand-Archive pkg.zip -DestinationPath pkg")
}

# ---------- 找 WinRT 合并元数据（OCR 用） ----------
function Find-UnionWinmd {
    $cands = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\UnionMetadata' -Recurse -Filter 'Windows.winmd' -ErrorAction SilentlyContinue |
             Where-Object { $_.FullName -notlike '*\Facade\*' } | Select-Object -Expand FullName
    foreach ($c in $cands) { if (Test-Path $c) { return $c } }
    return $null
}

function Find-RuntimeWinrt {
    $hit = Get-ChildItem 'C:\Windows\Microsoft.NET\assembly\GAC_MSIL\System.Runtime.WindowsRuntime' -Recurse -Filter 'System.Runtime.WindowsRuntime.dll' -ErrorAction SilentlyContinue |
           Select-Object -First 1 -Expand FullName
    if ($hit) { return $hit }
    $hit = Get-ChildItem "${env:ProgramFiles(x86)}\Reference Assemblies\Microsoft\Framework\.NETFramework" -Recurse -Filter 'System.Runtime.WindowsRuntime.dll' -ErrorAction SilentlyContinue | Select-Object -First 1 -Expand FullName
    if ($hit) { return $hit }
    return $null
}

$csc = Find-Csc
$refAsm = Find-RefAsm
$winmd = Find-UnionWinmd
$rt = Find-RuntimeWinrt

Write-Host "csc      : $csc"
Write-Host "refAsm   : $refAsm"
Write-Host "Windows  : $(if ($winmd) { $winmd } else { '<none> -> 无 OCR 版本' })"

if (Test-Path $out) {
    $running = @(Get-Process -Name 'JavLibSnap' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        Write-Warning ("JavLibSnap is running (pid " + ($running.Id -join ',') + '); exe is locked. Exit it from the tray first, then rebuild.')
    }
}
$a = @('/nologo', '/noconfig', '/nostdlib+', '/target:winexe', '/platform:anycpu',
       "/out:$out", '/utf8output', '/warn:1', '/optimize+', '/debug-')

foreach ($r in @('mscorlib.dll', 'System.dll', 'System.Core.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll')) {
    $a += "/r:$refAsm\$r"
}
foreach ($f in (Get-ChildItem "$refAsm\Facades" -Filter 'System.*.dll' -ErrorAction SilentlyContinue)) {
    $a += "/r:$($f.FullName)"
}

$withOcr = $false
if ($winmd -and $rt) {
    $a += "/r:$rt"
    $a += "/r:$winmd"
    $withOcr = $true
} else {
    Write-Warning '缺少 Windows.winmd 或 System.Runtime.WindowsRuntime —— 编译为无 OCR 版本（磁力链接没有 dn= 时无法识别番号）'
    $a += '/define:NO_OCR'
}

$a += (Get-ChildItem $src -Filter '*.cs' | Select-Object -Expand FullName)

& $csc @a
if ($LASTEXITCODE -ne 0) { throw "编译失败（exit $LASTEXITCODE）" }

Write-Host ''
Write-Host ("BUILD OK -> {0}  ({1} KB, OCR={2})" -f $out, [math]::Round((Get-Item $out).Length / 1KB, 1), $(if ($withOcr) { 'on' } else { 'off' }))
