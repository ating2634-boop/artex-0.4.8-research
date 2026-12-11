# 自动识别本机 Python 并让包内 Python 工具可用。
# 策略：
#   1) 有 Python 3.13 → 直接复用包内 venv（离线，最快）
#   2) 只有其它 3.x（>=3.9）→ 用本机 Python 重建 venv，并 pip 安装依赖
#   3) 没有 Python → 给出安装提示
# 幂等：已可用时立即返回。启动.bat 每次都会调用（dot-source）。
$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
$toolsDir = Join-Path $root 'ARTEX\data\tools'
$venv = Join-Path $toolsDir 'postx-venv'
$venvCfg = Join-Path $venv 'pyvenv.cfg'
$venvPy = Join-Path $venv 'Scripts\python.exe'
$req = Join-Path $root 'requirements.txt'

function Say($m) { Write-Host "[python] $m" }

function Get-PythonCandidates {
  $out = @()
  if (Get-Command py -ErrorAction SilentlyContinue) {
    $lines = & py -0p 2>$null
    foreach ($l in $lines) {
      if ($l -match '-V:(\d+\.\d+).*?([A-Za-z]:\.*?python\.exe)') {
        $out += [pscustomobject]@{ Ver = $Matches[1]; Home = (Split-Path $Matches[2] -Parent) }
      }
    }
  }
  if (Get-Command python -ErrorAction SilentlyContinue) {
    $v = & python -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null
    $h = & python -c "import sys;print(sys.base_prefix)" 2>$null
    if ($v -and $h) { $out += [pscustomobject]@{ Ver = ([string]$v).Trim(); Home = ([string]$h).Trim() } }
  }
  return $out | Sort-Object Ver -Descending
}

function Set-VenvHome([string]$home) {
  if (-not (Test-Path (Join-Path $home 'python.exe'))) { return $false }
  $new = foreach ($l in (Get-Content -LiteralPath $venvCfg)) {
    if ($l -match '^\s*home\s*=') { "home = $home" }
    elseif ($l -match '^\s*executable\s*=') { "executable = $(Join-Path $home 'python.exe')" }
    elseif ($l -match '^\s*command\s*=') { "command = $(Join-Path $home 'python.exe') -m venv" }
    else { $l }
  }
  [System.IO.File]::WriteAllLines($venvCfg, $new, (New-Object System.Text.UTF8Encoding($false)))
  return $true
}

function Test-Venv {
  if (-not (Test-Path $venvPy)) { return $false }
  & $venvPy -c "import impacket, sqlmap" 2>$null
  return ($LASTEXITCODE -eq 0)
}

