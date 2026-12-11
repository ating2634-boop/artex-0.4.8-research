# ARTEX 停止（PowerShell 实现）
#
# 与 启动ARTEX.bat 同理：逻辑放 PS1，避开 cmd 的代码页与 Unix 工具冲突。
# 先停 ARTEX（给在途任务 3 秒收尾），再 fast 模式停 PG（不丢已提交数据）。

$ErrorActionPreference = 'Continue'
$root   = if (Test-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'artex.exe')) {
            Split-Path -Parent $PSScriptRoot
          } else { 'D:\ARTEX' }
# 与 start-artex.ps1 一样：pgsql 可能在 art ex.exe 同级，也可能在部署根，自动定位。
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

function Test-Port($port) {
  [bool](netstat -an | Select-String ":$port\s.*LISTENING")
}

Write-Host ""
Write-Host "  ARTEX 停止" -ForegroundColor White
Write-Host "  --------------------------------------------"

# ── ARTEX：先优雅，3 秒后仍在就强杀 ──────────────────────────────────────────
$procs = @(Get-Process artex -ErrorAction SilentlyContinue)
if ($procs.Count -gt 0) {
  Write-Host "  [1/2] 停止 ARTEX（先让在途任务收尾）..." -ForegroundColor Cyan
  $procs | Stop-Process -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 3
  $left = @(Get-Process artex -ErrorAction SilentlyContinue)
  if ($left.Count -gt 0) {
    Write-Host "        仍在运行，强制结束" -ForegroundColor Yellow
    $left | Stop-Process -Force -ErrorAction SilentlyContinue
  }
} else {
  Write-Host "  [1/2] ARTEX 没在运行" -ForegroundColor DarkGray
}

# ── PostgreSQL：fast 模式 ────────────────────────────────────────────────────
if (Test-Port 15433) {
  Write-Host "  [2/2] 停止 PostgreSQL ..." -ForegroundColor Cyan
  & "$pgBin\pg_ctl.exe" -D $pgData -m fast stop | Out-Null
} else {
  Write-Host "  [2/2] PostgreSQL 没在运行" -ForegroundColor DarkGray
}

Write-Host "  --------------------------------------------"
Write-Host "  已停止。" -ForegroundColor Green
Write-Host ""
Start-Sleep -Seconds 2
