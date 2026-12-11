@echo off
rem ---------------------------------------------------------------------------
rem  ARTEX web-login password reset
rem
rem  The password is stored as a bcrypt hash in the database and cannot be
rem  recovered. This clears the hash so the program falls back to the
rem  "set a password" flow on the next page load.
rem
rem  Usage: double-click. The database must already be running -- if start.bat
rem  has not been run yet, run it first and wait until the service is ready.
rem
rem  KEEP THIS FILE PURE ASCII. cmd.exe parses a .bat in the OEM code page
rem  (936/GBK on Chinese Windows), so UTF-8 Chinese inside a batch file desyncs
rem  the parser halfway through and lines get executed as garbage commands.
rem  All Chinese text lives in the PowerShell script below.
rem
rem  Real logic : scripts\reset-password.ps1
rem ---------------------------------------------------------------------------
setlocal
cd /d "%~dp0"
chcp 65001 >nul 2>&1

if not exist "scripts\reset-password.ps1" (
  echo   [x] scripts\reset-password.ps1 not found.
  echo       Run this from the ARTEX folder.
  echo.
  pause
  exit /b 1
)

set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%PS%" set "PS=powershell"

"%PS%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\reset-password.ps1"
set "RC=%ERRORLEVEL%"
echo.
pause
exit /b %RC%
