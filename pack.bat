@echo off
rem ═══════════════════════════════════════════════════════════════════════════
rem  ARTEX 打包迁移脚本（Windows → Windows）
rem
rem  用法：  pack.bat [输出目录]      默认输出到 D:\artex-pack
rem
rem  产物（约 800MB，压缩后 ~250MB）：
rem    artex-pack\
rem      ├─ app\        ← artex.exe + config.json + skills\ + jwt.key
rem      ├─ data\       ← tasks/transcripts/sessions/traffic（可裁剪）
rem      ├─ pg\         ← PostgreSQL 便携版二进制（bin/lib/share）
rem      ├─ pgdata\     ← 数据库目录（含 artex 库全部数据）
rem      ├─ redteam\    ← 知识库（knowledge.db + pocs，不含 1.3G 工具箱）
rem      └─ 换机指南.txt
rem
rem  换机后：  解压 → 双击 app\start-local.bat（或按指南手动三步）
rem
rem  注意：脚本只读取与复制，不修改任何现有文件；输出目录若已存在会提示。
rem ═══════════════════════════════════════════════════════════════════════════
setlocal enabledelayedexpansion
chcp 65001 >nul 2>&1

set "SRC=%~dp0"
if "%~1"=="" (set "OUT=D:\artex-pack") else (set "OUT=%~1")

rem 源路径（按当前机器实测位置；换源请改这三行）
set "ARTEX_DIR=D:\ARTEX"
set "PG_BIN=D:\pgsql"
set "PG_DATA=D:\pgdata"
set "KB_DIR=%USERPROFILE%\.dsh\redteam"

echo.
echo [*] ARTEX 打包迁移
echo     源: %ARTEX_DIR%
echo     出: %OUT%
echo.

if exist "%OUT%" (
  echo [!] 输出目录已存在: %OUT%
  set /p ans="    清空重建? (y/n) "
  if /i not "!ans!"=="y" (echo [x] 已取消 & exit /b 1)
  rmdir /s /q "%OUT%"
)
mkdir "%OUT%" 2>nul || (echo [x] 无法创建输出目录 & exit /b 1)

rem ── 1. 应用本体 ─────────────────────────────────────────────────────────
echo [*] 1/6 复制应用本体（exe + config + skills + jwt.key）...
mkdir "%OUT%\app" 2>nul
copy /y "%ARTEX_DIR%\artex.exe"  "%OUT%\app\artex.exe" >nul || (echo [x] 复制 artex.exe 失败（服务在跑? 先停掉）& exit /b 1)
copy /y "%ARTEX_DIR%\config.json" "%OUT%\app\config.json" >nul
copy /y "%ARTEX_DIR%\jwt.key"     "%OUT%\app\jwt.key" >nul
xcopy /e /i /q /y "%ARTEX_DIR%\skills" "%OUT%\app\skills" >nul
echo     ok

rem ── 2. 运行数据 ─────────────────────────────────────────────────────────
echo [*] 2/6 复制运行数据（data\）...
xcopy /e /i /q /y "%ARTEX_DIR%\data" "%OUT%\data" >nul
rem 备份文件与我的验证残留不进包
del /q "%OUT%\data\artex-backup-before-cleanup.sql" 2>nul
del /q "%OUT%\data\artex-err.log" "%OUT%\data\artex-out.log" 2>nul
echo     ok

rem ── 3. PostgreSQL 二进制 ────────────────────────────────────────────────
echo [*] 3/6 复制 PostgreSQL 便携版（bin/lib/share）...
mkdir "%OUT%\pg" 2>nul
xcopy /e /i /q /y "%PG_BIN%\bin"   "%OUT%\pg\bin"   >nul
xcopy /e /i /q /y "%PG_BIN%\lib"   "%OUT%\pg\lib"   >nul
xcopy /e /i /q /y "%PG_BIN%\share" "%OUT%\pg\share" >nul
echo     ok

rem ── 4. 数据库目录（先停库保证一致）──────────────────────────────────────
echo [*] 4/6 复制数据库目录（pgdata）...
echo     [!] 请确认 PostgreSQL 已停止（否则数据可能不一致）
"%PG_BIN%\bin\pg_ctl.exe" -D "%PG_DATA%" status >nul 2>&1
if not errorlevel 1 (
  echo     [*] 检测到 PG 在运行，正在停止...
  "%PG_BIN%\bin\pg_ctl.exe" -D "%PG_DATA%" -m fast stop >nul 2>&1
  timeout /t 3 /nobreak >nul
)
mkdir "%OUT%\pgdata" 2>nul
xcopy /e /i /q /y "%PG_DATA%" "%OUT%\pgdata" >nul
del /q "%OUT%\pgdata\postmaster.pid" 2>nul
echo     ok

