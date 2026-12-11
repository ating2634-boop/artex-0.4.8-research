# 应用增量更新包（放在包根 ARTEX-Friend\ 里，双击 应用更新.bat 调用）
# 做的事：
#   1) 校验 update.zip 的 sha256（若同目录有 .sha256）
#   2) 把将被覆盖的旧文件备份到 _backup_<时间戳>\
#   3) 解压覆盖
#   4) 按 .deleted.txt 删掉新版已经没有的文件
#   5) 提醒重启面板
param(
  [string]$Update,
  [string]$Target
)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot

# 默认：更新包和本脚本放在一起；目标是包根的上一级（因为包里路径形如 ARTEX-Friend\...）
if (-not $Update) {
  $cand = Get-ChildItem $here -Filter 'update*.zip' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if (-not $cand) { Write-Host "!! 没找到 update*.zip，请把更新包放到 $here 再运行" -ForegroundColor Yellow; Read-Host "回车退出"; exit 1 }
  $Update = $cand.FullName
}
if (-not $Target) { $Target = Split-Path $here -Parent }

Write-Host "更新包: $Update"
Write-Host "目标  : $Target"
Write-Host ""

# 1) 校验
$shaFile = "$Update.sha256"
if (Test-Path $shaFile) {
  $expect = (Get-Content $shaFile -Raw).Trim().Split(' ')[0].ToLower()
  $actual = (Get-FileHash $Update -Algorithm SHA256).Hash.ToLower()
  if ($expect -ne $actual) {
    Write-Host "!! 更新包校验失败（可能下载不全），已中止" -ForegroundColor Red
    Write-Host "   期望 $expect"
    Write-Host "   实际 $actual"
    Read-Host "回车退出"; exit 1
  }
  Write-Host "校验通过 ✓"
} else {
  Write-Host "（没有 .sha256，跳过校验）" -ForegroundColor DarkGray
}

# 2) 面板在跑就先停（文件被占用会覆盖失败）
$running = Get-Process artex -ErrorAction SilentlyContinue
if ($running) {
  Write-Host "检测到 ARTEX 正在运行，先停止 ..." -ForegroundColor Yellow
  Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine -like '*ARTEX*start.bat*' } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  $running | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 3
}

# 3) 备份将被覆盖的文件
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$backup = Join-Path $here "_backup_$stamp"
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [System.IO.Compression.ZipFile]::OpenRead($Update)
$toBackup = @()
try {
  foreach ($e in $zip.Entries) {
    if ($e.FullName.EndsWith('/')) { continue }
    $dst = Join-Path $Target $e.FullName
    if (Test-Path $dst) { $toBackup += [pscustomobject]@{ Entry = $e.FullName; Path = $dst } }
  }
  if ($toBackup.Count -gt 0) {
    New-Item -ItemType Directory -Force $backup | Out-Null
    foreach ($b in $toBackup) {
      $rel = $b.Entry -replace '/', '\'
      $bp = Join-Path $backup $rel
      New-Item -ItemType Directory -Force (Split-Path $bp -Parent) | Out-Null
      Copy-Item $b.Path $bp -Force
    }
    Write-Host "已备份 $($toBackup.Count) 个将被覆盖的文件 -> $backup"
  }
}
finally { $zip.Dispose() }

# 4) 解压覆盖
# PowerShell 5.1 跑在 .NET Framework 上，ZipFile.ExtractToDirectory 只有两个参数的重载
# （第三个参数是 entryNameEncoding，不是 overwrite）。想覆盖必须自己遍历条目。
$zip2 = [System.IO.Compression.ZipFile]::OpenRead($Update)
try {
  $n = 0
  foreach ($e in $zip2.Entries) {
    if (-not $e.Name) { continue }   # 目录条目跳过，下面按文件建目录
    $dest = Join-Path $Target ($e.FullName -replace '/', '\')
    $dir = Split-Path $dest -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $dest, $true)
    $n++
  }
} finally { $zip2.Dispose() }
Write-Host "覆盖完成（$n 个文件）"

# 5) 删除新版已移除的文件
$delFile = "$Update.deleted.txt"
$delCount = 0
if (Test-Path $delFile) {
  # 必须显式 UTF8：.deleted.txt 由 make_update.py 以 UTF-8 写出，而 PowerShell 5.1
  # 的 Get-Content 默认按系统 ANSI(GBK) 解码 —— 中文路径会读成乱码，
  # 后面 Test-Path 永远匹配不上，旧文件一个都删不掉。
  foreach ($line in Get-Content $delFile -Encoding UTF8) {
    $rel = $line.Trim() -replace '/', '\'
    if (-not $rel) { continue }
    $p = Join-Path $Target $rel
    if (Test-Path $p) { Remove-Item $p -Force -ErrorAction SilentlyContinue; $delCount++ }
  }
  if ($delCount -gt 0) { Write-Host "按清单删除 $delCount 个旧文件" }
}

Write-Host ""
Write-Host "更新完成。双击 启动.bat 重新启动面板。" -ForegroundColor Green
Write-Host "如需回退，把 $(Split-Path $backup -Leaf) 里的文件覆盖回去即可。" -ForegroundColor DarkGray
Read-Host "回车退出"
