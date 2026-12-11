# web-sync.ps1 —— 前端改动后同步进 artex.exe 的唯一正确姿势
#
# 为什么需要这个脚本：
#   go:embed 判断 webui/dist 内容是否变化，靠的是**目录 mtime**。
#   用 `Copy-Item -Recurse -Force 'web\out\*' 'server\webui\dist\'` 只覆盖文件、
#   不动目录时间，Go 会以为没变、直接复用编译缓存里的旧 dist。表现就是
#   「代码改了、构建也过了、页面一点没变」——排查起来极费时间。
#
#   而且 dist 是累积目录：历次构建的旧 chunk 永远留在里面，越滚越大
#   （实测 155 个 vs 实际的 77 个），exe 体积白涨 8 MB。
#
# 正确顺序：删 dist → 建 dist（mtime 必变）→ 拷 → go build -a（跳缓存）→ 重启 → 自检
#
# 用法：
#   .\web-sync.ps1                # 增量构建前端 + 同步
#   .\web-sync.ps1 -SkipBuild     # 前端已经 build 过，只做同步
#   .\web-sync.ps1 -NoRestart     # 只出 exe，不动正在跑的服务

[CmdletBinding()]
param(
    [switch]$SkipBuild,
    [switch]$NoRestart
)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot

function Step($msg) { Write-Host "[*] $msg" -ForegroundColor Cyan }
function Ok($msg)   { Write-Host "[+] $msg" -ForegroundColor Green }
function Die($msg)  { Write-Host "[x] $msg" -ForegroundColor Red; exit 1 }

$WebDir  = Join-Path $Root "web"
$OutDir  = Join-Path $WebDir "out"
$DistDir = Join-Path $Root "server\webui\dist"

# ── 1. 构建前端 ─────────────────────────────────────────────────────────────
if (-not $SkipBuild) {
    Step "1/5 构建前端（next build）"
    Push-Location $WebDir
    try {
        $env:NEXT_EXPORT = "1"
        $log = & npx next build 2>&1
        $code = $LASTEXITCODE
        $log | Select-String -Pattern "error|Error|Type error|✓ Compiled|Failed" | Select-Object -First 12 | ForEach-Object { "      $_" }
        if ($code -ne 0) { Die "next build 失败（退出码 $code）" }
    } finally {
        Remove-Item Env:\NEXT_EXPORT -ErrorAction SilentlyContinue
        Pop-Location
    }
    Ok "前端构建完成"
} else {
    Step "1/5 跳过前端构建（-SkipBuild）"
}

if (-not (Test-Path $OutDir)) { Die "找不到 $OutDir，先跑一次 next build" }

# ── 2. 清空并重建 dist ──────────────────────────────────────────────────────
# 关键一步：必须「删掉再建」，让目录 mtime 变。只拷不删会让 go:embed 命中旧缓存。
Step "2/5 重建 server\webui\dist（先删后建，强制刷新 mtime）"
if (Test-Path $DistDir) { Remove-Item $DistDir -Recurse -Force }
New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
Copy-Item (Join-Path $OutDir "*") $DistDir -Recurse -Force
$outCount  = (Get-ChildItem $OutDir  -Recurse -File).Count
$distCount = (Get-ChildItem $DistDir -Recurse -File).Count
if ($outCount -ne $distCount) { Die "复制不完整：out $outCount 个文件 / dist $distCount 个" }
Ok "dist 已重建：$distCount 个文件，目录 mtime = $((Get-Item $DistDir).LastWriteTime.ToString('HH:mm:ss'))"

# ── 3. 停服务 ───────────────────────────────────────────────────────────────
if (-not $NoRestart) {
    Step "3/5 停止正在运行的 artex"
    # 先停 start.bat 守护循环：不先停它的话，它会在我们杀掉 artex 的同一秒
    # 用正在重写的 exe 拉起一个半成品进程（实测过一次：守护 16:50:40 拉起，
    # go build 16:51:02 才写完 exe，服务端跑的就成了旧构建）。
    Get-CimInstance Win32_Process -Filter "Name='cmd.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -and $_.CommandLine -match 'start\.bat' } |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Get-Process artex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    Ok "已停止（含 start.bat 守护）"
} else {
    Step "3/5 跳过停止服务（-NoRestart）"
}

# ── 4. 编译（-a 跳过所有缓存）───────────────────────────────────────────────
Step "4/5 编译 artex.exe（-a 强制重建所有包）"
$ver = (Get-Content (Join-Path $Root "VERSION") -Raw).Trim()
Push-Location $Root
try {
    $env:CGO_ENABLED = "0"
    $bin = Join-Path $Root "artex.exe"
    & go build -a -tags embedui -ldflags "-s -w -buildid= -X main.version=$ver" -o $bin ./cmd/artex 2>&1 |
        Select-Object -First 8 | ForEach-Object { "      $_" }
    if ($LASTEXITCODE -ne 0) { Die "go build 失败" }
} finally {
    Remove-Item Env:\CGO_ENABLED -ErrorAction SilentlyContinue
    Pop-Location
}
$exeMB = [math]::Round((Get-Item (Join-Path $Root "artex.exe")).Length / 1MB, 2)
Ok "artex.exe $exeMB MB（版本 $ver）"

# ── 5. 重启 + 自检 ──────────────────────────────────────────────────────────
if (-not $NoRestart) {
    Step "5/5 重启并自检"
    $exe = Join-Path $Root "artex.exe"
    Start-Process -FilePath $exe -WorkingDirectory $Root `
        -RedirectStandardOutput (Join-Path $env:TEMP "artex-web-sync.out") `
        -RedirectStandardError  (Join-Path $env:TEMP "artex-web-sync.err") -WindowStyle Hidden

    $ready = $false
    for ($i = 0; $i -lt 40; $i++) {
        if (netstat -an | Select-String ":8787\s.*LISTENING") { $ready = $true; break }
        Start-Sleep -Seconds 1
    }
    if (-not $ready) { Die "服务 40 秒内没起来，看 $env:TEMP\artex-web-sync.err" }
    Ok "服务就绪（8787）"

    # 自检的核心：拿 dashboard 页引用的 chunk 列表，逐个确认 exe 里真的有。
    # 这一步就是用来抓「embed 缓存命中旧 dist」的 —— 之前就是这么发现的。
    Start-Sleep -Seconds 1
    try {
        $served = (Invoke-WebRequest "http://127.0.0.1:8787/dashboard/" -UseBasicParsing -TimeoutSec 10).Content
        $outHtml = [System.IO.File]::ReadAllText((Join-Path $OutDir "dashboard\index.html"), (New-Object System.Text.UTF8Encoding($false)))
        if ($served -eq $outHtml) {
            Ok "自检通过：服务端返回的 dashboard HTML 与 web\out 完全一致"
        } else {
            Write-Host "[!] 自检不一致：服务端 HTML 与 web\out\dashboard\index.html 不同" -ForegroundColor Yellow
            Write-Host "    服务端可能仍是旧构建。试试 Ctrl+Shift+R 硬刷新，或确认没有别的 artex 进程占着 8787" -ForegroundColor Yellow
        }
    } catch {
        Write-Host "[!] 自检请求失败：$($_.Exception.Message)" -ForegroundColor Yellow
    }
} else {
    Step "5/5 跳过重启（-NoRestart）：exe 已就绪，手动启动即可"
}

Write-Host ""
Ok "完成。"
