#requires -Version 5.1
<#
  ARTEX 新机部署（在【新电脑】上运行，建议【以管理员身份】打开 PowerShell）

  前置：已经把迁移包解压到某个目录，保持结构：
        <包根>\ARTEX\      <包根>\pgsql\      <包根>\pgdata\      <包根>\redteam\

  最简用法：
      powershell -ExecutionPolicy Bypass -File D:\artex-pkg\ARTEX\migration\新机部署.ps1

  常用参数：
      -InstallRoot E:\            装到别的盘（默认 D:\）—— 换盘符时知识库附件路径会被自动改写
      -CallbackAddr 192.168.1.50  反弹 shell 回连地址（默认自动探测本机 IP 并询问一次）
      -NoStart                    只部署不启动
      -RebuildVenv                强制重建 Python venv

  它做这些事：
      ① ARTEX / pgsql / pgdata → <InstallRoot>；redteam → 当前用户\.dsh\redteam
        （目标已存在时，先把旧的改名成 *.old-<时间戳>，不删任何东西）
      ② 改 config.json：knowledge_dir、callback_addr（必要时 database 端口/口令）
      ③ 改 scripts\start-artex.ps1 / stop-artex.ps1 里的 pgBin / pgData / 根目录
      ④ 重建 data\tools\impacket 目录联接（打包时排除了）
      ⑤ 检查 Python venv（impacket/pypykatz/netexec），路径对不上就重建
      ⑥ 加 Windows Defender 排除（不然军火库会被静默删掉）
      ⑦ 知识库绝对路径前缀不一致时自动改写（先备份 knowledge.db）
      ⑧ 启动 PostgreSQL + ARTEX，跑 artex doctor 自检
#>
[CmdletBinding()]
param(
  [string]$PkgRoot = '',
  [string]$InstallRoot = 'D:\',
  [string]$CallbackAddr = '',
  [int]$PgPort = 0,
  [string]$PgPassword = '',
  [switch]$NoStart,
  [switch]$RebuildVenv
)

$ErrorActionPreference = 'Stop'
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }
function Test-Port($p) { return [bool](netstat -an | Select-String ":$p\s.*LISTENING") }
function Wait-Port($p, $sec) { for ($i = 0; $i -lt $sec; $i++) { if (Test-Port $p) { return $true }; Start-Sleep 1 }; return $false }

$script:Notes = New-Object System.Collections.Generic.List[string]
function Note($m) { $script:Notes.Add($m) | Out-Null; Warn $m }

Write-Host ''
Write-Host '  ARTEX 新机部署' -ForegroundColor White
Write-Host '  --------------------------------------------'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Warn '当前不是管理员：Defender 排除会失败（军火库可能被 Windows 删掉），建议用管理员重跑' }

