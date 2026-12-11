# ══════════════════════════════════════════════════════════════════════════════
#  ARTEX 打包迁移脚本（Windows → Windows）  PowerShell 版
#
#  用法（在本目录下）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File pack.ps1
#     powershell ... -File pack.ps1 -Out D:\artex-pack -Full
#
#  产物结构（约 800MB）：
#     artex-pack\
#       app\     artex.exe + config.json + jwt.key + skills\
#       data\    任务工作目录（脚本/证据/转录/流量）
#       pg\      PostgreSQL 便携版二进制（bin/lib/share）
#       pgdata\  数据库目录（全部业务数据）
#       redteam\ 知识库（knowledge.db + pocs）
#       start.bat / stop.bat / 换机指南.txt
#
#  -Full 开关：连红队工具箱（~1.3G，nuclei/fscan/gogo 等）一起打包。
#  脚本只读源文件、只写输出目录；不动任何现有数据。
# ══════════════════════════════════════════════════════════════════════════════
[CmdletBinding()]
param(
  [string]$Out  = "D:\artex-pack",
  [string]$ArtexDir = "D:\ARTEX",
  [string]$PgBin    = "D:\pgsql",
  [string]$PgData   = "D:\pgdata",
  [string]$KbDir    = "$env:USERPROFILE\.dsh\redteam",
  [switch]$Full     # 连工具箱一起打（体积 +1.3G）
)

$ErrorActionPreference = "Stop"
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "ARTEX 打包迁移" -ForegroundColor White
Write-Host "  源: $ArtexDir"
Write-Host "  出: $Out"
if ($Full) { Write-Host "  模式: 完整（含红队工具箱）" -ForegroundColor Yellow }
Write-Host ""

# ── 前置检查 ─────────────────────────────────────────────────────────────────
if (-not (Test-Path "$ArtexDir\artex.exe")) { Die "找不到 $ArtexDir\artex.exe" }
if (-not (Test-Path "$PgBin\bin\pg_ctl.exe")) { Die "找不到 PostgreSQL：$PgBin\bin\pg_ctl.exe" }
if (-not (Test-Path "$PgData\PG_VERSION"))   { Die "找不到数据库目录：$PgData（需含 PG_VERSION）" }

if (Test-Path $Out) {
  $ans = Read-Host "[!] 输出目录已存在，清空重建? (y/n)"
  if ($ans -ne "y") { Die "已取消" }
  Remove-Item -Recurse -Force $Out
}
New-Item -ItemType Directory -Path $Out -Force | Out-Null

# ── 1. 应用本体 ─────────────────────────────────────────────────────────────
Info "1/6 复制应用本体（exe + config + jwt.key + skills）"
New-Item -ItemType Directory -Path "$Out\app" -Force | Out-Null
Copy-Item "$ArtexDir\artex.exe"   "$Out\app\artex.exe" -Force
Copy-Item "$ArtexDir\config.json" "$Out\app\config.json" -Force
if (Test-Path "$ArtexDir\jwt.key") { Copy-Item "$ArtexDir\jwt.key" "$Out\app\jwt.key" -Force }
Copy-Item "$ArtexDir\skills" "$Out\app\skills" -Recurse -Force
Ok "app\ 完成（skills $((Get-ChildItem "$Out\app\skills" -Directory).Count) 个）"

# ── 2. 运行数据 ─────────────────────────────────────────────────────────────
Info "2/6 复制运行数据（data\）"
# 用 robocopy：任务目录里可能有 Windows 保留名文件（NUL/CON 等，agent 跑 python
# 时误建的），Copy-Item 会直接报错中断，robocopy 能跳过并继续。
New-Item -ItemType Directory -Path "$Out\data" -Force | Out-Null
& robocopy "$ArtexDir\data" "$Out\data" /E /NFL /NDL /NJH /NJS /NP /R:1 /W:1 *> $null
if ($LASTEXITCODE -ge 8) { Warn "data\ 复制有异常（robocopy code=$LASTEXITCODE），已尽量跳过保留名文件" }
Remove-Item "$Out\data\artex-backup-*.sql","$Out\data\artex-*.log" -Force -ErrorAction SilentlyContinue
Ok "data\ 完成"