function Enable-VenvPath {
  $scripts = Join-Path $venv 'Scripts'
  if (Test-Path $scripts) { $env:PATH = $scripts + ';' + $env:PATH }
  $junc = Join-Path $toolsDir 'impacket'
  if (-not (Test-Path $junc) -and (Test-Path $scripts)) {
    try { cmd /c mklink /J "$junc" "$scripts" | Out-Null } catch {}
  }
  # 商店版 Python 的 pip 包装器 exe 会静默失败（无输出、退出码异常），
  # 统一改用 .cmd 垫片直调模块入口，幂等重写，不依赖包装器。
  $shims = [ordered]@{
    '_nxc-cli.py'      = @('import sys', 'from nxc.netexec import main', 'sys.exit(main())')
    '_nxcdb-cli.py'    = @('import sys', 'from nxc.nxcdb import main', 'sys.exit(main())')
    '_pypykatz-cli.py' = @('import sys', 'from pypykatz.__main__ import main', 'sys.exit(main())')
    '_sqlmap-cli.py'   = @('import sys', 'from sqlmap.sqlmap import main', 'sys.exit(main())')
  }
  foreach ($k in $shims.Keys) {
    [System.IO.File]::WriteAllLines((Join-Path $scripts $k), $shims[$k])
  }
  $pairs = @{
    'nxc.cmd'      = '_nxc-cli.py'
    'netexec.cmd'  = '_nxc-cli.py'
    'nxcdb.cmd'    = '_nxcdb-cli.py'
    'pypykatz.cmd' = '_pypykatz-cli.py'
    'sqlmap.cmd'   = '_sqlmap-cli.py'
  }
  foreach ($k in $pairs.Keys) {
    $py  = Join-Path $scripts 'python.exe'
    $cli = Join-Path $scripts $pairs[$k]
    [System.IO.File]::WriteAllText((Join-Path $scripts $k), "@echo off`r`n`"$py`" `"$cli`" %*", [System.Text.Encoding]::Default)
  }
  foreach ($n in 'nxc.exe','netexec.exe','nxcdb.exe','pypykatz.exe','sqlmap.exe') {
    $w = Join-Path $scripts $n
    if (Test-Path $w) { Remove-Item $w -Force -ErrorAction SilentlyContinue }
  }
}

if (Test-Venv) { Enable-VenvPath; Say "Python 工具已就绪（复用包内 venv）"; return }

$cands = Get-PythonCandidates
$py313 = $cands | Where-Object { $_.Ver -eq '3.13' } | Select-Object -First 1

if ($py313 -and (Test-Path $venvCfg)) {
  Say "检测到 Python 3.13（$($py313.Home)），复用包内 venv"
  if ((Set-VenvHome $py313.Home) -and (Test-Venv)) { Enable-VenvPath; Say "Python 工具已就绪"; return }
}

$any = $cands | Where-Object { [version]("$($_.Ver).0") -ge [version]'3.9.0' } | Select-Object -First 1
if (-not $any) {
  Write-Warning "未检测到 Python 3.9+。Python 工具（impacket/nxc/pypykatz/sqlmap）不可用。"
  Write-Warning "安装：winget install Python.Python.3.13  然后重新运行 启动.bat"
  return
}

Say "用本机 Python $($any.Ver) 重建 venv（需要联网下载依赖，约 2-5 分钟）"
if (Test-Path $venv) { Remove-Item $venv -Recurse -Force }
& (Join-Path $any.Home 'python.exe') -m venv $venv
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $venvPy)) {
  Write-Warning "创建 venv 失败（Python $($any.Ver)）。请装 Python 3.13 后重试。"
  return
}
& $venvPy -m pip install -q --upgrade pip 2>$null
# 逐个装：某个包装不上不能拖累其它（以前用 -r requirements.txt，netexec 不在 PyPI
# 会让 pip 整批失败、一个都装不上）。
$failed = @()
foreach ($pkg in 'impacket', 'pypykatz', 'sqlmap') {
  & $venvPy -m pip install -q $pkg 2>$null
  if ($LASTEXITCODE -ne 0) { $failed += $pkg }
}
# netexec 官方只发 GitHub，不在 PyPI；需要本机有 git
if (Get-Command git -ErrorAction SilentlyContinue) {
  & $venvPy -m pip install -q 'git+https://github.com/Pennyw0rth/NetExec.git@v1.5.1' 2>$null
  if ($LASTEXITCODE -ne 0) { $failed += 'netexec' }
} else {
  $failed += 'netexec(需要 git)'
}
Enable-VenvPath
if ($failed.Count -gt 0) {
  Write-Warning "以下工具没装上：$($failed -join '、')"
  Write-Warning "多为网络/Python 版本过新的原因。已装上的照常可用；补齐建议："
  Write-Warning "  winget install Python.Python.3.13   然后重新双击 启动.bat（会直接复用包内 venv，无需联网）"
  Write-Warning "  或手动：`"$venvPy`" -m pip install <包名>"
} elseif (Test-Venv) {
  Say "Python 工具已就绪（venv 已按本机 Python $($any.Ver) 重建）"
} else {
  Write-Warning "venv 建好了但导入仍失败，请检查上面 pip 输出。"
}
