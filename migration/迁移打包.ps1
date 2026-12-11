#requires -Version 5.1
<#
  ARTEX 迁移打包（在【旧电脑】上运行）

  把「ARTEX + PostgreSQL 程序 + 数据库集群 + 知识库」打成一个 zip，换机时整包带走。

  用法：
      # 双击运行不行（需要看输出），用 PowerShell：
      powershell -ExecutionPolicy Bypass -File D:\ARTEX\migration\迁移打包.ps1

  常用开关：
      -OutDir D:\                 zip 放哪（默认 D:\，同盘最快）
      -WithDshToolkit             连 .dsh\redteam\toolkit（1.6G 冰蝎/蚁剑/jdk 等 DSH 自带工具）一起打包
      -SkipZip                    只留暂存目录不压缩（想自己拷目录时用）

  它做这些事：
      ① 停 ARTEX + PostgreSQL —— 【必须停】，运行中拷 pgdata 会拷出坏库
      ② 用系统自带 tar.exe（bsdtar，支持 zip64）打包四块内容
      ③ 排除：data\tools\impacket 目录联接（部署脚本会重建）、空暂存目录
      ④ 生成 .zip + .sha256 校验文件，并回读校验
#>
[CmdletBinding()]
param(
  [string]$OutDir   = 'D:\',
  [string]$StageName = 'artex-migrate',
  [string]$ArtRoot  = 'D:\ARTEX',
  [string]$PgBin    = 'D:\pgsql',
  [string]$PgData   = 'D:\pgdata',
  [string]$DshHome  = '',
  [switch]$WithDshToolkit,
  [switch]$SkipZip
)

$ErrorActionPreference = 'Stop'
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }
function Test-Port($p) { return [bool](netstat -an | Select-String ":$p\s.*LISTENING") }

if (-not $DshHome) { $DshHome = Join-Path $env:USERPROFILE '.dsh\redteam' }

Write-Host ''
Write-Host '  ARTEX 迁移打包' -ForegroundColor White
Write-Host '  --------------------------------------------'

# ── 0. 源路径自检 ────────────────────────────────────────────────────────────
foreach ($p in @($ArtRoot, $PgBin, $PgData)) {
  if (-not (Test-Path -LiteralPath $p)) { Die "找不到：$p" }
}
if (-not (Test-Path -LiteralPath (Join-Path $ArtRoot 'artex.exe'))) { Die "$ArtRoot 下没有 artex.exe，路径不对？" }
$hasDsh = Test-Path -LiteralPath $DshHome
if (-not $hasDsh) { Warn "知识库目录不存在：$DshHome（会跳过，换机后知识库是空的）" }

$tar = Join-Path $env:SystemRoot 'System32\tar.exe'
if (-not (Test-Path -LiteralPath $tar)) { Die "找不到 $tar（bsdtar）—— 需要 Windows 10 1803+ 自带的 tar" }

# ── 1. 停服务（拷 pgdata 前必须停）────────────────────────────────────────────
Info '停止 ARTEX + PostgreSQL ...'
$stopper = Join-Path $ArtRoot 'scripts\stop-artex.ps1'
if ((Get-Process artex -ErrorAction SilentlyContinue) -or (Test-Port 8787)) {
  if (Test-Path -LiteralPath $stopper) {
    & powershell -NoProfile -ExecutionPolicy Bypass -File $stopper | Out-Null
  } else {
    Get-Process artex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3
  }
} else {
  Write-Host '    ARTEX 本来就没在跑'
}
# PG 若还在（例如只停了 ARTEX）单独再停一次
if (Test-Port 15433) {
  $pgctl = Join-Path $PgBin 'bin\pg_ctl.exe'
  if (Test-Path -LiteralPath $pgctl) {
    & $pgctl -D $PgData -m fast stop | Out-Null
  }
}
for ($i = 0; $i -lt 30; $i++) {
  if (-not (Test-Port 15433) -and -not (Test-Port 8787)) { break }
  Start-Sleep -Seconds 1
}
if ((Test-Port 15433) -or (Test-Port 8787)) { Die '端口 15433/8787 仍在监听，停服务失败；先手动停干净再打包' }
$pidfile = Join-Path $PgData 'postmaster.pid'
if (Test-Path -LiteralPath $pidfile) { Remove-Item -LiteralPath $pidfile -Force }
Ok '两个服务都已停，pgdata 处于一致状态'

# ── 2. 打包 ─────────────────────────────────────────────────────────────────
$stage = Join-Path $OutDir $StageName
$zip   = Join-Path $OutDir ($StageName + '.zip')
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }

$dRoot  = Split-Path $ArtRoot -Parent          # 一般是 D:\
$dshPar = Split-Path $DshHome -Parent          # 一般是 C:\Users\<你>\.dsh
$dshLeaf = Split-Path $DshHome -Leaf           # redteam

