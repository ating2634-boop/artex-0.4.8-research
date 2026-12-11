@echo off
rem ---------------------------------------------------------------------------
rem  ARTEX stop (ARTEX first, then PostgreSQL).
rem
rem  KEEP THIS FILE PURE ASCII - see the note in the launcher .bat.
rem  Real logic: scripts\stop-artex.ps1
rem ---------------------------------------------------------------------------
cd /d "%~dp0"
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell"
"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\stop-artex.ps1"
pause
