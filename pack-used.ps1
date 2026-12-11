# ══════════════════════════════════════════════════════════════════════════════
#  ARTEX 「在用部分」脱敏打包（给别人用）
#
#  只打你现在真正在用的东西，不塞全量：
#    · 技能：只带 agent_skill_visibility 里绑定给 agent 的那 N 个
#            （未绑定的 playwright-cli / reverse-skill-router / scopesentry 不进包）
#    · MCP ：带配置骨架，但**凭据全部换成占位符**（对方填自己的）
#    · 数据库：从零 initdb 空库（首次启动自动 seed agents/tools/prompts）
#    · 知识库：273 条 POC 深度脱敏（靶标域名/IP/裸标识 → 占位符）
#    · 内置提示词/拦截规则/工具目录：由 ARTEX 开机自举，无需带
#
#  用法：
#     powershell -NoProfile -ExecutionPolicy Bypass -File pack-used.ps1
#     powershell ... -File pack-used.ps1 -Out E:\artex-share -WithTools
# ══════════════════════════════════════════════════════════════════════════════
[CmdletBinding()]
param(
  [string]$Out      = "D:\artex-share",
  [string]$ArtexDir = "D:\ARTEX",
  [string]$PgBin    = "D:\pgsql",
  [string]$KbDir    = "$env:USERPROFILE\.dsh\redteam",
  [string]$PgDsn    = "",          # 留空则从 $ArtexDir\config.json 读
  [switch]$WithTools               # 连红队工具箱一起给（+1.3G）
)

$ErrorActionPreference = "Stop"
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "ARTEX 「在用部分」脱敏打包" -ForegroundColor White
Write-Host "  源: $ArtexDir"
Write-Host "  出: $Out"
Write-Host ""

if (-not (Test-Path "$ArtexDir\artex.exe")) { Die "找不到 $ArtexDir\artex.exe" }
if (-not (Test-Path "$PgBin\bin\pg_ctl.exe")) { Die "找不到 PostgreSQL: $PgBin\bin\pg_ctl.exe" }
if (-not (Test-Path "$PgBin\bin\initdb.exe")) { Die "找不到 initdb.exe" }

# 从 config.json 读连接参数。不能用 URI 拼（密码里的 # 会被当 fragment 截断），
# 改用 psql 位置参数 + PGPASSWORD 环境变量。
$c = Get-Content "$ArtexDir\config.json" -Raw | ConvertFrom-Json
$db = $c.database
$env:PGPASSWORD = $db.password
$psql = "$PgBin\bin\psql.exe"

# Q 执行一条 psql 查询并返回行。sep 非空则指定列分隔符。
function Q([string]$sql, [string]$sep) {
  $a = @("-h", "$($db.host)", "-p", "$($db.port)", "-U", "$($db.user)", "-d", "$($db.dbname)", "-t", "-A")
  if ($sep) { $a += @("-F", $sep) }
  $a += @("-c", $sql)
  & $psql @a 2>$null
}

if (Test-Path $Out) {
  $ans = Read-Host "[!] 输出目录已存在，清空重建? (y/n)"
  if ($ans -ne "y") { Die "已取消" }
  Remove-Item -Recurse -Force $Out
}
New-Item -ItemType Directory -Path $Out -Force | Out-Null

# ── 1. 查「在用」清单 ────────────────────────────────────────────────────────
Info "1/6 查询当前在用清单"
$boundSkills = @(Q "SELECT DISTINCT skill_name FROM agent_skill_visibility WHERE enabled ORDER BY 1" | Where-Object { $_ -and $_.Trim() })
$mcpRows = @(Q "SELECT name,transport,coalesce(command,''),coalesce(args::text,'[]'),coalesce(env::text,'{}'),enabled FROM mcp_servers WHERE enabled ORDER BY id" "|")
Ok "  在用技能 $($boundSkills.Count) 个；启用 MCP $($mcpRows.Count) 个"

# ── 2. 程序本体 + 只在用的技能 ───────────────────────────────────────────────
Info "2/6 复制程序本体与在用技能"
New-Item -ItemType Directory -Path "$Out\app\skills" -Force | Out-Null
Copy-Item "$ArtexDir\artex.exe" "$Out\app\artex.exe" -Force
$copied = 0
foreach ($s in $boundSkills) {
  $src = Join-Path $ArtexDir "skills\$s"
  if (Test-Path $src) { Copy-Item $src "$Out\app\skills\$s" -Recurse -Force; $copied++ }
  else { Warn "  技能目录缺失: $s" }
}
Ok "  已带 $copied/$($boundSkills.Count) 个在用技能"