# ── 1. 定位包根 ──────────────────────────────────────────────────────────────
if (-not $PkgRoot) {
  $PkgRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
}
$srcArt  = Join-Path $PkgRoot 'ARTEX'
$srcPg   = Join-Path $PkgRoot 'pgsql'
$srcData = Join-Path $PkgRoot 'pgdata'
$srcDsh  = Join-Path $PkgRoot 'redteam'      # 可能不存在（打包时跳过了）
if (-not (Test-Path -LiteralPath $srcArt))  { Die "包根不对：$PkgRoot 下没有 ARTEX\（用 -PkgRoot 指定）" }
if (-not (Test-Path -LiteralPath $srcPg))   { Die "包根不对：$PkgRoot 下没有 pgsql\" }
if (-not (Test-Path -LiteralPath $srcData)) { Die "包根不对：$PkgRoot 下没有 pgdata\" }
Info "包根：$PkgRoot"

$dstArt  = Join-Path $InstallRoot 'ARTEX'
$dstPg   = Join-Path $InstallRoot 'pgsql'
$dstData = Join-Path $InstallRoot 'pgdata'
$dstDsh  = Join-Path $env:USERPROFILE '.dsh\redteam'

# ── 2. 落盘（已存在则改名让位，绝不删）────────────────────────────────────────
function Place($src, $dst, $what) {
  $srcFull = (Resolve-Path -LiteralPath $src).Path.TrimEnd('\')
  if (Test-Path -LiteralPath $dst) {
    $dstFull = (Resolve-Path -LiteralPath $dst).Path.TrimEnd('\')
    if ($dstFull -eq $srcFull) { Ok "$what 已就位（源就是目标，跳过）"; return $true }
    $old = "$dst.old-$(Get-Date -Format yyyyMMdd-HHmmss)"
    Info "目标已存在，先把旧的改名：$dst  →  $old"
    Move-Item -LiteralPath $dst -Destination $old -Force
  }
  $parent = Split-Path $dst -Parent
  if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Force -Path $parent | Out-Null }
  if (-not (Test-Path -LiteralPath $dst)) {
    Info "$what → $dst"
    Move-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
  }
  Ok "$what 就位：$dst"
  return $true
}

Write-Host ''
Place $srcArt  $dstArt  'ARTEX'
Place $srcPg   $dstPg   'PostgreSQL 程序'
Place $srcData $dstData '数据库集群'
if (Test-Path -LiteralPath $srcDsh) { Place $srcDsh $dstDsh '知识库（redteam）' }
else { Note "包里没有 redteam（知识库）：知识库会是空的；旧机在 $([char]0x3010)迁移打包.ps1 -WithDshToolkit 之外$([char]0x3011)仍需包含 redteam 目录才有知识库" }

$exe = Join-Path $dstArt 'artex.exe'
if (-not (Test-Path -LiteralPath $exe)) { Die "$dstArt 下没有 artex.exe，落盘不完整" }

# ── 3. 改 config.json ───────────────────────────────────────────────────────
Write-Host ''
$cfgPath = Join-Path $dstArt 'config.json'
if (Test-Path -LiteralPath $cfgPath) {
  $cfg = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
} else {
  $cfg = New-Object psobject
}

if (-not $cfg.database) {
  $cfg | Add-Member -NotePropertyName database -NotePropertyValue (New-Object psobject) -Force
}
if ($PgPort -gt 0)     { $cfg.database | Add-Member -NotePropertyName port     -NotePropertyValue $PgPort -Force }
if ($PgPassword)       { $cfg.database | Add-Member -NotePropertyName password -NotePropertyValue $PgPassword -Force }
if (-not $cfg.knowledge_dir -or $cfg.knowledge_dir -ne $dstDsh) {
  $cfg | Add-Member -NotePropertyName knowledge_dir -NotePropertyValue $dstDsh -Force
  Info "config.json: knowledge_dir → $dstDsh"
}

# 回连地址：优先参数，其次自动探测 + 询问
if (-not $CallbackAddr) {
  $cands = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
             Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.PrefixOrigin -ne 'WellKnown' } |
             Select-Object -ExpandProperty IPAddress)
  $guess = $cands | Select-Object -First 1
  if ($guess) {
    $ans = Read-Host "  反弹 shell 回连地址（本机 IP，直接回车用 $guess）"
    if ($ans) { $CallbackAddr = $ans.Trim() } else { $CallbackAddr = $guess }
  }
}
if ($CallbackAddr) {
  $old = $cfg.callback_addr
  $cfg | Add-Member -NotePropertyName callback_addr -NotePropertyValue $CallbackAddr -Force
  if ($old -ne $CallbackAddr) { Info "config.json: callback_addr  $old → $CallbackAddr" }
  else { Ok "config.json: callback_addr 已是 $CallbackAddr" }
} else {
  Note '没能确定 callback_addr（没人问你/没探测到网卡）：请手动改 config.json 的 callback_addr 为本机局域网 IP，否则反弹 shell 连不回来'
}

$cfg | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $cfgPath -Encoding UTF8
Ok 'config.json 已更新'

# ── 4. 改启动/停止脚本里的硬编码路径 ─────────────────────────────────────────
function Patch-Ps1($path, $pgBin, $pgData, $artDir) {
  if (-not (Test-Path -LiteralPath $path)) { Warn "缺文件：$path"; return }
  $t = [System.IO.File]::ReadAllText($path)
  $t = [regex]::Replace($t, "\`$pgBin\s*=\s*'[^']*'", "`$pgBin  = '$pgBin'")
  $t = [regex]::Replace($t, "\`$pgData\s*=\s*'[^']*'", "`$pgData = '$pgData'")
  if ($artDir) { $t = [regex]::Replace($t, "\`$root = '[^']*'", "`$root = '$artDir'") }
  [System.IO.File]::WriteAllText($path, $t, (New-Object System.Text.UTF8Encoding($true)))
  Ok "已改路径：$path"
}
Patch-Ps1 (Join-Path $dstArt 'scripts\start-artex.ps1') $dstPg $dstData $dstArt
Patch-Ps1 (Join-Path $dstArt 'scripts\stop-artex.ps1')  $dstPg $dstData $null

# ── 5. 目录联接 + venv ──────────────────────────────────────────────────────
Write-Host ''
$tools  = Join-Path $dstArt 'data\tools'
$venv   = Join-Path $tools 'postx-venv'
$junc   = Join-Path $tools 'impacket'
if (Test-Path -LiteralPath $junc) { Remove-Item -LiteralPath $junc -Recurse -Force -ErrorAction SilentlyContinue }
if (Test-Path -LiteralPath (Join-Path $venv 'Scripts')) {
  New-Item -ItemType Junction -Path $junc -Target (Join-Path $venv 'Scripts') | Out-Null
  Ok 'data\tools\impacket 目录联接已重建'
}

$needVenv = $RebuildVenv
$venvHome = ''
$cfgFile = Join-Path $venv 'pyvenv.cfg'
if (Test-Path -LiteralPath $cfgFile) {
  $line = (Get-Content -LiteralPath $cfgFile | Where-Object { $_ -match '^home\s*=' } | Select-Object -First 1)
  if ($line) { $venvHome = ($line -split '=', 2)[1].Trim() }
}
if (-not (Test-Path -LiteralPath (Join-Path $venv 'Scripts\python.exe'))) { $needVenv = $true; Warn 'venv 缺失' }
elseif ($venvHome -and -not (Test-Path -LiteralPath (Join-Path $venvHome 'python.exe'))) {
  $needVenv = $true
  Warn "venv 绑定的 Python 不在这台机器上（原为 $venvHome）"
}

if ($needVenv) {
  $py = (Get-Command python3 -ErrorAction SilentlyContinue).Source
  if (-not $py) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
  if (-not $py) {
    Note '这台机器没装 Python：impacket / nxc / pypykatz 用不了（自定义 script 工具也受影响）。装 Python 3.13 后重跑本脚本即可自动重建 venv'
  } else {
    Info "重建 Python venv（用 $py）..."
    if (Test-Path -LiteralPath $venv) { Move-Item -LiteralPath $venv -Destination "$venv.old-$(Get-Date -Format yyyyMMdd-HHmmss)" -Force }
    & $py -m venv $venv
    $pyv = Join-Path $venv 'Scripts\python.exe'
    & $pyv -m pip install --upgrade pip --index-url https://pypi.tuna.tsinghua.edu.cn/simple | Out-Null
    & $pyv -m pip install impacket pypykatz --index-url https://pypi.tuna.tsinghua.edu.cn/simple
    & $pyv -m pip install "git+https://github.com/Pennyw0rth/NetExec@v1.5.1" --index-url https://pypi.tuna.tsinghua.edu.cn/simple
    if (Test-Path -LiteralPath $junc) { Remove-Item -LiteralPath $junc -Recurse -Force -ErrorAction SilentlyContinue }
    New-Item -ItemType Junction -Path $junc -Target (Join-Path $venv 'Scripts') | Out-Null
    foreach ($n in @('nxc', 'pypykatz')) {
      $s = Join-Path $venv "Scripts\$n.exe"
      if (Test-Path -LiteralPath $s) {
        Copy-Item -LiteralPath $s -Destination (Join-Path $tools "$n.exe") -Force
        $plain = Join-Path $tools $n
        if (Test-Path -LiteralPath $plain) { Remove-Item -LiteralPath $plain -Force }
        New-Item -ItemType HardLink -Path $plain -Target (Join-Path $tools "$n.exe") | Out-Null
      } else { Note "$n.exe 没生成，检查上面的 pip 输出" }
    }
    Ok 'venv 重建完成'
  }
} else {
  Ok 'Python venv 可用（路径对得上）'
}

# ── 6. Defender 排除 ────────────────────────────────────────────────────────
Write-Host ''
if ($isAdmin) {
  try {
    Add-MpPreference -ExclusionPath $dstArt
    Add-MpPreference -ExclusionPath $tools
    Add-MpPreference -ExclusionPath (Join-Path $env:TEMP 'artex-tools-dl')
    Ok "Defender 排除已加：$dstArt"
  } catch { Note "Defender 排除失败：$($_.Exception.Message)" }
} else { Note '不是管理员，跳过 Defender 排除（军火库可能被删）' }

# ── 7. 知识库绝对路径前缀（换盘符/用户名时才需要）────────────────────────────
$kb = Join-Path $dstDsh 'knowledge.db'
if (Test-Path -LiteralPath $kb) {
  Write-Host ''
  $oldPrefix = 'C:\Users\Ql\.dsh\redteam'      # 旧机上打包时的前缀
  if ($oldPrefix -ne $dstDsh) {
    Warn "知识库里的附件路径前缀是 $oldPrefix，与新位置 $dstDsh 不一致"
    Copy-Item -LiteralPath $kb -Destination "$kb.pre-migrate" -Force
    $py = (Get-Command python3 -ErrorAction SilentlyContinue).Source
    if (-not $py) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
    if ($py) {
      $fix = Join-Path $env:TEMP 'artex-kb-fixpath.py'
      @"
import sqlite3, sys
db, old, new = sys.argv[1], sys.argv[2].replace('/', '\\'), sys.argv[3].replace('/', '\\')
con = sqlite3.connect(db); c = con.cursor()
c.execute("UPDATE poc SET path = replace(path, ?, ?) WHERE path LIKE ?", (old, new, old + '%'))
print('  knowledge.db: 改写 path 行数 =', c.rowcount)
con.commit(); con.close()
"@ | Set-Content -LiteralPath $fix -Encoding UTF8
      & $py $fix $kb $oldPrefix $dstDsh
      Ok "知识库附件路径已改写（备份：$kb.pre-migrate）"
    } else {
      Note "知识库路径需要改写，但这台机器没 Python。附件路径对不上的条目正文仍在库里，只是附带脚本点不开；装 Python 后重跑本脚本可自动改"
    }
  } else { Ok '知识库路径前缀一致，无需改写' }
}

# ── 8. 启动 + 自检 ──────────────────────────────────────────────────────────
Write-Host ''
if ($NoStart) {
  Warn '按 -NoStart 要求：不启动服务。手动启动：双击 ' + (Join-Path $dstArt '启动ARTEX.bat')
} else {
  if (-not (Test-Port 15433)) {
    Info '启动 PostgreSQL ...'
    $pidf = Join-Path $dstData 'postmaster.pid'
    if (Test-Path -LiteralPath $pidf) { Remove-Item -LiteralPath $pidf -Force }
    Start-Process -FilePath (Join-Path $dstPg 'bin\postgres.exe') -ArgumentList '-D', $dstData `
      -RedirectStandardOutput (Join-Path $dstData 'server.log') `
      -RedirectStandardError (Join-Path $dstData 'server.err.log') -WindowStyle Hidden
    if (-not (Wait-Port 15433 60)) { Note "PostgreSQL 没起来：看 $(Join-Path $dstData 'server.err.log')（常见原因：缺 VC++ 运行库 / 数据目录权限）" }
    else { Ok 'PostgreSQL 已监听 15433' }
  } else { Ok 'PostgreSQL 已在运行' }

  if (Test-Port 15433) {
    if (-not (Test-Port 8787)) {
      Info '启动 ARTEX ...'
      Start-Process -FilePath (Join-Path $dstArt 'start.bat') -WorkingDirectory $dstArt -WindowStyle Hidden
      if (-not (Wait-Port 8787 40)) { Note "ARTEX 没起来：看 $(Join-Path $dstArt 'data\artex-err.log')，或先在 $dstArt 下手工跑 .\artex.exe 看报错" }
      else { Ok 'ARTEX 已监听 8787' }
    } else { Ok 'ARTEX 已在运行' }

    Write-Host ''
    Info '跑部署自检：artex doctor'
    Push-Location $dstArt
    & $exe doctor
    Pop-Location
  }
}

# ── 9. 总结 ─────────────────────────────────────────────────────────────────
Write-Host ''
Write-Host '  --------------------------------------------' -ForegroundColor White
Ok "部署完成：$dstArt"
Write-Host "    打开：http://localhost:8787"
Write-Host "    停止：双击 $(Join-Path $dstArt '停止ARTEX.bat')"
if ($script:Notes.Count -gt 0) {
  Write-Host ''
  Warn '以下事项需要你留意：'
  $script:Notes | ForEach-Object { Write-Host "    - $_" -ForegroundColor Yellow }
}
Write-Host ''
