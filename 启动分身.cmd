@echo off
cd /d "%~dp0"
echo 正在启动 Bbro 硅基分身（离开 3 分钟动手，首条等 5 分钟）
echo 关掉这个窗口就是停止
echo.
powershell -NoProfile -ExecutionPolicy Bypass -File "run.ps1"
echo.
echo 已结束
pause