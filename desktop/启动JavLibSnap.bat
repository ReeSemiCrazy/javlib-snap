@echo off
rem Prefer the compiled exe; fall back to PowerShell if it is missing.
cd /d "%~dp0"
if exist "%~dp0JavLibSnap.exe" (
    start "" "%~dp0JavLibSnap.exe"
) else (
    start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0JavLibSnap.ps1"
)