# ── 3. PostgreSQL 二进制 ────────────────────────────────────────────────────
Info "3/6 复制 PostgreSQL 便携版（bin/lib/share）"
New-Item -ItemType Directory -Path "$Out\pg" -Force | Out-Null
foreach ($d in @("bin","lib","share")) {
  Copy-Item "$PgBin\$d" "$Out\pg\$d" -Recurse -Force
}
Ok "pg\ 完成"

# ── 4. 数据库目录（先停库保证一致）──────────────────────────────────────────
Info "4/6 复制数据库目录（pgdata）"
& "$PgBin\bin\pg_ctl.exe" -D "$PgData" status *> $null
if ($LASTEXITCODE -eq 0) {
  Warn "检测到 PostgreSQL 在运行，停止中（保证数据一致）..."
  & "$PgBin\bin\pg_ctl.exe" -D "$PgData" -m fast stop *> $null
  Start-Sleep -Seconds 3
}
Copy-Item "$PgData" "$Out\pgdata" -Recurse -Force
Remove-Item "$Out\pgdata\postmaster.pid" -Force -ErrorAction SilentlyContinue
Remove-Item "$Out\pgdata\pg_wal\*.partial" -Force -ErrorAction SilentlyContinue
Ok "pgdata\ 完成"

# ── 5. 知识库 ───────────────────────────────────────────────────────────────
Info "5/6 复制知识库（knowledge.db + pocs + 工具箱）"
if (Test-Path "$KbDir\knowledge.db") {
  New-Item -ItemType Directory -Path "$Out\redteam" -Force | Out-Null
  Copy-Item "$KbDir\knowledge.db"  "$Out\redteam\knowledge.db" -Force
  if (Test-Path "$KbDir\settings.json") { Copy-Item "$KbDir\settings.json" "$Out\redteam\settings.json" -Force }
  Copy-Item "$KbDir\pocs" "$Out\redteam\pocs" -Recurse -Force
  if ($Full) {
    Warn "打包工具箱（~1.3G，慢）..."
    Copy-Item "$KbDir\toolkit" "$Out\redteam\toolkit" -Recurse -Force
    # 红队技能点名的 go/bin 工具
    $goBin = "$env:USERPROFILE\go\bin"
    if (Test-Path $goBin) {
      New-Item -ItemType Directory -Path "$Out\gobin" -Force | Out-Null
      foreach ($t in @("nuclei.exe","httpx.exe","subfinder.exe","ffuf.exe")) {
        if (Test-Path "$goBin\$t") { Copy-Item "$goBin\$t" "$Out\gobin\$t" -Force }
      }
      $nt = "$env:USERPROFILE\nuclei-templates"
      if (Test-Path $nt) {
        Warn "打包 nuclei 模板库（大，慢）..."
        Copy-Item $nt "$Out\nuclei-templates" -Recurse -Force
      }
    }
    Ok "工具箱 + go/bin + 模板库 完成"
  } else {
    Ok "redteam\ 完成（工具箱未打包，加 -Full 可带上）"
  }
} else {
  Warn "未找到知识库 $KbDir\knowledge.db，跳过"
}

# ── 6. 启动脚本 + 指南 ──────────────────────────────────────────────────────
Info "6/6 生成启停脚本与换机指南"
$bat = @'
@echo off
chcp 65001 >nul 2>&1
cd /d "%~dp0"
echo [*] 启动 PostgreSQL...
"%~dp0pg\bin\pg_ctl.exe" -D "%~dp0pgdata" -l "%~dp0pgdata\server.log" start
timeout /t 3 /nobreak >nul
echo [*] 启动 ARTEX: http://localhost:8787
"%~dp0app\artex.exe"
'@
Set-Content -Path "$Out\start.bat" -Value $bat -Encoding OEM
$stop= @'
@echo off
chcp 65001 >nul 2>&1
cd /d "%~dp0"
taskkill /IM artex.exe /F 2>nul
"%~dp0pg\bin\pg_ctl.exe" -D "%~dp0pgdata" -m fast stop
echo [*] 已停止
pause
'@
Set-Content -Path "$Out\stop.bat" -Value $stop -Encoding OEM

