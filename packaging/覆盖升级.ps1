﻿﻿# ARTEX 完整包覆盖升级
#
# 作用：把新版完整包解压覆盖到旧包目录，但**保住旧包的 config.json**。
#
# 为什么必须保住 config.json：
#   新包里的 app\config.json 是打包机器那份（不同的数据库密码）。
#   整包覆盖会把它一起换掉，结果程序连不上你自己的 pgdata，
#   表现就是「启动正常但任务、漏洞、资产全空了」，实际上数据都还在，
#   只是密码不对进不去 —— 这是覆盖升级最容易踩的坑。
#
# 会被保留的（新包里没有这些文件，复制时不会动它们）：
#   pgdata\            数据库
#   jwt.key            登录密钥
#   license.dat        授权
#   app\data\transcripts\   对话记录
#   app\data\task-archives\ 任务归档
#   app\data\*.log     日志
#
# 用法：把本脚本和新版完整包放在一起，双击运行，按提示选旧包目录。

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }
function Die($msg) { Say ''; Say "!! $msg" 'Red'; Say ''; Read-Host '按回车退出'; exit 1 }

Say ''
Say '==========================================================' 'Cyan'
Say '  ARTEX 完整包覆盖升级' 'Cyan'
Say '==========================================================' 'Cyan'
Say ''
Say '  会覆盖：程序、技能、工具链、默认配置' 'Gray'
Say '  会保留：数据库、config.json、jwt.key、授权、对话记录' 'Gray'
Say ''

# ── 1. 找新包 ────────────────────────────────────────────────
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$newZip = Get-ChildItem $here -Filter 'ARTEX-*-Windows-x64-full.zip' -ErrorAction SilentlyContinue |
          Sort-Object Name -Descending | Select-Object -First 1

if (-not $newZip) {
    Say "没找到新版完整包（ARTEX-*-Windows-x64-full.zip）。" 'Yellow'
    Say "请把本脚本和新包 zip 放在同一个文件夹里。" 'Yellow'
    Die '找不到新包'
}

$newVer = '?'
if ($newZip.Name -match 'ARTEX-([\d.]+)-') { $newVer = $Matches[1] }
Say "新包：$($newZip.Name)" 'Green'
Say "版本：$newVer" 'Green'
Say ''

# ── 2. 选旧包目录 ────────────────────────────────────────────
Say '请选择**现在正在用的那个 ARTEX 目录**（里面应该有 config.json 和 pgdata 文件夹）' 'Yellow'
Say ''

$dlg = New-Object System.Windows.Forms.FolderBrowserDialog
$dlg.Description = '选择当前的 ARTEX 安装目录（含 config.json / pgdata）'
$dlg.ShowNewFolderButton = $false
if ($dlg.ShowDialog() -ne 'OK') { Die '已取消' }

$oldDir = $dlg.SelectedPath
Say "旧包：$oldDir" 'Green'

# ── 3. 校验旧包 ──────────────────────────────────────────────
$cfgPath = $null
foreach ($c in @("$oldDir\config.json", "$oldDir\app\config.json")) {
    if (Test-Path $c) { $cfgPath = $c; break }
}
if (-not $cfgPath) {
    Die "这个目录里找不到 config.json，看起来不是 ARTEX 安装目录。`n   选错了会覆盖掉别的东西，已中止。"
}
$hasPg = Test-Path "$oldDir\pgdata" -PathType Container
$hasExe = (Test-Path "$oldDir\app\artex.exe") -or (Test-Path "$oldDir\artex.exe")

Say "  找到 config.json：$cfgPath" 'Gray'
Say "  找到 pgdata：$(if ($hasPg) { '是' } else { '否（可能还没初始化过，或旧版放在别处）' })" 'Gray'
Say "  找到主程序：$(if ($hasExe) { '是' } else { '否' })" 'Gray'

# 读旧版本，方便确认没选错
$oldVer = '?'
foreach ($v in @("$oldDir\VERSION", "$oldDir\app\VERSION")) {
    if (Test-Path $v) { $oldVer = (Get-Content $v -Raw).Trim(); break }
}
Say "  旧版本：$oldVer" 'Gray'
Say ''

# ── 4. 确认 ──────────────────────────────────────────────────
Say "即将把 $newVer 覆盖到 $oldDir" 'Yellow'
Say ''
Say '  config.json 会先备份，覆盖完立刻还原。' 'Gray'
Say '  pgdata 不会动（新包里没有这个目录）。' 'Gray'
Say ''
$ok = Read-Host '确认继续？输入 y 回车'
if ($ok -ne 'y' -and $ok -ne 'Y') { Die '已取消' }

# ── 5. 停服务 ────────────────────────────────────────────────
Say ''
Say '[1/6] 停 ARTEX 进程' 'Yellow'
$killed = 0
Get-Process -Name 'artex','artex.exe' -ErrorAction SilentlyContinue |
    Where-Object { $_.Path -and $_.Path.StartsWith($oldDir, 'OrdinalIgnoreCase') } |
    ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue; $killed++ }
# 按名称兜底（拿不到 Path 的情况）
Get-Process -Name 'artex' -ErrorAction SilentlyContinue |
    ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue; $killed++ }
Say "  停掉 $killed 个进程" 'Gray'
Start-Sleep 2

# ── 6. 备份 config.json ──────────────────────────────────────
Say '[2/6] 备份 config.json' 'Yellow'
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$cfgBackup = "$cfgPath.bak_$stamp"
Copy-Item $cfgPath $cfgBackup -Force
Say "  → $cfgBackup" 'Gray'

