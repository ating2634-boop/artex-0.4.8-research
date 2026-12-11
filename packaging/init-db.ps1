# ══════════════════════════════════════════════════════════════════════════════
#  init-db.ps1 —— 在目标机器上就地初始化数据库
#
#  为什么不在打包机上预建 pgdata：
#    initdb 产出的数据目录带 Windows ACL（只授予创建它的那个用户），
#    并且 pg_control 里记着与机器相关的标识。换机器/换用户可能直接
#    "permission denied"，而这个包是要发给别人的 —— 所以改成目标机器自己建。
#
#  做了什么：
#    1. 生成 16 位随机口令
#    2. 写进 app\config.json（替换 CHANGE_ME）
#    3. initdb 建库（UTF8 + locale=C，跨语言环境一致）
#    4. 追加本机监听配置（127.0.0.1:15433）
#
#  幂等：pgdata\PG_VERSION 已存在就跳过，不会覆盖已有数据。
# ══════════════════════════════════════════════════════════════════════════════
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Root
)

$ErrorActionPreference = "Stop"
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

$Root   = (Resolve-Path $Root).Path.TrimEnd('\')
$CfgPath = Join-Path $Root "app\config.json"
$PgData  = Join-Path $Root "pgdata"
$InitDb  = Join-Path $Root "pg\bin\initdb.exe"

if (-not (Test-Path $CfgPath)) { Die "找不到 $CfgPath" }
if (-not (Test-Path $InitDb))  { Die "找不到 initdb：$InitDb（PostgreSQL 未随包）" }

# ── 路径必须纯 ASCII ────────────────────────────────────────────────────────
# PostgreSQL 的 initdb 在中文 Windows 上会把路径按 GBK 转 UTF-8，遇到中文/空格
# 之外的非法字节直接 FATAL: invalid byte sequence for encoding "UTF8"。
# 8.3 短路径也不一定可用（NTFS 可能没生成短名），所以只能在这里拦下来并给出指引，
# 而不是让用户对着一堆编码错误发懵。
if ($Root -match '[^\x00-\x7F]') {
  Write-Host ""
  Write-Host "  ✗ 解压路径里含中文或特殊字符：" -ForegroundColor Red
  Write-Host "      $Root" -ForegroundColor Yellow
  Write-Host ""
  Write-Host "    PostgreSQL 的 initdb 在中文路径下会直接失败（编码错误），" -ForegroundColor Gray
  Write-Host "    这是它本身的限制，不是本程序的问题。" -ForegroundColor Gray
  Write-Host ""
  Write-Host "    请把整个目录挪到纯英文路径再启动，例如：" -ForegroundColor Cyan
  Write-Host "      D:\artex" -ForegroundColor White
  Write-Host "      C:\tools\artex" -ForegroundColor White
  Write-Host "      E:\artex" -ForegroundColor White
  Write-Host ""
  exit 1
}

# 已经有库就什么都不做（重复启动 / 用户自己建过）
if (Test-Path (Join-Path $PgData "PG_VERSION")) {
  Ok "数据库已存在，跳过初始化"
  exit 0
}

# ── 1. 随机口令 ─────────────────────────────────────────────────────────────
# 只用字母数字：避免在 JSON / 连接串 / shell 里需要转义
$chars = @()
$chars += [char[]](48..57)
$chars += [char[]](65..90)
$chars += [char[]](97..122)
$pw = -join (1..16 | ForEach-Object { $chars | Get-Random })

# ── 2. 写回 config.json（无 BOM，否则 Go 会报「未提供 database」）─────────────
$cfg = Get-Content $CfgPath -Raw | ConvertFrom-Json
$cfg.database.password = $pw
$json = $cfg | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($CfgPath, $json, (New-Object System.Text.UTF8Encoding($false)))
Ok "已生成数据库口令并写入 config.json"

# ── 3. initdb ──────────────────────────────────────────────────────────────
$pwFile = Join-Path $env:TEMP ("artex-pgpw-" + [guid]::NewGuid().ToString("N"))
# --pwfile 要求文件里只有口令本身、不带换行；ASCII 编码避免任何编码歧义
[System.IO.File]::WriteAllText($pwFile, $pw, [System.Text.Encoding]::ASCII)

Info "初始化数据库（首次约需 10–30 秒）..."
try {
  $out = & $InitDb -D "$PgData" -U postgres --auth=scram-sha-256 --pwfile="$pwFile" -E UTF8 --locale=C 2>&1
  if ($LASTEXITCODE -ne 0) {
    $msg = ($out | Out-String)
    Die "initdb 失败（退出码 $LASTEXITCODE）`n$msg`n`n常见原因：`n  · 解压路径权限不足（换到 D:\ 或用户目录下试试）`n  · 杀软拦截 initdb.exe（加白名单）`n  · 磁盘空间不足"
  }
}
finally {
  Remove-Item $pwFile -Force -ErrorAction SilentlyContinue
}

if (-not (Test-Path (Join-Path $PgData "PG_VERSION"))) { Die "initdb 未产出 PG_VERSION，初始化失败" }
Ok "数据库已初始化：$PgData"

# ── 4. 本机监听配置 ─────────────────────────────────────────────────────────
# 只监听回环，端口与 config.json 保持一致
$port = $cfg.database.port
if (-not $port) { $port = 15433 }
$confFile = Join-Path $PgData "postgresql.conf"
$extra = "`n# ==== ARTEX 部署追加 ====`nlisten_addresses = '127.0.0.1'`nport = $port`n"
[System.IO.File]::AppendAllText($confFile, $extra, (New-Object System.Text.UTF8Encoding($false)))
Ok "已设置监听 127.0.0.1:$port"