# ── 优先用 Python 打包器：bsdtar 在 Windows 上按系统 ANSI 代码页(本机 cp936/GBK)
# 写非 ASCII 文件名且不置 zip 的 UTF-8(EFS) 标志，换到英文/其它语言的新电脑会解出乱码。
# pack_zip.py 用 Python 的 zipfile，非 ASCII 名一律 UTF-8 + EFS，跨语言系统都正确。
$py = (Get-Command python3 -ErrorAction SilentlyContinue).Source
if (-not $py) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
$pyPacker = Join-Path $PSScriptRoot 'pack_zip.py'
$t0 = Get-Date
$usedPy = $false
if ($py -and (Test-Path -LiteralPath $pyPacker)) {
  Info "用 Python 打包器（UTF-8 文件名安全）：$pyPacker"
  $pyArgs = @($pyPacker, $zip)
  if ($WithDshToolkit) { $pyArgs += '--with-dsh-toolkit' }
  & $py @pyArgs
  if ($LASTEXITCODE -ne 0) { Die "Python 打包器失败（退出码 $LASTEXITCODE）" }
  $usedPy = $true
} else {
  Warn '没找到 Python 或 pack_zip.py —— 回退到 tar；非 ASCII 文件名在新机可能解压成乱码'
}

if (-not $usedPy) {
$tarArgs = @('-a', '-cf', $zip)
# 目录联接会让解包端需要管理员权限 → 排除，部署脚本会重建
$tarArgs += @('--exclude', 'ARTEX/data/tools/impacket', '--exclude', 'ARTEX/data/tools/impacket/*')
$tarArgs += @('--exclude', 'ARTEX/data/.delete-staging')
# 我的排查临时文件
$tarArgs += @('--exclude', 'ARTEX/_q.sql', '--exclude', 'ARTEX/_boot.log', '--exclude', 'ARTEX/_boot.err.log')
if (-not $WithDshToolkit) { $tarArgs += @('--exclude', 'redteam/toolkit', '--exclude', 'redteam/toolkit/*') }
$tarArgs += @('-C', $dRoot, (Split-Path $ArtRoot -Leaf), (Split-Path $PgBin -Leaf), (Split-Path $PgData -Leaf))
if ($hasDsh) {
  # 用 -C 切到 .dsh 目录，条目名就叫 redteam/ —— 与新机部署脚本的预期结构一致
  $tarArgs += @('-C', $dshPar, $dshLeaf)
}

Info ('打 包：' + ($tarArgs -join ' '))
$t0 = Get-Date
& $tar @tarArgs
if ($LASTEXITCODE -ne 0) { Die "tar 打包失败（退出码 $LASTEXITCODE）" }
}
$mins = [math]::Round(((Get-Date) - $t0).TotalMinutes, 1)

if (-not (Test-Path -LiteralPath $zip)) { Die 'zip 没生成，看看上面的 tar 报错' }
$size = [math]::Round((Get-Item -LiteralPath $zip).Length / 1GB, 2)
Ok ("包已生成：$zip  （{0} GB，用时 {1} 分钟）" -f $size, $mins)

# ── 3. 回读校验 + sha256 ────────────────────────────────────────────────────
Info '回读校验（列出顶层条目）...'
$entries = & $tar -tf $zip
$top = $entries | Where-Object { $_ -notmatch '/' -or ($_ -split '/').Count -le 2 } | Select-Object -First 12
$top | ForEach-Object { Write-Host "    $_" -ForegroundColor DarkGray }
$hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
$hashFile = $zip + '.sha256'
"$hash  $([System.IO.Path]::GetFileName($zip))" | Set-Content -LiteralPath $hashFile -Encoding ASCII
Ok "SHA256 = $hash"
Ok "校验文件：$hashFile"

# ── 4. 下一步 ──────────────────────────────────────────────────────────────
Write-Host ''
Write-Host '  下一步（在新电脑上）：' -ForegroundColor White
Write-Host "    1) 把 $([System.IO.Path]::GetFileName($zip)) 拷到新电脑（U 盘/局域网都行）"
Write-Host '    2) 解压到任意目录，例如 D:\artex-pkg\'
Write-Host '       （务必保持 ARTEX\ pgsql\ pgdata\ redteam\ 这一层结构）'
Write-Host '    3) 管理员 PowerShell 运行：'
Write-Host '       powershell -ExecutionPolicy Bypass -File D:\artex-pkg\ARTEX\migration\新机部署.ps1'
Write-Host ''
Write-Host '  提示：新机若仍放在 D:\、用户名仍是当前这个，知识库里的绝对路径引用可以原样对上；' -ForegroundColor Yellow
Write-Host '        换了盘符或用户名，部署脚本会提示知识库附件的路径需要怎么处理。' -ForegroundColor Yellow
Write-Host ''