# 顺便备份 jwt.key 和 license.dat（虽然不会覆盖，出问题好回滚）
$extraBak = "$oldDir\_upgrade_backup_$stamp"
New-Item -ItemType Directory -Path $extraBak -Force | Out-Null
foreach ($f in @("$oldDir\jwt.key", "$oldDir\app\jwt.key", "$oldDir\license.dat", "$oldDir\app\license.dat")) {
    if (Test-Path $f) { Copy-Item $f $extraBak -Force -ErrorAction SilentlyContinue }
}
Copy-Item $cfgPath $extraBak -Force
Say "  关键文件另存一份 → $extraBak" 'Gray'

# ── 7. 解压覆盖 ──────────────────────────────────────────────
Say '[3/6] 解压新包到临时目录' 'Yellow'
$tmp = Join-Path $env:TEMP "artex_overlay_$stamp"
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
[System.IO.Compression.ZipFile]::ExtractToDirectory($newZip.FullName, $tmp)
$srcRoot = Get-ChildItem $tmp -Directory | Select-Object -First 1
if (-not $srcRoot) { Die '解压后没找到根目录，包可能损坏' }
Say "  → $($srcRoot.Name)" 'Gray'

Say '[4/6] 覆盖文件' 'Yellow'
# 逐项拷贝：新包里的东西全部盖过去，旧包独有的文件保持不动
$copied = 0
$skipped = 0
Get-ChildItem $srcRoot.FullName -Force | ForEach-Object {
    $name = $_.Name
    # 这几样绝不能盖
    if ($name -in @('config.json', 'jwt.key', 'license.dat', 'pgdata', 'data')) {
        Say "  跳过 $name（保护项）" 'DarkGray'
        $skipped++
        return
    }
    $target = Join-Path $oldDir $name
    try {
        if ($_.PSIsContainer) {
            # 必须用 robocopy 做目录合并。
            # Copy-Item src\dir dst\dir -Recurse 在 dst\dir 已存在时**不覆盖**，
            # 而是复制成 dst\dir\dir —— 结果就是"覆盖完了程序还是旧版本"，
            # 还多出一层嵌套。robocopy /E 才是真正的合并覆盖。
            if (-not (Test-Path $target)) {
                New-Item -ItemType Directory -Path $target -Force | Out-Null
            }
            $rc = Start-Process -FilePath 'robocopy.exe' -ArgumentList @(
                $_.FullName, $target, '/E', '/IS', '/IT', '/NFL', '/NDL', '/NJH', '/NJS', '/NC', '/NS', '/NP'
            ) -Wait -PassThru -WindowStyle Hidden
            # robocopy: 0=无变化 1=已复制 2=多余项 3=1+2 … 8 及以上才是真错误
            if ($rc.ExitCode -ge 8) { throw "robocopy 返回 $($rc.ExitCode)" }
        } else {
            Copy-Item $_.FullName $target -Force
        }
        $copied++
    } catch {
        Say "  ! $name : $($_.Exception.Message)" 'Yellow'
    }
}
Say "  覆盖 $copied 项，跳过 $skipped 项" 'Gray'

# ── 8. 还原 config.json ──────────────────────────────────────
Say '[5/6] 还原 config.json' 'Yellow'
Copy-Item $cfgBackup $cfgPath -Force
Say "  ✓ 已还原（数据库密码保持原样）" 'Green'

# ── 9. 校验 ──────────────────────────────────────────────────
Say '[6/6] 校验' 'Yellow'
$errs = @()
if (-not (Test-Path $cfgPath)) { $errs += 'config.json 不见了' }
if ($hasPg -and -not (Test-Path "$oldDir\pgdata")) { $errs += 'pgdata 不见了' }
$newExe = "$oldDir\app\artex.exe"
if (Test-Path $newExe) {
    $ver = '?'
    try {
        $bytes = [System.IO.File]::ReadAllBytes($newExe)
        $txt = [System.Text.Encoding]::ASCII.GetString($bytes)
        $m = [regex]::Matches($txt, 'main\.version=([\d.]+)')
        if ($m.Count -gt 0) { $ver = ($m | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) -join ',' }
    } catch {}
    Say "  app\artex.exe 版本：$ver" 'Gray'
    if ($ver -ne '?' -and $ver -notlike "*$newVer*") {
        $errs += "exe 版本是 $ver，期望 $newVer"
    }
} else {
    $errs += 'app\artex.exe 不存在'
}

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

Say ''
if ($errs.Count -eq 0) {
    Say '==========================================================' 'Green'
    Say '  覆盖完成' 'Green'
    Say '==========================================================' 'Green'
    Say ''
    Say '  下一步：' 'White'
    Say '    1. 双击 start.bat 启动' 'Gray'
    Say '    2. 首次启动会跑数据库迁移，等十几秒' 'Gray'
    Say '    3. 打开面板检查：能登录 / 任务在 / 知识库能开' 'Gray'
    Say ''
    Say '  要回滚：' 'White'
    Say "    把 $extraBak 里的文件拷回去" 'Gray'
    Say "    config.json 的备份在：$cfgBackup" 'Gray'
} else {
    Say '==========================================================' 'Red'
    Say '  覆盖完成，但有异常' 'Red'
    Say '==========================================================' 'Red'
    $errs | ForEach-Object { Say "  ! $_" 'Red' }
    Say ''
    Say "  回滚目录：$extraBak" 'Yellow'
    Say "  config.json 备份：$cfgBackup" 'Yellow'
}

Say ''
Read-Host '按回车退出'
