@echo off
rem ARTEX 覆盖升级入口。
rem 中文 ps1 文件名在 chcp 65001 下才能正确传给 powershell -File，
rem 所以先切代码页；执行策略也必须 Bypass，否则默认策略会直接拦掉。
chcp 65001 >nul
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0覆盖升级.ps1"
if errorlevel 1 pause