# ── 3. 脱敏 config.json（BOM-less；无 knowledge_dir / 无 key）────────────────
Info "3/6 生成脱敏 config.json"
$cfg = [ordered]@{
  database = [ordered]@{
    host = "127.0.0.1"; port = 15433; user = "postgres"
    password = "CHANGE_ME"; dbname = "artex"; sslmode = "disable"
  }
}
[System.IO.File]::WriteAllText("$Out\app\config.json", ($cfg | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($false)))
Ok ""

# ── 4. PostgreSQL + 空库 ─────────────────────────────────────────────────────
Info "4/6 复制 PostgreSQL 并建空库"
New-Item -ItemType Directory -Path "$Out\pg" -Force | Out-Null
foreach ($d in @("bin","lib","share")) { Copy-Item "$PgBin\$d" "$Out\pg\$d" -Recurse -Force }

$newData = "$Out\pgdata-empty"
$chars = @(); $chars += [char[]](48..57); $chars += [char[]](65..90); $chars += [char[]](97..122)
$pgPw = -join (1..16 | ForEach-Object { $chars | Get-Random })
$pwFile = "$Out\.pgtmp"; Set-Content -Path $pwFile -Value $pgPw -Encoding ASCII -NoNewline
& "$PgBin\bin\initdb.exe" -D $newData -U postgres --auth=scram-sha-256 --pwfile=$pwFile -E UTF8 --locale=C *> $null
Remove-Item $pwFile -Force
if (-not (Test-Path "$newData\PG_VERSION")) { Die "initdb 失败" }
Add-Content "$newData\postgresql.conf" "`n# ARTEX: 本机监听`nlisten_addresses = '127.0.0.1'`nport = 15433"
$cfg2 = (Get-Content "$Out\app\config.json" -Raw) -replace 'CHANGE_ME', $pgPw
[System.IO.File]::WriteAllText("$Out\app\config.json", $cfg2, (New-Object System.Text.UTF8Encoding($false)))
Ok "  空库已建（密码随机，已写入 config.json）"

# ── 5. MCP 骨架（凭据换占位符）+ 脱敏知识库 ──────────────────────────────────
Info "5/6 导出 MCP 骨架 + 脱敏知识库"
$mcpOut = @()
foreach ($row in $mcpRows) {
  $parts = $row.Split('|')
  $envJson = $parts[4]
  # 凭据字段全部换成占位符：对方填自己的
  $envJson = $envJson -replace 'Bearer\s+[^"]+', 'Bearer REPLACE_WITH_YOUR_TOKEN'
  $envJson = $envJson -replace '"FOFA_KEY"\s*:\s*"[^"]*"', '"FOFA_KEY": "REPLACE_WITH_YOUR_FOFA_KEY"'
  $envJson = $envJson -replace '"FOFA_EMAIL"\s*:\s*"[^"]*"', '"FOFA_EMAIL": "you@example.com"'
  $envJson = $envJson -replace '"[A-Za-z0-9_\-]{24,}"', '"REPLACE_WITH_YOUR_KEY"'
  $mcpOut += [ordered]@{
    name = $parts[0]; transport = $parts[1]; command = $parts[2]
    args = ($parts[3] | ConvertFrom-Json); env = ($envJson | ConvertFrom-Json)
    note = "凭据为占位符，请填自己的；command/args 里的绝对路径需按新机调整"
  }
}
[System.IO.File]::WriteAllText("$Out\mcp-骨架.json", ($mcpOut | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))
Ok "  MCP 骨架已导出（$($mcpOut.Count) 个，凭据已替换为占位符）"

if (Test-Path "$KbDir\knowledge.db") {
  New-Item -ItemType Directory -Path "$Out\redteam" -Force | Out-Null
  Copy-Item "$KbDir\knowledge.db" "$Out\redteam\knowledge.db" -Force
  Copy-Item "$KbDir\pocs" "$Out\redteam\pocs" -Recurse -Force
  $desens = Join-Path $ArtexDir "tools\desensitize.py"
  if (Test-Path $desens) {
    & python $desens "$Out\redteam" --apply
    if ($LASTEXITCODE -ne 0) { Warn "  脱敏返回非 0，请人工核验" }
  } else { Warn "  缺 tools\desensitize.py，知识库未深度脱敏！" }
  if ($WithTools) { Warn "  打包工具箱…"; Copy-Item "$KbDir\toolkit" "$Out\redteam\toolkit" -Recurse -Force }
  Ok "  知识库已脱敏"
} else { Warn "  未找到知识库" }

