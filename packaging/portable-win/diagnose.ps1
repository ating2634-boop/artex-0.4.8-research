# ARTEX 装机诊断（双击 诊断.bat 运行）
# 把屏幕输出、以及同目录生成的「诊断结果.txt」发给对接人即可定位大部分装不上的问题。
$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$out = New-Object System.Collections.Generic.List[string]

function L($s) { $out.Add("$s"); Write-Host "$s" }

L "==== ARTEX 诊断 $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===="
L ""

# 1) 系统
$os = Get-CimInstance Win32_OperatingSystem
L "[系统] $($os.Caption)  build $($os.BuildNumber)  架构 $($os.OSArchitecture)"
L "[内存] 总 $([math]::Round($os.TotalVisibleMemorySize/1MB,1)) GB / 可用 $([math]::Round($os.FreePhysicalMemory/1MB,1)) GB"
$sys = Get-PSDrive $env:SystemDrive.TrimEnd(':')
L "[磁盘] $env:SystemDrive 可用 $([math]::Round($sys.Free/1GB,1)) GB"

# 2) 权限状态（PG 起不来的头号原因）
$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin = ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
$uac = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' -ErrorAction SilentlyContinue).EnableLUA
L ""
L "[用户] $($id.Name)"
L "[提权] $isAdmin   <- PostgreSQL 要求 False"
L "[UAC ] EnableLUA=$uac  (0 = UAC 关闭，进程一律提权，PG 必定拒绝启动)"
if ($isAdmin) {
  L "  !! 当前是提权状态：请关掉窗口，直接双击 启动.bat；若双击仍提权（UAC 关闭），"
  L "     改用 runas /trustlevel:0x20000 \"cmd /c 启动.bat\"，或新建普通用户来跑。"
}

# 3) 端口
L ""
foreach ($p in 8787, 15433, 5432) {
  $c = Get-NetTCPConnection -State Listen -LocalPort $p -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) {
    $proc = (Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue).ProcessName
    L "[端口] $p 被占用（$proc, pid $($c.OwningProcess)）"
  } else {
    L "[端口] $p 空闲"
  }
}

# 4) 数据库与日志
L ""
$pgdata = Join-Path $root 'pgdata'
if (Test-Path (Join-Path $pgdata 'PG_VERSION')) { L "[pgdata] 已初始化 ($pgdata)" } else { L "[pgdata] 不存在 —— 还没跑过 初始化数据库.bat" }
if (Test-Path (Join-Path $pgdata 'postmaster.pid')) {
  $pidTxt = (Get-Content (Join-Path $pgdata 'postmaster.pid') -TotalCount 1)
  L "[pgdata] 存在 postmaster.pid（内容首行 $pidTxt）—— 若上次异常关闭需删除它"
}
$ready = Join-Path $root 'pgsql\bin\pg_isready.exe'
if (Test-Path $ready) {
  & $ready -h 127.0.0.1 -p 15433 *> $null
  L "[pg] pg_isready 退出码 $LASTEXITCODE (0=在跑, 1=没在跑, 2=无响应)"
}
foreach ($log in 'server.err.log', 'server.log') {
  $lp = Join-Path $pgdata $log
  if (Test-Path $lp) {
    L ""
    L "---- $log 末 10 行 ----"
    Get-Content -LiteralPath $lp -Tail 10 | ForEach-Object { L "  $_" }
  }
}

# 5) 运行时依赖
L ""
$py = Get-Command python -ErrorAction SilentlyContinue
if ($py) { L "[python] $((& python -c 'import sys;print(\"%d.%d.%d\"%sys.version_info[:3])' 2>$null)) 在 $($py.Source)" } else { L "[python] 未安装（包内 venv 需要 3.13 才能直接复用）" }
if (Get-Command py -ErrorAction SilentlyContinue) { L "[py] $(& py -0p 2>$null | Out-String -Width 200)".Trim() }
if (Get-Command git -ErrorAction SilentlyContinue) { L "[git] 已安装（netexec 需要它从 GitHub 装）" } else { L "[git] 未安装 —— netexec 装不上（PyPI 没有这个包）" }
if (Get-Command java -ErrorAction SilentlyContinue) { L "[java] $(& java -version 2>&1 | Select-Object -First 1)" } else { L "[java] PATH 里没有（包内自带 java 目录，启动脚本会挂上）" }
if (Get-Command node -ErrorAction SilentlyContinue) { L "[node] $(& node -v 2>$null)（browser MCP 需要）" } else { L "[node] 未安装 —— browser MCP（Playwright）不可用，其余不受影响" }

$vcr = Test-Path "$env:SystemRoot\System32\vcruntime140.dll"
L "[VC++ 运行库] $(if($vcr){'已安装'}else{'缺失 —— 需要装 vc_redist.x64.exe'})"

# 6) 包完整性
L ""
foreach ($f in 'ARTEX\artex.exe', 'pgsql\bin\postgres.exe', 'ARTEX\data\tools\nuclei.exe', 'redteam\knowledge.db', 'defaults.sql') {
  $p = Join-Path $root $f
  if (Test-Path $p) { L "[包] OK   $f  $([math]::Round((Get-Item $p).Length/1KB,0)) KB" } else { L "[包] 缺失 $f" }
}
if (Test-Path (Join-Path $root 'ARTEX\config.json')) { L "[配置] ARTEX\config.json 存在" } else { L "[配置] ARTEX\config.json 不存在（还没初始化）" }

L ""
L "==== 诊断结束 ===="

$dest = Join-Path $root '诊断结果.txt'
[System.IO.File]::WriteAllLines($dest, $out, (New-Object System.Text.UTF8Encoding($true)))
Write-Host ""
Write-Host "已保存：$dest" -ForegroundColor Green
Write-Host "把上面内容或这个文件发给对接人即可。" -ForegroundColor Green
