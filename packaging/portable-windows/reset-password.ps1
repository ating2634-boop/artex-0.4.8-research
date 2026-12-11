# ARTEX 登录密码重置 —— PowerShell 内核
#
# 密码以 bcrypt 哈希存在 settings.auth.password_hash 里，取不回明文。
# 本脚本删掉该行，程序下次打开页面会走「设置密码」流程。
#
# 由包根的重置密码.bat 调用：脚本本体在 <包根>\scripts\ 下，
# 所以包根 = 本文件所在目录的上一级。

$ErrorActionPreference = 'Stop'

function Say($msg, $color = 'Gray') { Write-Host "   $msg" -ForegroundColor $color }

Say ''
Say 'ARTEX 登录密码重置' 'Cyan'
Say '--------------------------------------------'
Say ''

# ── 环境检查 ────────────────────────────────────────────────
$root = Split-Path -Parent $PSScriptRoot
$psql = Join-Path $root 'pg\bin\psql.exe'
$isReady = Join-Path $root 'pg\bin\pg_isready.exe'
$cfgPath = Join-Path $root 'app\config.json'

if (-not (Test-Path $psql)) {
    Say '[x] 找不到 pg\bin\psql.exe —— 请把本文件放在 ARTEX 解压目录里（与 start.bat 同级）' 'Red'
    Say ''
    exit 1
}
if (-not (Test-Path $cfgPath)) {
    Say '[x] 找不到 app\config.json' 'Red'
    Say ''
    exit 1
}

try {
    $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
} catch {
    Say "[x] 读不了 app\config.json：$($_.Exception.Message)" 'Red'
    Say ''
    exit 1
}

$pgPass = $cfg.database.password
$pgPort = $cfg.database.port
if (-not $pgPass -or -not $pgPort) {
    Say '[x] config.json 里缺 database.password 或 database.port' 'Red'
    Say ''
    exit 1
}

Say "数据库: 127.0.0.1:$pgPort / artex"
Say ''

# ── 数据库必须在线 ──────────────────────────────────────────
& $isReady -h 127.0.0.1 -p $pgPort -q 2>$null
if ($LASTEXITCODE -ne 0) {
    Say '[x] 数据库没在运行。' 'Red'
    Say '    先双击 start.bat，等到提示「已就绪」，再运行本脚本。'
    Say ''
    exit 1
}

# ── 确认 ────────────────────────────────────────────────────
Say '本操作会清除 ARTEX 网页登录密码，之后打开页面重新设置。'
Say ''
$ans = Read-Host '   继续？[Y/N]'
if ($ans -notmatch '^[Yy]') {
    Say '已取消。'
    Say ''
    exit 0
}
Say ''

# ── 执行 ────────────────────────────────────────────────────
$env:PGPASSWORD = $pgPass
$env:PGCLIENTENCODING = 'UTF8'
$failed = $false
try {
    & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -q `
        -c "DELETE FROM settings WHERE key='auth.password_hash';" 2>&1 |
        ForEach-Object { "   $_" }
    if ($LASTEXITCODE -ne 0) { $failed = $true }
} finally {
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
    Remove-Item Env:\PGCLIENTENCODING -ErrorAction SilentlyContinue
}

if ($failed) {
    Say ''
    Say '[x] 执行失败，看上面的报错。' 'Red'
    Say ''
    exit 1
}

Say ''
Say '[ok] 密码已清除。' 'Green'
Say ''
Say '接下来：'
Say '  1. 双击 stop.bat 停止服务'
Say '  2. 双击 start.bat 重新启动'
Say '  3. 打开页面，会要求重新设置密码'
Say ''
