# make-testpage.ps1 : build a browser test page that inlines javlib-float.user.js
#                   + a hostile full-screen overlay with the same max z-index
# usage: powershell -File make-testpage.ps1
# then:  powershell -File serve.ps1      and open http://127.0.0.1:8765/testpage.html
$jsPath = Join-Path $PSScriptRoot '..\..\browser\javlib-float.user.js'
$js = [System.IO.File]::ReadAllText($jsPath, [System.Text.UTF8Encoding]::new($false))
$outPath = Join-Path $PSScriptRoot 'testpage.html'

$html = @"
<!doctype html>
<html><head><meta charset="utf-8"><title>javlib-float click test</title>
<style>
  body { font: 16px/1.6 "Segoe UI", "Microsoft YaHei", sans-serif; margin: 40px; background:#111; color:#eee; }
  .row { margin: 30px 0; }
  /* 模拟别的悬浮控件：同样的极大 z-index，且 DOM 顺序在按钮之后 */
  #rival { position: fixed; left: 0; top: 0; width: 100vw; height: 100vh;
           z-index: 2147483647; background: transparent; }
  #rivalNote { position: fixed; right: 8px; bottom: 8px; z-index: 2147483646;
               background:#333; color:#bbb; padding:4px 8px; font-size:12px; }
</style></head>
<body>
  <h2>点击测试：选中下面任意一行文字</h2>
  <p class="row" id="t1">[HD/720p] MARR-014 chinese girls together</p>
  <p class="row" id="t2">另一个样本 ABP999 和 SSIS.001 也在页面上</p>
  <p class="row" id="t3">没有番号的一行：2GB/2.6GB 共 1 项 2026-09-29 13:44:22</p>

  <div id="rival"></div>
  <div id="rivalNote">rival overlay (z-index 2147483647)</div>

<script>
$js
</script>
</body></html>
"@
[System.IO.File]::WriteAllText($outPath, $html, [System.Text.UTF8Encoding]::new($false))
Write-Output ('wrote ' + $outPath + ', ' + $html.Length + ' chars')
