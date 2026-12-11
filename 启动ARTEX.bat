@echo off
rem ---------------------------------------------------------------------------
rem  ARTEX one-click launcher.
rem
rem  KEEP THIS FILE PURE ASCII. cmd.exe parses a .bat in the OEM code page
rem  (936/GBK on this machine), so UTF-8 Chinese inside a batch file desyncs the
rem  parser halfway through and the script silently stops working
rem  ("xxx is not recognized as an internal or external command"). All Chinese
rem  text lives in the PowerShell script below, which is UTF-8 native.
rem
rem  Real logic : scripts\start-artex.ps1  (PG if down -> ARTEX -> open browser)
rem  Logs       : data\artex-err.log (ARTEX)   D:\pgdata\server.log (PostgreSQL)
rem ---------------------------------------------------------------------------
cd /d "%~dp0"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\start-artex.ps1"
if errorlevel 1 pause
