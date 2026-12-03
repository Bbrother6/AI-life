@echo off
cd /d "%~dp0"
echo 正在停止 Bbro 硅基分身...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-CimInstance Win32_Process -Filter \"Name='powershell.exe'\" | Where-Object { $_.CommandLine -like '*run.ps1*' } | ForEach-Object { Write-Host ('结束进程 ' + $_.ProcessId); Stop-Process -Id $_.ProcessId -Force }"
echo 完成
timeout /t 2 >nul