# ── 6. 启停 + 说明 ───────────────────────────────────────────────────────────
Info "6/6 生成启停脚本与说明"
$bat = @'
@echo off
chcp 65001 >nul 2>&1
cd /d "%~dp0"
if not exist "pgdata\PG_VERSION" ( ren "pgdata-empty" "pgdata" )
echo [*] 启动 PostgreSQL...
"%~dp0pg\bin\pg_ctl.exe" -D "%~dp0pgdata" -l "%~dp0pgdata\server.log" start
timeout /t 3 /nobreak >nul
echo [*] 启动 ARTEX: http://localhost:8787
"%~dp0app\artex.exe"
'@
Set-Content -Path "$Out\start.bat" -Value $bat -Encoding OEM
$stop = @'
@echo off
chcp 65001 >nul 2>&1
cd /d "%~dp0"
taskkill /IM artex.exe /F 2>nul
"%~dp0pg\bin\pg_ctl.exe" -D "%~dp0pgdata" -m fast stop
echo [*] 已停止
pause
'@
Set-Content -Path "$Out\stop.bat" -Value $stop -Encoding OEM

if ($WithTools) {
  $toolSec = @"
── 红队工具箱（已附带）────────────────────────────────────────

 redteam	oolkit\ 解压到上面同一位置即可。
"@
} else {
  $toolSec = @"
── 红队工具 ────────────────────────────────────────────────────

 技能依赖本机工具（nuclei/fscan/gogo/httpx/ffuf/nmap），本包未带。
 缺工具时技能会走自带的降级口径。
"@
}
$readme = @"
═══════════════════════════════════════════════════════════════════
 ARTEX 部署说明
═══════════════════════════════════════════════════════════════════

前提：Windows x64，自带 PostgreSQL，无需另装。

── 跑起来 ──────────────────────────────────────────────────────

 1) 解压到任意目录，例如 D:rtex
 2) 双击 start.bat （首次自动初始化空库并启动）
    浏览器开 http://localhost:8787 ，按引导设管理员密码
 3) 进「系统配置 → LLM」填自己的模型 API（不填 agent 不工作）

── 包内清单 ────────────────────────────────────────────────────

 app\          程序 + $skillCount 个在用技能
 pg\           内置 PostgreSQL（本机 15433）
 pgdata-empty\ 全新空库（首启自举 agents/tools/内置提示词）
 redteam\      知识库（已脱敏：靶标与凭据已替换，技术内容保留）
 mcp-骨架.json MCP 配置骨架 —— 凭据是占位符，需填自己的

── MCP 怎么启用 ────────────────────────────────────────────────

 见 mcp-骨架.json。里面的 MCP 需要你自己准备凭据与依赖：
   github-mcp / censys-platform  填 token
   fofa                           填 FOFA_KEY + 邮箱
   redteam                        需本机有 .artex-mcp
edteam-mcp
   chrome-bridge                  需本机跑 Chrome 桥接
 用不到的删掉即可。command/args 里的绝对路径按新机改。

── 知识库怎么启用 ──────────────────────────────────────────────

 把 redteam\ 放到固定位置（如 %USERPROFILE%\.dsh
edteam），
 在 app\config.json 加一行：
     "knowledge_dir": "C:/Users/你的用户名/.dsh/redteam"
 重启后日志出现「知识库已加载」即成功。

$toolSec

── 端口 ────────────────────────────────────────────────────────

 8787 控制台 / 8788 流量代理 / 15433 PostgreSQL

═══════════════════════════════════════════════════════════════════
"@
Set-Content -Path "$Out\部署说明.txt" -Value $readme -Encoding UTF8
Ok ""

$skillCount = $copied
$size = (Get-ChildItem $Out -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ""
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Green
Write-Host " [+] 完成: $Out   总计 $([math]::Round($size/1MB,1)) MB" -ForegroundColor Green
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Green
Get-ChildItem $Out | ForEach-Object {
  if ($_.PSIsContainer) {
    $s = (Get-ChildItem $_.FullName -Recurse -File | Measure-Object -Property Length -Sum).Sum
    Write-Host ("     {0,-16} {1,8:N1} MB" -f $_.Name, ($s/1MB))
  }
}
Write-Host ""
Write-Host " 不含：你的任务/漏洞/资产/LLM key/日志/转录/流量/MCP 凭据" -ForegroundColor Yellow
Write-Host ""
