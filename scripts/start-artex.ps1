# ARTEX 一键启动（PowerShell 实现）
#
# 为什么是 .ps1 而不是纯 .bat：本机是中文 Windows（代码页 936/GBK），cmd.exe 按 GBK
# 读批处理，脚本里的中文极易乱码；PowerShell 原生 UTF-8、工具是内置 cmdlet，没这些坑。
# 外层 启动ARTEX.bat 只做一行 ASCII 转发。
#
# 逻辑：PG 没跑就起它（等它真监听）→ ARTEX 没跑就起它（等它真监听）→ 打印地址。
# 默认【不自动打开浏览器】（双击启动就是为了后台跑起来，不想被浏览器打断）；
# 需要自动开就手工执行：powershell -ExecutionPolicy Bypass -File scripts\start-artex.ps1 -Open
param([switch]$Open)
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot     # 本文件在 scripts\ 下，根目录是上一级
if (-not (Test-Path (Join-Path $root 'artex.exe'))) { $root = 'D:\ARTEX' }

# PostgreSQL 的位置不能写死：不同部署里 pgsql 可能和 art ex.exe 同级，也可能在
# 部署根（ARTEX\ 的上一级）。按「谁里面有 bin\postgres.exe」来自动定位，
# 最后才回退到老的 D:\pgsql。
$pgBin = $null
$pgData = $null
foreach ($cand in @((Split-Path -Parent $root), $root, 'D:\')) {
  $p = Join-Path $cand 'pgsql'
  if (Test-Path (Join-Path $p 'bin\postgres.exe')) {
    $pgBin  = Join-Path $p 'bin'
    $pgData = Join-Path $cand 'pgdata'
    break
  }
}
if (-not $pgBin) {
  $pgBin  = 'D:\pgsql\bin'
  $pgData = 'D:\pgdata'
}
$url    = 'http://localhost:8787'

# 端口以 ARTEX\config.json 为准（初始化时可能落在非默认端口，被占用时会顺延）。
$pgPort = 15433
$cfgPath = Join-Path $root 'config.json'
if (Test-Path $cfgPath) {
  try {
    $c = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
    if ($c.database -and $c.database.port) { $pgPort = [int]$c.database.port }
  } catch { }
}

function Test-Port($port) {
  # 只认「有进程在监听」——比 Test-NetConnection 快且不产生额外连接
  $r = netstat -an | Select-String ":$port\s.*LISTENING"
  return [bool]$r
}
function Wait-Port($port, $seconds, $what) {
  for ($i = 0; $i -lt $seconds; $i++) {
    if (Test-Port $port) { return $true }
    Start-Sleep -Seconds 1
  }
  Write-Host "  [x] $what $seconds 秒内没起来" -ForegroundColor Red
  return $false
}

Write-Host ""
Write-Host "  ARTEX 一键启动" -ForegroundColor White
Write-Host "  --------------------------------------------"

# ── 1. PostgreSQL ────────────────────────────────────────────────────────────
if (Test-Port $pgPort) {
  Write-Host "  [1/3] PostgreSQL 已在运行" -ForegroundColor DarkGray
} else {
  Write-Host "  [1/3] 启动 PostgreSQL ..." -ForegroundColor Cyan
  # 不要用 pg_ctl start —— Windows 上它会挂死（pg_ctl 去读 postgres 的 stdout 管道等
  # EOF，而 postgres 永不关闭这个管道）。直接后台拉起 postgres.exe，输出重定向到文件。
  if (-not (Get-Process postgres -ErrorAction SilentlyContinue)) {
    Remove-Item "$pgData\postmaster.pid" -Force -ErrorAction SilentlyContinue
  }
  Start-Process -FilePath "$pgBin\postgres.exe" -ArgumentList '-D', $pgData, '-p', $pgPort `
    -RedirectStandardOutput "$pgData\server.log" -RedirectStandardError "$pgData\server.err.log" `
    -WindowStyle Hidden
  # 重启后可能要做崩溃恢复，给足 60 秒
  if (-not (Wait-Port $pgPort 60 'PostgreSQL')) {
    Write-Host "      看日志：$pgData\server.log" -ForegroundColor Yellow
    Read-Host "  按回车退出"
    exit 1
  }
}

# ── 2. ARTEX ─────────────────────────────────────────────────────────────────
$artexRunning = @(Get-Process artex -ErrorAction SilentlyContinue).Count -gt 0
if ($artexRunning -or (Test-Port 8787)) {
  Write-Host "  [2/3] ARTEX 已在运行" -ForegroundColor DarkGray
} else {
  Write-Host "  [2/3] 启动 ARTEX ..." -ForegroundColor Cyan
  # 走官方 start.bat（守护：崩溃自动重拉 + 支持页面一键更新），隐藏窗口后台跑
  Start-Process -FilePath (Join-Path $root 'start.bat') -WorkingDirectory $root -WindowStyle Hidden
  if (-not (Wait-Port 8787 40 'ARTEX')) {
    Write-Host "      看日志：$root\data\artex-err.log" -ForegroundColor Yellow
    Read-Host "  按回车退出"
    exit 1
  }
}

# ── 3. 浏览器（默认不自动开）──────────────────────────────────────────────────
if ($Open) {
  Write-Host "  [3/3] 打开浏览器 ..." -ForegroundColor Cyan
  Start-Process $url
} else {
  Write-Host "  [3/3] 不自动打开浏览器" -ForegroundColor DarkGray
}

Write-Host "  --------------------------------------------"
Write-Host "  已就绪: $url" -ForegroundColor Green
Write-Host "  要开界面：自己打开上面的地址（或再执行本脚本加 -Open）" -ForegroundColor DarkGray
Write-Host "  停止: 双击「停止ARTEX.bat」" -ForegroundColor DarkGray
Write-Host ""
Start-Sleep -Seconds 2
