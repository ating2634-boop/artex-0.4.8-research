param(
  [int]$PgPort = 15433,
  [string]$DbPassword = ""
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
if ($root -match '[^\x00-\x7F]') {
  throw "包所在路径含中文/全角字符（$root），initdb 无法在该路径下建库。请把整个文件夹移动到纯英文路径（如 D:\ARTEX-Friend）后重新运行。"
}
$pgBin = Join-Path $root 'pgsql\bin'
$pgData = Join-Path $root 'pgdata'
$artexDir = Join-Path $root 'ARTEX'

if (netstat -an | Select-String ":$PgPort\s.*LISTENING") {
  $alt = $null
  foreach ($p in 15434..15444) {
    if (-not (netstat -an | Select-String ":$p\s.*LISTENING")) { $alt = $p; break }
  }
  if (-not $alt) { throw "15433-15444 端口全部被占用，请手动指定：powershell -File init-db.ps1 -PgPort 端口号" }
  Write-Host "端口 $PgPort 已被其它程序占用，自动改用 $alt"
  $PgPort = $alt
}

if (-not (Test-Path (Join-Path $pgBin 'initdb.exe'))) { throw "找不到 pgsql\bin\initdb.exe，包不完整" }
if (Test-Path (Join-Path $pgData 'PG_VERSION')) {
  if (Test-Path (Join-Path $artexDir 'config.json')) { Write-Host "数据库已初始化：$pgData"; exit 0 }
  Write-Host "检测到上次未完成的初始化残留（pgdata 存在但 config.json 缺失），清除后重新初始化..."
  Start-Process -FilePath (Join-Path $pgBin 'pg_ctl.exe') -ArgumentList '-D', ('"' + $pgData + '"'), '-m', 'fast', 'stop' -Wait -WindowStyle Hidden | Out-Null
  Remove-Item -Recurse -Force $pgData
}

if (-not $DbPassword) {
  $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  $DbPassword = -join (1..24 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
}

New-Item -ItemType Directory -Force -Path $pgData | Out-Null
$pwFile = Join-Path $env:TEMP ("artex-pg-" + [guid]::NewGuid().ToString('N') + ".txt")
Set-Content -LiteralPath $pwFile -Value $DbPassword -NoNewline -Encoding ascii
try {
  & (Join-Path $pgBin 'initdb.exe') -D $pgData -U postgres -A scram-sha-256 --pwfile=$pwFile -E UTF8 --locale=C | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "initdb 失败（退出码 $LASTEXITCODE）" }
} finally {
  Remove-Item -LiteralPath $pwFile -Force -ErrorAction SilentlyContinue
}

$log = Join-Path $pgData 'server.log'
$err = Join-Path $pgData 'server.err.log'
$proc = Start-Process -FilePath (Join-Path $pgBin 'postgres.exe') -ArgumentList '-D', ('"' + $pgData + '"'), '-p', $PgPort -RedirectStandardOutput $log -RedirectStandardError $err -WindowStyle Hidden -PassThru
$ok = $false
for ($i = 0; $i -lt 60; $i++) {
  if ($proc.HasExited) { throw "postgres 进程启动后立即退出，见 $err" }
  if (netstat -an | Select-String ":$PgPort\s.*LISTENING") { $ok = $true; break }
  Start-Sleep -Seconds 1
}
if (-not $ok) { throw "PostgreSQL 未能在 60 秒内启动，见 $err" }

$env:PGPASSWORD = $DbPassword
& (Join-Path $pgBin 'createdb.exe') -h 127.0.0.1 -p $PgPort -U postgres artex
if ($LASTEXITCODE -ne 0) { throw "创建 artex 数据库失败" }
# 破甲模式默认开关不在这里预置：此刻 settings 表还没建（由 ARTEX 首次启动迁移创建），
# 插入必然失败。真正的默认（破甲开关 + 预设 + 拦截规则）由 start-app.ps1 在面板就绪后
# 一次性应用 defaults.sql 完成。
Write-Host "破甲默认配置将在首次启动后自动应用（见 启动.bat 的输出）"
& (Join-Path $pgBin 'pg_ctl.exe') -D $pgData -m fast stop | Out-Null
# 停库没停干净会留下 postmaster.pid，下次 postgres.exe 见到锁文件会立刻退出，
# 表现就是「启动后立即退出」。这里兜一道。
if (Test-Path (Join-Path $pgData 'postmaster.pid')) {
  Start-Sleep -Seconds 2
  if (Test-Path (Join-Path $pgData 'postmaster.pid')) {
    Remove-Item -LiteralPath (Join-Path $pgData 'postmaster.pid') -Force -ErrorAction SilentlyContinue
    Write-Host "已清理初始化残留的 postmaster.pid"
  }
}

$cfg = [ordered]@{
  database = [ordered]@{
    host = '127.0.0.1'; port = $PgPort; user = 'postgres';
    password = $DbPassword; dbname = 'artex'; sslmode = 'disable'
  }
  knowledge_dir = (Join-Path $root 'redteam')
  callback_addr = ''
  tunnel_port_range = '24000-25000'
  task_proxy_port_range = '25100-25199'
}
$json = $cfg | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText((Join-Path $artexDir 'config.json'), $json, (New-Object System.Text.UTF8Encoding($false)))

Write-Host ""
Write-Host "初始化完成。数据库密码已写入 ARTEX\config.json，不需要记。"
Write-Host "下一步：双击 启动.bat，浏览器打开 http://127.0.0.1:8787 设置登录密码。"
