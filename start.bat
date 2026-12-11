@echo off
rem Switch console to UTF-8 so the Chinese echo lines below render correctly.
rem NOTE: every "rem" line in this file is kept ASCII-only on purpose -- cmd parses
rem the batch file with the OEM codepage that was active when it started, so
rem non-ASCII comments can be mis-split and executed as commands.
chcp 65001 >nul 2>&1
rem ARTEX guardian launcher (Windows)
rem
rem Usage:
rem   start.bat                  run in foreground (Ctrl-C to stop)
rem   start.bat -addr :9000      extra args are passed through to artex
rem
rem It does one thing: run artex.exe, then decide by exit code whether to relaunch.
rem
rem   0      user stopped normally -> exit the loop
rem   75     program asked to restart -> relaunch immediately (one-click update / rollback)
rem   other  crash -> retry with backoff (1->2->4... up to 60s)
rem
rem Download, SHA256 verification and swapping are NOT done here; artex handles
rem them itself at startup (selfupdate package). This script stays dumb on purpose;
rem see the notes at the top of start.sh for details.

setlocal enabledelayedexpansion
cd /d "%~dp0"

rem artex.exe 被系统锁住无法执行时（Defender 扫描残留），
rem 退回到 artex-final.exe —— 同一份 0.3.46 二进制，只是换了个名字。
if exist "artex-final.exe" (
  set "BIN=artex-final.exe"
) else (
  set "BIN=artex.exe"
)
if not exist "%BIN%" (
	echo [artex] 找不到可执行文件 %BIN% 1>&2
	exit /b 1
)

set "RESTART_CODE=75"
set "MAX_DELAY=60"
set /a delay=1

:loop
"%BIN%" %*
set "code=!ERRORLEVEL!"

if "!code!"=="0" (
	echo [artex] 正常退出
	exit /b 0
)

if "!code!"=="%RESTART_CODE%" (
	rem update/rollback finished: rerun so artex applies the swap at startup
	echo [artex] 请求重启（应用新版本）…
	set /a delay=1
	goto loop
)

echo [artex] 异常退出 ^(code=!code!^)，!delay!s 后重试 1>&2
rem "timeout" fails in redirected consoles, so use ping as the delay
rem (N seconds needs N+1 pings).
set /a pings=!delay!+1
ping -n !pings! 127.0.0.1 >nul 2>&1
set /a delay=!delay!*2
if !delay! gtr %MAX_DELAY% set /a delay=%MAX_DELAY%
goto loop