# 指南分两段拼，避免 here-string 里嵌 $(if) 导致解析失败
$kbLine = if (Test-Path "$KbDir\knowledge.db") { "273 条 POC + pocs 落盘" } else { "（无）" }
if ($Full) {
  $toolSection = @"
── 红队工具箱（已打包）────────────────────────────────────────

 redteam	oolkit\   fscan/gogo/suo5/subfinder/dnsx/chisel/frp/dirsearch 等
 gobin\             nuclei.exe / httpx.exe / subfinder.exe / ffuf.exe
 nuclei-templates\  模板库
 放到新机的 %%USERPROFILE%%\.dshedteam	oolkit 与 %%USERPROFILE%%\goin 下，
 红队技能就能全功能用（否则走技能自带的降级口径）。
"@
} else {
  $toolSection = @"
── 红队工具箱（未打包）────────────────────────────────────────

 红队 23 个技能依赖本机工具（nuclei/fscan/gogo/httpx/subfinder/ffuf/nmap），
 它们在原机的 %%USERPROFILE%%\.dshedteam	oolkit\ 与 %%USERPROFILE%%\goin\。
 本包没带（体积大）。要用红队技能就手动拷过去，否则技能会走降级口径。
 或重新打包时加 -Full 开关。
"@
}
$guide = @"
═══════════════════════════════════════════════════════════════════
 ARTEX 换机部署指南
═══════════════════════════════════════════════════════════════════

前提：新机也是 Windows x64。本包自带 PostgreSQL，无需另装。

── 两步跑起来 ──────────────────────────────────────────────────

 1) 整个包拷到新机（U盘/网盘），解压到任意路径，例如 D:rtex-pack

 2) 双击   start.bat
    → 自动起 PostgreSQL + ARTEX，浏览器开 http://localhost:8787

    登录：用户名 admin，密码用原机那个
    （jwt.key 已带过来，登录态沿用；忘了密码：
       apprtex.exe -reset-password  重设）

── 数据说明 ────────────────────────────────────────────────────

 app\     程序本体（artex.exe + config.json + jwt.key + 技能）
 data\    任务工作目录（脚本、证据、转录、流量）
 pgdata\  数据库目录 —— 全部业务数据（任务/漏洞/资产/LLM 配置）
 pg\      内置 PostgreSQL
 redteam\ 知识库（$kbLine），agent 开局自动查的就是它

── 换机后可能要改的 ────────────────────────────────────────────

 · config.json 里的 knowledge_dir
   如果新机上知识库不放在 %%USERPROFILE%%\.dshedteam，
   改成实际路径；没有就删掉这行（= 禁用知识库，agent 照常跑）

 · 端口冲突（8787 面板 / 8788 流量代理 / 15433 数据库）
   数据库端口改 pgdata\postgresql.conf 的 port，同步改 config.json
   面板端口：apprtex.exe -addr :其他端口

$toolSection

── LLM 配置 ─────────────────────────────────────────────────────

 在 pgdata 里（profile「deep」），已随包带过来。
 key 失效就在「系统配置 → LLM」里换一个。

═══════════════════════════════════════════════════════════════════
"@
Set-Content -Path "$Out\换机指南.txt" -Value $guide -Encoding UTF8

Ok "start.bat / stop.bat / 换机指南.txt 完成"

# ── 汇总 ─────────────────────────────────────────────────────────────────────
$size = (Get-ChildItem $Out -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ""
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Green
Write-Host " [+] 打包完成: $Out" -ForegroundColor Green
Write-Host "     总计: $([math]::Round($size/1MB,1)) MB" -ForegroundColor Green
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Green
Write-Host ""
Get-ChildItem $Out | ForEach-Object {
  if ($_.PSIsContainer) {
    $s = (Get-ChildItem $_.FullName -Recurse -File | Measure-Object -Property Length -Sum).Sum
    Write-Host ("     {0,-14} {1,8:N1} MB" -f $_.Name, ($s/1MB))
  }
}
Write-Host ""
Write-Host " 下一步：整个目录拷到新机 → 双击 start.bat"
Write-Host ""