rem ── 5. 知识库（只带 knowledge.db + pocs，不带 1.3G 工具箱）───────────────
echo [*] 5/6 复制知识库（knowledge.db + pocs）...
if exist "%KB_DIR%\knowledge.db" (
  mkdir "%OUT%\redteam" 2>nul
  copy /y "%KB_DIR%\knowledge.db" "%OUT%\redteam\knowledge.db" >nul
  copy /y "%KB_DIR%\settings.json" "%OUT%\redteam\settings.json" >nul 2>&1
  xcopy /e /i /q /y "%KB_DIR%\pocs" "%OUT%\redteam\pocs" >nul
  echo     ok（工具箱 1.3G 未打包——按需从原机拷或重装）
) else (
  echo     [!] 未找到知识库，跳过
)

rem ── 6. 换机指南 ─────────────────────────────────────────────────────────
echo [*] 6/6 生成换机指南...
call :writeGuide "%OUT%\换机指南.txt"
echo     ok

echo.
echo [+] 打包完成: %OUT%
for /f "tokens=3" %%a in ('dir /-c "%OUT%" ^| findstr "个文件"') do echo     体积: %%a 字节
echo.
echo     下一步：整个 %OUT% 目录拷到新机（U盘/网盘），按「换机指南.txt」操作。
echo.
exit /b 0

rem ─────────────────────────────────────────────────────────────────────────
:writeGuide
(
echo ═══════════════════════════════════════════════════════════════════
echo  ARTEX 换机部署指南
echo ═══════════════════════════════════════════════════════════════════
echo.
echo  前提：新机也是 Windows x64。本包自带 PostgreSQL，无需另装。
echo.
echo  ── 三步跑起来 ──────────────────────────────────────────────────
echo.
echo  1^) 把整个包放到新机，假设解压到  D:\artex-pack
echo     （路径可改，但后面 config.json 要跟着改）
echo.
echo  2^) 改配置：  app\config.json
echo     · 若新机知识库不放在 %USERPROFILE%\.dsh\redteam，
echo       把 knowledge_dir 改成实际路径（没有就删掉这一行 = 禁用知识库）
echo     · 数据库端口/密码若与新机冲突，改 database 段
echo.
echo  3^) 起服务（两条命令，或建个 bat）：
echo        pg\bin\pg_ctl.exe -D pgdata -l pgdata\server.log start
echo        app\artex.exe
echo     然后浏览器开  http://localhost:8787
echo     登录：用户名 admin，密码是你在原机设的那个
echo     （jwt.key 已带过来，登录态沿用；忘了密码跑 app\artex.exe -reset-password）
echo.
echo  ── 数据说明 ────────────────────────────────────────────────────
echo   · pgdata\     原机的全部业务数据（任务/漏洞/资产/LLM 配置/你的 2 个任务）
echo   · data\      任务工作目录（脚本、证据、转录、流量）
echo   · redteam\   知识库（273 条 POC + pocs 落盘），agent 开局自动查的就是它
echo   · skills\    28 个技能（含红队 23 个 + Windows 适配说明）
echo.
echo  ── 新机上可能要补的 ────────────────────────────────────────────
echo   · 红队技能依赖的本机工具（nuclei/fscan/gogo/httpx/subfinder/ffuf/nmap）：
echo     它们在原机的 %USERPROFILE%\.dsh\redteam\toolkit\ 与 %USERPROFILE%\go\bin\
echo     本包没带（太大且含二进制）。要用红队技能就一并拷过去，否则技能会走降级口径。
echo   · LLM 配置在数据库里（profile「deep」），已随 pgdata 带过来。
echo     若 key 失效，在「系统配置 → LLM」里换一个即可。
echo.
echo  ── 端口冲突排查 ────────────────────────────────────────────────
echo   · 8787 = ARTEX 面板    8788 = 流量代理    15433 = PostgreSQL
echo   · 被占用时：面板端口改 app 启动参数 -addr :其他端口；
echo     数据库端口改 pgdata\postgresql.conf 的 port，并同步改 config.json
echo.
echo  ═══════════════════════════════════════════════════════════════════
) > "%~1"
exit /b 0
