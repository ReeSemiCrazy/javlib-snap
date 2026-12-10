# serve.ps1 : tiny static server on 127.0.0.1:8765 for testing the userscript in a real browser
# usage: powershell -File serve.ps1     ->  http://127.0.0.1:8765/testpage.html
# (browser tools / Tampermonkey can't load file:// URLs, hence this)
$root = $PSScriptRoot
$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add('http://127.0.0.1:8765/')
$listener.Start()
Write-Output 'serving ' + $root + ' on http://127.0.0.1:8765/  (Ctrl+C to stop)'
while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $p = $ctx.Request.Url.AbsolutePath.TrimStart('/')
    if ($p -eq '') { $p = 'testpage.html' }
    $f = Join-Path $root ($p -replace '/', '\')
    try {
        if (Test-Path $f -PathType Leaf) {
            $bytes = [System.IO.File]::ReadAllBytes($f)
            if ($f -match '\.html$') { $ctx.Response.ContentType = 'text/html; charset=utf-8' }
            elseif ($f -match '\.js$') { $ctx.Response.ContentType = 'application/javascript; charset=utf-8' }
            else { $ctx.Response.ContentType = 'application/octet-stream' }
            $ctx.Response.ContentLength64 = $bytes.Length
            $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
        } else {
            $ctx.Response.StatusCode = 404
        }
    } catch { }
    $ctx.Response.Close()
}
