param([switch]$Open)
$ErrorActionPreference = 'Stop'

# PostgreSQL 服务端有一条硬规则：不允许以管理员（提权）身份运行，直接
# 「不允许管理员权限的用户运行 PostgreSQL 服务器」。与其让用户对着这句
# 英文/翻译发呆，不如在这里早退并给出可照做的解法。
$isElevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isElevated) {
  Write-Host ""
  Write-Host "!! 这个窗口是以管理员身份打开的，PostgreSQL 不允许这样启动。" -ForegroundColor Yellow
  Write-Host "   请关掉它，直接双击 启动.bat —— 不要右键「以管理员身份运行」。" -ForegroundColor Yellow
  Write-Host ""
  Write-Host "   如果这台机器只有管理员账户、且 UAC 已关闭（双击也是提权），改用受限令牌启动：" -ForegroundColor Yellow
  Write-Host "     runas /trustlevel:0x20000 `"cmd /c 启动.bat`"" -ForegroundColor Yellow
  Write-Host "   或者新建一个普通用户来跑这个包。" -ForegroundColor Yellow
  Write-Host ""
  Read-Host "按回车退出"
  exit 1
}
$root = $PSScriptRoot
if ($root -match '[^\x00-\x7F]') {
  throw "包所在路径含中文/全角字符（$root），数据库无法在该路径下运行。请把整个文件夹移动到纯英文路径（如 D:\ARTEX-Friend）后重试。"
}

# 端口以 ARTEX\config.json 为准（初始化时可能用了 -PgPort 自定义端口）
$pgPort = 15433
$cfgPath = Join-Path $root 'ARTEX\config.json'
if (Test-Path $cfgPath) {
  try {
    $cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
    if ($cfg.database -and $cfg.database.port) { $pgPort = [int]$cfg.database.port }
  } catch { Write-Warning "读取 config.json 端口失败，按 15433 处理: $($_.Exception.Message)" }
}

if (-not (Test-Path (Join-Path $root 'pgdata\PG_VERSION'))) {
  throw "还没有初始化数据库，请先运行 初始化数据库.bat"
}

$env:DSH_HOME = $root
$env:ARTEX_KB_DIR = Join-Path $root 'redteam'
$env:ARTEX_HOME = Join-Path $root 'ARTEX'
$env:PATH = (Join-Path $root 'pgsql\bin') + ';' + $env:PATH

# nuclei 模板：包内自带一份，首次启动时链接到用户目录，agent 直接跑 nuclei 即可找到
$tpl = Join-Path $root 'nuclei-templates'
$userTpl = Join-Path $env:USERPROFILE 'nuclei-templates'
if ((Test-Path $tpl) -and -not (Test-Path $userTpl)) {
  try { New-Item -ItemType Junction -Path $userTpl -Target $tpl | Out-Null } catch { Write-Warning "链接 nuclei 模板失败: $($_.Exception.Message)" }
}

# Python 工具：自动识别本机 Python（3.13 复用包内 venv；其它 3.9+ 重建 venv）
. (Join-Path $root 'python-setup.ps1')
$ErrorActionPreference = 'Stop'

# 包内自带 Java / Nmap
$javaHome = Join-Path $root 'java'
if (Test-Path (Join-Path $javaHome 'bin\java.exe')) {
  $env:JAVA_HOME = $javaHome
  $env:PATH = (Join-Path $javaHome 'bin') + ';' + $env:PATH
}
$nmapDir = Join-Path $root 'nmap'
if (Test-Path (Join-Path $nmapDir 'nmap.exe')) { $env:PATH = $nmapDir + ';' + $env:PATH }

# 启动 PostgreSQL
if (-not (netstat -an | Select-String ":$pgPort\s.*LISTENING")) {
  $pgData = Join-Path $root 'pgdata'
  # 断电/强制重启会留下 postmaster.pid，postgres.exe 见到锁文件会立刻退出，
  # 表现就是「启动后立即退出」。进程其实已经没了，清掉锁再起。
  $pidFile = Join-Path $pgData 'postmaster.pid'
  if (Test-Path $pidFile) {
    & (Join-Path $root 'pgsql\bin\pg_ctl.exe') -D $pgData status *> $null
    if ($LASTEXITCODE -ne 0) {
      Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
      Write-Host "检测到上次异常退出的残留锁文件（postmaster.pid），已清理"
    }
  }
  Write-Host "启动 PostgreSQL ..."
  $proc = Start-Process -FilePath (Join-Path $root 'pgsql\bin\postgres.exe') -ArgumentList '-D', ('"' + $pgData + '"'), '-p', $pgPort -RedirectStandardOutput (Join-Path $pgData 'server.log') -RedirectStandardError (Join-Path $pgData 'server.err.log') -WindowStyle Hidden -PassThru
  $ok = $false
  for ($i = 0; $i -lt 60; $i++) {
    if ($proc.HasExited) {
      # 别让用户自己去翻日志：把 postgres 的实际报错直接怼到屏幕上
      Write-Host "---- pgdata\server.err.log ----" -ForegroundColor Yellow
      $errLog = Join-Path $pgData 'server.err.log'
      if (Test-Path $errLog) { Get-Content -LiteralPath $errLog -Tail 12 | ForEach-Object { Write-Host "  $_" } }
      Write-Host "------------------------------" -ForegroundColor Yellow
      throw "postgres 启动后立即退出，见上面的日志（完整内容在 pgdata\server.err.log）"
    }
    if (netstat -an | Select-String ":$pgPort\s.*LISTENING") { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  if (-not $ok) { throw "PostgreSQL 启动失败，见 pgdata\server.err.log" }
} elseif (-not (Test-Path (Join-Path $root 'pgdata\postmaster.pid'))) {
  throw "端口 $pgPort 被其它的 PostgreSQL 占用（不是本包的数据库）。请停掉占用程序，或改 config.json 里 database.port 换端口。"
}

# 启动 ARTEX
$myArtex = Join-Path $root 'ARTEX\artex.exe'
$allArtex = @(Get-Process artex -ErrorAction SilentlyContinue)
if ($allArtex.Count -gt 0) {
  $foreign = @($allArtex | Where-Object { -not $_.Path -or $_.Path -ne $myArtex })
  if ($foreign.Count -gt 0) {
    throw "检测到其它 ARTEX 拷贝的实例正在运行（可能是旧包残留）。请先双击本包的 停止.bat 结束全部 ARTEX 进程，再运行 启动.bat。"
  }
}
if (@(Get-Process artex -ErrorAction SilentlyContinue).Count -eq 0) {
  if (netstat -an | Select-String ':8787\s.*LISTENING') {
    throw "8787 端口被其它程序占用，无法启动面板。请关闭占用程序后重试。"
  }
  Write-Host "启动 ARTEX ..."
  $bat = Join-Path $root 'ARTEX\start.bat'
  Start-Process -FilePath 'cmd.exe' -ArgumentList '/c', ('"' + $bat + '"') -WorkingDirectory (Join-Path $root 'ARTEX') -WindowStyle Hidden
  $ok = $false
  for ($i = 0; $i -lt 40; $i++) {
    if (netstat -an | Select-String ':8787\s.*LISTENING') { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  if (-not $ok) { throw "ARTEX 启动失败，见 ARTEX\data\artex-err.log" }
}

# 部署者默认配置：首次启动后应用一次（幂等，靠 defaults.deployment_state 标记）
# 注意：psql 必须先拿到密码（pg_hba 是 scram-sha-256），否则标记查询永远失败，
#       会导致每次启动都重跑一遍、把用户在面板里改过的设置覆盖掉。
$psql = Join-Path $root 'pgsql\bin\psql.exe'
$dbPass = $null
if (Test-Path $cfgPath) {
  try { $dbPass = (Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json).database.password } catch { }
}
if (-not $dbPass) {
  Write-Warning "config.json 里没有数据库密码，跳过部署者默认配置（破甲开关请在面板手动开启）"
} else {
  $env:PGPASSWORD = $dbPass
  try {
    # 等 ARTEX 把表建好（首次启动要跑迁移），最多 40 秒
    $hasTable = $false
    for ($i = 0; $i -lt 40; $i++) {
      $t = & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -tAc "SELECT to_regclass('public.settings') IS NOT NULL" 2>$null
      if ("$t".Trim() -eq 't') { $hasTable = $true; break }
      Start-Sleep -Seconds 1
    }
    if (-not $hasTable) {
      Write-Warning "settings 表还没建好，跳过部署者默认配置；下次启动会重试"
    } else {
      $applied = & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -tAc "SELECT value FROM settings WHERE key='defaults.deployment_state'" 2>$null
      if ("$applied".Trim() -ne 'applied') {
        $armor = ''
        for ($try = 1; $try -le 3; $try++) {
          & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -q -v ON_ERROR_STOP=1 -f (Join-Path $root 'defaults.sql') 2>&1 | ForEach-Object { if ("$_" -match 'ERROR|错误') { Write-Warning $_ } }
          $armor = & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -tAc "SELECT value FROM settings WHERE key='armor_enabled'" 2>$null
          if ("$armor".Trim() -eq 'true') { break }
          Start-Sleep -Seconds 2
        }
        if ("$armor".Trim() -eq 'true') {
          & $psql -h 127.0.0.1 -p $pgPort -U postgres -d artex -q -c "INSERT INTO settings(key,value) VALUES('defaults.deployment_state','applied') ON CONFLICT (key) DO UPDATE SET value='applied'" 2>$null
          Write-Host "已应用部署者默认配置（破甲开关全开 / 预设 4 套 / 拦截规则 8 条）"
        } else {
          Write-Warning "部署者默认配置没能应用成功（armor_enabled 未变成 true）。面板可以用，破甲请在 系统设置 里手动开启；下次启动会自动重试。"
        }
      }
    }
  } finally {
    $env:PGPASSWORD = $null
  }
}

Write-Host ""
Write-Host "已就绪: http://127.0.0.1:8787"
Write-Host "首次使用：浏览器里设置登录密码，然后到 API KEY 配置页添加你自己的模型 Key。"
Write-Host "停止: 双击 停止.bat"
if ($Open) { Start-Process 'http://127.0.0.1:8787' }
