$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$pgData = Join-Path $root 'pgdata'

Get-Process artex -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 1
if (Test-Path (Join-Path $pgData 'PG_VERSION')) {
  & (Join-Path $root 'pgsql\bin\pg_ctl.exe') -D $pgData -m fast stop 2>$null | Out-Null
}
Write-Host "已停止。"
