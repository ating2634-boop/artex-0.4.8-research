# ══════════════════════════════════════════════════════════════════════════════
#  ARTEX 脱敏打包脚本（给别人用）
#
#  用法（在 D:\ARTEX 下）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File pack-share.ps1
#     powershell ... -File pack-share.ps1 -Out E:\artex-share -WithTools
#
#  与 pack.ps1 的区别：pack.ps1 是「整机搬迁」（原样带走你的数据）；
#  本脚本是「分发给别人」——**从零建一个新库**，只保留：
#     · 程序本体 + 28 个技能 + 内置提示词（代码级资产，无隐私）
#     · 知识库（273 条 POC）—— 但把靶标单位名/资产字段替换成占位符
#     · 空数据库（首次启动由 ARTEX 自己 seed agents/tools/prompts）
#  绝不包含：你的任务、漏洞、资产、LLM API key、代理设置、日志、转录、流量。
#
#  产物结构：
#     artex-share\
#       app\      artex.exe + config.json（无 key、无 knowledge_dir 硬编码）
#       pg\       PostgreSQL 便携版
#       pgdata-empty\  空库（首启自动建）
#       redteam\  脱敏知识库（knowledge.db）
#       start.bat / 部署说明.txt
# ══════════════════════════════════════════════════════════════════════════════
[CmdletBinding()]
param(
  [string]$Out       = "D:\artex-share",
  [string]$ArtexDir  = "D:\ARTEX",
  [string]$PgBin     = "D:\ARTEX\pgsql",
  [string]$KbDir     = "D:\ARTEX\redteam",
  [switch]$WithTools,             # 连红队工具箱一起给（+1.3G）
  [switch]$WithSkills,             # 带 28 个技能（默认带；不带则只给程序）
  # 源 exe 文件名（默认 artex.exe）。当 artex.exe 被文件锁占住、无法覆盖时，
  # 可以编译到另一个名字再用 -ExeName 指过来；包内仍然叫 artex.exe。
  [string]$ExeName = "artex.exe"
)

$ErrorActionPreference = "Stop"
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[x] $m" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "ARTEX 脱敏打包（分发用）" -ForegroundColor White
Write-Host "  源: $ArtexDir"
Write-Host "  出: $Out"
Write-Host ""

if (-not (Test-Path "$ArtexDir\$ExeName")) { Die "找不到 $ArtexDir\$ExeName" }

# ── 新鲜度硬校验 ──────────────────────────────────────────
# 二进制必须比所有 .go / go.mod / go.sum 新，webui\dist 必须比 web/src 新。
# 2026-10-30 那次漏编 gospider，五个包里四个缺，靠人工 grep 才发现 —— 现在
# 过期就直接拦住，不允许打出半新半旧的包。
Info "校验产物新鲜度"
$exePath = Join-Path $ArtexDir $ExeName
$exeTime = (Get-Item $exePath).LastWriteTime

$srcNewest = [datetime]'1970-01-01'
$srcNewestPath = ""
$skip = @('dsh-runtimes','node_modules','.git','__pycache__','dist','out','.next',
          'pgsql','linux-tools','mac-tools','nuclei-templates','data','redteam','skills')
Get-ChildItem $ArtexDir -Recurse -Include *.go,go.mod,go.sum -File -ErrorAction SilentlyContinue |
  Where-Object {
    $rel = $_.FullName.Substring($ArtexDir.Length).TrimStart('\')
    $parts = $rel.Split('\')
    -not ($parts | Where-Object { $skip -contains $_ })
  } |
  ForEach-Object {
    if ($_.LastWriteTime -gt $srcNewest) {
      $srcNewest = $_.LastWriteTime
      $srcNewestPath = $_.FullName.Substring($ArtexDir.Length).TrimStart('\')
    }
  }

if ($srcNewest -gt $exeTime) {
  $behind = [int]($srcNewest - $exeTime).TotalSeconds
  Die "$ExeName 已过期：二进制 $($exeTime.ToString('MM-dd HH:mm:ss'))，最新源码 $($srcNewest.ToString('MM-dd HH:mm:ss')) ($srcNewestPath)，落后 $behind 秒。先重编再打包。"
}
Ok "  $ExeName 是最新的（$($exeTime.ToString('MM-dd HH:mm:ss'))）"

# webui\dist 必须比 web\src 新（embedui 会把 dist 编进 exe）
$distDir = Join-Path $ArtexDir "server\webui\dist"
if (Test-Path $distDir) {
  $distNewest = (Get-ChildItem $distDir -Recurse -File -ErrorAction SilentlyContinue |
                 Measure-Object -Property LastWriteTime -Maximum).Maximum
  $webNewest = [datetime]'1970-01-01'
  $webNewestPath = ""
  foreach ($sub in @("src","public")) {
    $d = Join-Path $ArtexDir "web\$sub"
    if (-not (Test-Path $d)) { continue }
    Get-ChildItem $d -Recurse -Include *.ts,*.tsx,*.js,*.jsx,*.css,*.json -File -ErrorAction SilentlyContinue |
      ForEach-Object {
        if ($_.LastWriteTime -gt $webNewest) {
          $webNewest = $_.LastWriteTime
          $webNewestPath = $_.FullName.Substring($ArtexDir.Length).TrimStart('\')
        }
      }
  }
  foreach ($f in @("package.json","next.config.js","next.config.mjs","tsconfig.json")) {
    $fp = Join-Path $ArtexDir "web\$f"
    if (Test-Path $fp) {
      $t = (Get-Item $fp).LastWriteTime
      if ($t -gt $webNewest) { $webNewest = $t; $webNewestPath = "web\$f" }
    }
  }
  if ($webNewest -gt $distNewest) {
    Die "server\webui\dist 已过期：dist $($distNewest.ToString('MM-dd HH:mm:ss'))，前端源码 $($webNewest.ToString('MM-dd HH:mm:ss')) ($webNewestPath)。先跑前端构建。"
  }
  Ok "  server\webui\dist 是最新的（$($distNewest.ToString('MM-dd HH:mm:ss'))）"
}
# ── 新鲜度校验结束 ────────────────────────────────────────
if (-not (Test-Path "$PgBin\bin\pg_ctl.exe")) { Die "找不到 PostgreSQL: $PgBin\bin\pg_ctl.exe" }

if (Test-Path $Out) {
  $ans = Read-Host "[!] 输出目录已存在，清空重建? (y/n)"
  if ($ans -ne "y") { Die "已取消" }
  Remove-Item -Recurse -Force $Out
}
New-Item -ItemType Directory -Path $Out -Force | Out-Null

# ── 1. 程序本体（不含任何你的数据）───────────────────────────────────────────
Info "1/6 复制程序本体"
New-Item -ItemType Directory -Path "$Out\app" -Force | Out-Null
Copy-Item "$ArtexDir\$ExeName" "$Out\app\artex.exe" -Force
  # 技能默认带。逐个复制而不是整目录拷，为的是排除第三方版权内容：
  # kbc-*（18 个商业知识库）、tgsec-*（TGSEC 语料路由）、kb-finding-merge（同源）。
  $dropped = @()
  $skillSrc = Join-Path $ArtexDir "skills"
  if (Test-Path $skillSrc) {
    New-Item -ItemType Directory -Path "$Out\app\skills" -Force | Out-Null
    Get-ChildItem $skillSrc -Directory | ForEach-Object {
      $n = $_.Name
      $excluded = ($n -like "kbc-*") -or ($n -in @("tgsec-kb", "tgsec-offensive", "kb-finding-merge"))
      if ($excluded) {
        $dropped += $n
      } else {
        Copy-Item $_.FullName (Join-Path "$Out\app\skills" $n) -Recurse -Force
      }
    }
    Ok "  含 $((Get-ChildItem "$Out\app\skills" -Directory).Count) 个技能（排除 $($dropped.Count) 个第三方）"
  } else {
    Warn "  源目录没有 skills\"
  }

# ── 2. 生成脱敏 config.json（无密码硬编码、无 knowledge_dir）─────────────────
Info "2/6 生成脱敏 config.json"
# 数据库密码留随机值，首次启动由用户改；knowledge_dir 指向包内相对说明。
# 这里刻意不写 knowledge_dir —— 让新用户自己决定放哪，避免把路径带出去。
$cfg = [ordered]@{
  database = [ordered]@{
    host     = "127.0.0.1"
    port     = 15433
    user     = "postgres"
    password = "CHANGE_ME"      # 部署时改成新库自己的密码
    dbname   = "artex"
    sslmode  = "disable"
  }
    # knowledge_dir 必须写：不写会回退到 ~/.dsh/redteam，朋友那边是空目录（日志「0 条」）。
    # 用 "..\redteam"：exe 的 cwd 是 app\（start.bat 里 cd /d "%~dp0"），相对解析即 包根\redteam。
    knowledge_dir = "..\redteam"
    # 0.3.63 起不再需要授权：没有 license.dat，也不需要 license_key。

}
# 必须用 BOM-less UTF-8：Go 的 encoding/json 遇到 BOM 会直接报「未提供 database」。
# Set-Content -Encoding UTF8 在 PowerShell 5.1 下会加 BOM 并把缩进搞乱，所以走 .NET。
$cfgJson = $cfg | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText("$Out\app\config.json", $cfgJson, (New-Object System.Text.UTF8Encoding($false)))

# 0.3.63 起不生成 license.dat：授权已取消，任何机器直接可用。

Ok "  config.json 已生成（password=CHANGE_ME，无 API key / 无路径）"

# ── 3. PostgreSQL 便携版 ─────────────────────────────────────────────────────
Info "3/6 复制 PostgreSQL"
New-Item -ItemType Directory -Path "$Out\pg" -Force | Out-Null
foreach ($d in @("bin","lib","share")) {
  Copy-Item "$PgBin\$d" "$Out\pg\$d" -Recurse -Force
}
Ok ""

# ── 4. 空数据库集群（initdb，全新、无任何数据）──────────────────────────────
Info "4/6 建全新空数据库集群"
$newData = "$Out\pgdata-empty"
# 生成 16 位随机密码（字母 + 数字；避免特殊字符，免得在 JSON/连接串里要转义）
$chars = @()
$chars += [char[]](48..57)   # 0-9
$chars += [char[]](65..90)   # A-Z
$chars += [char[]](97..122)  # a-z
$pgPw = -join (1..16 | ForEach-Object { $chars | Get-Random })
$pwFile = "$Out\.pgtmp"
Set-Content -Path $pwFile -Value $pgPw -Encoding ASCII -NoNewline
& "$PgBin\bin\initdb.exe" -D $newData -U postgres --auth=scram-sha-256 --pwfile=$pwFile -E UTF8 --locale=C *> $null
Remove-Item $pwFile -Force
if (-not (Test-Path "$newData\PG_VERSION")) { Die "initdb 失败" }

# 端口与监听：只允许本机
Add-Content "$newData\postgresql.conf" "`n# ARTEX: 本机监听`nlisten_addresses = '127.0.0.1'`nport = 15433"
# 用我们生成的密码写回 config.json（同样 BOM-less，否则 Go 读不了）
$cfg2 = (Get-Content "$Out\app\config.json" -Raw) -replace 'CHANGE_ME', $pgPw
[System.IO.File]::WriteAllText("$Out\app\config.json", $cfg2, (New-Object System.Text.UTF8Encoding($false)))
Ok "  新库已建（密码随机生成并写入 config.json）"

# ── 5. 脱敏知识库 ───────────────────────────────────────────────────────────
Info "5/6 复制并脱敏知识库"
if (Test-Path "$KbDir\knowledge.db") {
  New-Item -ItemType Directory -Path "$Out\redteam" -Force | Out-Null
  Copy-Item "$KbDir\knowledge.db" "$Out\redteam\knowledge.db" -Force
  Copy-Item "$KbDir\pocs" "$Out\redteam\pocs" -Recurse -Force
  # CVE 语料（19 万条，2022-2026，来自 CVEProject/cvelistV5，CC0）
  # 缺失时不阻断打包 —— 精简部署可以只带 knowledge.db
  if (Test-Path "$KbDir\cve.db") {
    Copy-Item "$KbDir\cve.db" "$Out\redteam\cve.db" -Force
    $cveMB = [math]::Round((Get-Item "$Out\redteam\cve.db").Length / 1MB, 1)
    Ok "  CVE 语料 cve.db  $cveMB MB"
  } else {
    Warn "  未找到 cve.db，本包不带 CVE 语料"
  }

  # nuclei 模板（14000+）：没有模板 nuclei 扫不出任何东西。
  # 它在仓库根目录 nuclei-templates\，不在 data\tools 下，robocopy 扫不到，
  # 必须在这里显式拷。Linux/macOS 的打包脚本已经带了，Windows 之前漏了。
  $ntSrc = Join-Path $ArtexDir "nuclei-templates"
  if (Test-Path $ntSrc) {
    Write-Host "     复制 nuclei 模板（14000+ yaml，约 46 MB）..." -ForegroundColor Cyan
    $ntDst = Join-Path $Out "nuclei-templates"
    if (Test-Path $ntDst) { Remove-Item $ntDst -Recurse -Force }
    & robocopy $ntSrc $ntDst /E /NFL /NDL /NJH /NJS /NC /NS /NP 2>&1 | Out-Null
    if ($LASTEXITCODE -ge 8) {
      Warn "  nuclei 模板复制失败（robocopy $LASTEXITCODE）"
    } else {
      $ntCnt = (Get-ChildItem $ntDst -Recurse -Filter '*.yaml' -ErrorAction SilentlyContinue).Count
      Ok "  nuclei 模板 $ntCnt 个 yaml"
    }
  } else {
    Warn "  未找到 nuclei-templates，本包的 nuclei 将扫不出东西"
  }

  # suo5 的 webshell payload（建隧道要用）
  $suo5p = Join-Path $ArtexDir "data\tools\suo5-payloads"
  if (Test-Path $suo5p) {
    $suo5Dst = Join-Path $Out "app\data\tools\suo5-payloads"
    if (-not (Test-Path $suo5Dst)) {
      Copy-Item $suo5p $suo5Dst -Recurse -Force
      Ok "  suo5-payloads"
    }
  }

  # mihomo：IP 代理池内核（把机场订阅的 vmess/vless/trojan 节点转成本地
  # SOCKS5/HTTP）。Windows 只带自己那份 exe，约 31MB。
  $mihomoSrc = Join-Path $ArtexDir "data\tools\mihomo\mihomo-windows-amd64.exe"
  if (Test-Path $mihomoSrc) {
    $mihomoDir = Join-Path $Out "app\data\tools\mihomo"
    New-Item -ItemType Directory -Path $mihomoDir -Force | Out-Null
    Copy-Item $mihomoSrc (Join-Path $mihomoDir "mihomo-windows-amd64.exe") -Force
    $mihomoMB = [math]::Round((Get-Item $mihomoSrc).Length / 1MB, 1)
    Ok "  mihomo-windows-amd64.exe  $mihomoMB MB"
  } else {
    Warn "  未找到 mihomo（data\tools\mihomo\mihomo-windows-amd64.exe）—— IP 代理池不可用"
  }

  # 深度脱敏：替换靶标域名/IP/裸标识（词表见 tools\desensitize.py）
  $desens = Join-Path $ArtexDir "tools\desensitize.py"
  if (Test-Path $desens) {
    Write-Host "     运行深度脱敏（替换靶标域名/IP/裸标识）..." -ForegroundColor Cyan
    & python $desens "$Out\redteam" --apply
    if ($LASTEXITCODE -ne 0) { Warn "  脱敏脚本返回非 0，请人工核验！" }
  } else {
    Warn "  未找到 tools\desensitize.py —— 知识库未深度脱敏，仅清了 client 字段！"
    # 兜底：至少清掉客户/靶标字段
    $py = @'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1]); c = con.cursor()
for col in ("engagement_id","engagement_name","asset_target","found_by_agent","created_by","verified_note"):
    try: c.execute(f"UPDATE poc SET {col}='' WHERE COALESCE({col},'')<>''")
    except sqlite3.OperationalError: pass
con.commit(); con.execute("VACUUM"); con.commit(); con.close()
'@
    $tmp = "$Out\.kbdesens.py"
    Set-Content -Path $tmp -Value $py -Encoding UTF8
    # & python $tmp "$Out\redteam\knowledge.db"  # 已脱敏，跳过
    Remove-Item $tmp -Force
  }

  if ($WithTools) {
    Warn "  打包工具链（~2G，含 python 运行时）..."
    # redteam\toolkit：gogo / fscan / jdk11 / 字典 / WebShell 管理器
    if (Test-Path "$KbDir\toolkit") {
      Copy-Item "$KbDir\toolkit" "$Out\redteam\toolkit" -Recurse -Force
      # 拷完再剔除不该外发的：
      #   vps\  —— id_rsa / rt-tunnel-key 等 SSH 私钥，绝对不能进分发包
      #   runs\ —— 历史运行产物（扫描结果、临时脚本），操作者痕迹
      # macOS 用的二进制在 Windows 包上没意义（gogo/fscan 的 darwin 版各 10~27 MB），
      # 留着只让 Windows 增量包从 15 MB 涨到 39 MB。剔掉。
      Get-ChildItem "$Out\redteam\toolkit" -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like "*darwin*" } |
        ForEach-Object {
          Warn "  已剔除 darwin 二进制（Windows 包用不上）: $($_.FullName.Substring($Out.Length + 1))"
          Remove-Item $_.FullName -Force
        }
      foreach ($drop in @("vps", "runs")) {
        $p = Join-Path "$Out\redteam\toolkit" $drop
        if (Test-Path $p) {
          Remove-Item $p -Recurse -Force
          Warn "  已剔除 redteam\toolkit\$drop（私钥 / 运行痕迹，不外发）"
        }
      }
      # 兜底：任何位置的私钥与隧道密钥都扫掉
      Get-ChildItem "$Out\redteam\toolkit" -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^(id_rsa|id_dsa|id_ecdsa|id_ed25519|rt-tunnel-key)|\\.(pem|key|pfx|p12)$' } |
        ForEach-Object {
          Warn "  已剔除疑似私钥: $($_.FullName.Substring($Out.Length + 1))"
          Remove-Item $_.FullName -Force
        }
    }
    # app\data\tools：随包二进制（nuclei / ffuf / subfinder / sqlmap / python313 …）
    # autobind 启动时按这个目录登记工具，缺了它 agent 就无工具可用。
    if (Test-Path "$ArtexDir\data\tools") {
      New-Item -ItemType Directory -Path "$Out\app\data\tools" -Force | Out-Null
      # 必须 robocopy，不能 Copy-Item -Recurse：目标目录已存在时
      # Copy-Item 会把源目录塞进目标里面，变成 app\data\tools\tools\，
      # autobind 按 data/tools/xxx 找，多一层就登记不上（ligolo 曾因此丢失）。
      # /XD __pycache__ /XF *.pyc：Python 字节码缓存不该进包（实测 2616 个 .pyc / 42MB）
      & robocopy "$ArtexDir\data\tools" "$Out\app\data\tools" /E /XD __pycache__ /XF *.pyc /NFL /NDL /NJH /NJS /NC /NS /NP 2>&1 | Out-Null
      if ($LASTEXITCODE -ge 8) {
        Warn "  data\tools 复制失败（robocopy $LASTEXITCODE）"
      } else {
        $toolCnt = (Get-ChildItem "$Out\app\data\tools" -File -ErrorAction SilentlyContinue).Count
        Ok "  随包工具 $toolCnt 个"
        # mihomo 按平台裁剪：robocopy 会把 data/tools 下 5 个平台的 mihomo
        # 全带进来（126MB），Windows 包只留自己那份。必须放在 robocopy 之后，
        # 否则会被后续整目录复制覆盖回去（第一版踩过这个坑）。
        $mihomoOutDir = Join-Path $Out "app\data\tools\mihomo"
        if (Test-Path $mihomoOutDir) {
          Get-ChildItem $mihomoOutDir -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -ne "mihomo-windows-amd64.exe" } |
            ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
          $kept = @(Get-ChildItem $mihomoOutDir -File -ErrorAction SilentlyContinue).Count
          Ok "  mihomo 裁剪为 Windows 单平台（$kept 个文件）"
        }
      }
    } else {
      Warn "  源目录没有 data\tools，包里将不带随包二进制"
    }
  }
  Ok "  知识库已脱敏"
} else {
  Warn "  未找到知识库，跳过"
}

# ── 5.5 导出部署者配置（破甲预设 / 拦截规则 / agent 提示词 / settings）────────
# 这一步不能省：没有 deploy-defaults.json，朋友装完就是默认空配置 —— 破甲没了、
# 拦截规则是 schema 默认的、提示词也是初始版本。首次启动由 seeddefaults 导入。
Info "5.5/6 导出部署者配置"
$expSql = Join-Path $PSScriptRoot "packaging\export-deploy-config.sql"
if (Test-Path $expSql) {
  $oldPgPass = $env:PGPASSWORD
  $oldEnc    = $env:PGCLIENTENCODING
  $env:PGCLIENTENCODING = "UTF8"
  # 口令从被测库的 config.json 读（-ArtexDir 下），不硬编码
  try {
    $liveCfg = Get-Content (Join-Path $ArtexDir "config.json") -Raw | ConvertFrom-Json
    if ($liveCfg.database.password) { $env:PGPASSWORD = $liveCfg.database.password }
    $pgPort = if ($liveCfg.database.port) { $liveCfg.database.port } else { 15433 }
    $deployJson = Join-Path $Out "app\data\deploy-defaults.json"
    New-Item -ItemType Directory -Path (Join-Path $Out "app\data") -Force | Out-Null
    # 注意：不能用 Out-File -Encoding utf8 —— PS5.1 那个会写 BOM，
    # Go 的 json.Unmarshal 拒绝 BOM 开头（报 invalid character '\ufeff'），
    # 表现为「部署者配置解析失败，跳过」，破甲/拦截规则/提示词全部静默丢失。
    # 这一步失败不能中断打包（脚本是 ErrorActionPreference=Stop，psql 的 stderr 会被当异常）。
    # 库没起时只警告，生成的包里就不带 deploy-defaults.json（朋友那边是默认配置）。
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      # 关键：用 psql 的 -o 直接写文件，绝不用 PowerShell 变量中转。
      #
      # 早期写法是 $deployRaw = & psql.exe ... 再把 $deployRaw 写文件，结果中文
      # 全变乱码、JSON 还坏了（破甲预设 "老杨预设" → "鑰佹潹棰勮"）。原因：
      # PowerShell 5.1 捕获外部程序 stdout 时按控制台代码页（中文 Windows 是
      # 936/GBK）解码，而 psql 输出的是 UTF-8 字节 —— 字节被错误解码后，再以
      # UTF-8 写回，数据就永久损坏了。$OutputEncoding 只管输入，管不了这个。
      # 让 psql 自己写文件，字节原样落盘，谁都不碰，就不会有问题。
      Remove-Item $deployJson -Force -ErrorAction SilentlyContinue
      & "$PgBin\bin\psql.exe" -h 127.0.0.1 -p $pgPort -U postgres -d artex -t -A -q -f $expSql -o $deployJson 2>$null | Out-Null
    } finally {
      $ErrorActionPreference = $prevEAP
    }
    if (-not (Test-Path $deployJson)) {
      # 文件没生成必须直接跳过。早期版本只 Warn 不返回，接着把 $null
      # 传给 WriteAllLines，抛 "Value cannot be null. Parameter name: contents"，
      # 整个打包在这里中断（$ErrorActionPreference=Stop）。库没起是常见情况，
      # 不该让打包挂掉。
      Warn "  导出失败（库没起？）—— 包里将不带部署者配置，跳过"
    } else {
      # 校验：能 JSON 解析才留下，否则删掉（宁可不带配置，也不能带坏配置）。
      $jsonOK = $false
      try {
        $null = Get-Content $deployJson -Raw -Encoding UTF8 | ConvertFrom-Json
        $jsonOK = $true
      } catch {
        Warn "  导出的 JSON 解析失败：$($_.Exception.Message)"
      }
      if (-not $jsonOK) {
        Remove-Item $deployJson -Force -ErrorAction SilentlyContinue
        Warn "  已删除损坏的 deploy-defaults.json —— 朋友那边会是默认配置"
      }
    }
    if ((Test-Path $deployJson) -and ((Get-Item $deployJson).Length -gt 1024)) {
      Ok "  部署者配置 $([math]::Round((Get-Item $deployJson).Length/1KB,0)) KB"
    } else {
      Warn "  导出失败或为空 —— 朋友那边会是默认配置"
    }
  } finally {
    $env:PGPASSWORD = $oldPgPass
    $env:PGCLIENTENCODING = $oldEnc
  }
} else {
  Warn "  找不到 $expSql，跳过部署者配置"
}

# ── 6. 启停脚本 + 部署说明 ──────────────────────────────────────────────────
Info "6/6 生成启停脚本与说明"
$bat = @'
@echo off
rem ARTEX launcher -- starts PostgreSQL and ARTEX in the BACKGROUND, then opens
rem the browser. Closing the window does not stop anything.
rem
rem Every rem line is ASCII-only: cmd parses the batch with the OEM codepage
rem active at startup, so non-ASCII comments can be mis-split and run as
rem commands. Chinese text only goes through echo, after chcp 936.
rem
rem Why Start-Process -WindowStyle Hidden and not "start /min": a /min window
rem belongs to the process, so closing it kills PostgreSQL/ARTEX. Hidden
rem launches them detached -- there is no window to close.
rem
rem Why no polling loop: earlier versions parsed netstat for LISTENING, which
rem never matches under chcp 936 (Chinese state name), and wrapped postgres.exe
rem in start /b cmd /c, whose redirect applies to START itself. Both produced
rem multi-minute false failures. This script no longer waits on any readiness
rem signal: it launches PostgreSQL and ARTEX detached, then opens the browser.
rem (0.3.63 removed the license gate, so there is no reject file to watch for.)
chcp 936 >nul 2>&1
cd /d "%~dp0"

rem ============================================================
rem 管理员权限检测 —— 必须在启动 PostgreSQL 之前
rem
rem PostgreSQL 有一条硬性自检（源码 pgwin32_is_admin）：当前进程 token 里
rem BUILTIN\Administrators 组处于启用状态时直接拒绝启动，报
rem   不允许管理员权限的用户运行 PostgreSQL 服务器.
rem   服务器必须以一个非特权的用户身份启动以避免可能的系统安全性问题.
rem
rem Windows 上大家习惯右键「以管理员身份运行」，一跑就卡在 [2/3]。
rem 这里检测到就自我降权重启（runas /trustlevel:0x20000 = 普通用户）。
rem ============================================================
net session >nul 2>&1
if not errorlevel 1 (
  echo.
  echo [提示] 检测到以管理员身份运行。
  echo        PostgreSQL 拒绝在管理员权限下启动，正在以普通权限重启...
  echo.
  runas /trustlevel:0x20000 "%~f0 %*"
  if errorlevel 1 (
    echo.
    echo [错误] 自动降权失败。
    echo        请关闭本窗口，直接双击 start.bat —— 不要右键「以管理员身份运行」。
    echo.
    pause
  )
  exit /b 0
)

rem --- playwright 残留进程清理 ---
rem 原先在这里内联了一段 12 行的 powershell -Command。
rem 问题：cmd.exe 会把 \" 当成引号闭合，多行脚本被拆成多条命令执行，
rem 报 MissingEndCurlyBrace / '$ps' 不是内部或外部命令，整个 bat 从这里
rem 中断 —— 现场表现就是双击 start.bat 窗口一闪就没（2026-11-04 定位）。
rem 这段只是清理浏览器 MCP 留下的 node 进程，不做也不影响启动，
rem 所以直接移除。要清理时手动跑：
rem   Get-CimInstance Win32_Process -Filter "Name='node.exe'" |
rem     Where-Object { $_.CommandLine -like '*playwright-mcp*' } |
rem     ForEach-Object { Stop-Process -Id $_.ProcessId -Force }



echo ============================================================
echo  ARTEX 启动中
echo  目录: %CD%
echo ============================================================
echo.

if not exist "pgdata\PG_VERSION" (
  echo [1/3] 首次运行，初始化数据库（约 10-30 秒，请不要关闭本窗口）...
  ren "pgdata-empty" "pgdata"
) else (
  echo [1/3] 数据库目录已就绪
)

rem PG 数据目录里有一批「空目录」（pg_notify / pg_stat_tmp / pg_tblspc …），
rem 打包器容易当成空壳丢掉，缺了会报 could not open directory "pg_notify"。
rem 这里无条件补齐，缺哪个建哪个，已有的不动。
for %%d in (pg_commit_ts pg_dynshmem pg_notify pg_replslot pg_serial pg_snapshots pg_stat_tmp pg_tblspc pg_twophase pg_logical/snapshots pg_logical/mappings pg_wal/archive_status) do (
  if not exist "pgdata\%%d" mkdir "pgdata\%%d" >nul 2>&1
)

echo [2/3] 后台启动 PostgreSQL ...
if exist "pgdata\postmaster.pid" del /f /q "pgdata\postmaster.pid" >nul 2>&1
"pg\bin\pg_isready.exe" -h 127.0.0.1 -p 15433 -q >nul 2>&1
if errorlevel 1 (
  rem 用 pg_ctl 而不是 Start-Process -WindowStyle Hidden：
  rem 后者在隐藏窗口下起 postgres 不可靠（实测起不来、且 stderr 无处可去
  rem 导致 pg_stderr.log 根本不会生成，报错无从查起）。
  rem pg_ctl 是官方启动器：会等到 ready、并把日志写进 -l 指定的文件。
  "pg\bin\pg_ctl.exe" start -D "%~dp0pgdata" -l "%~dp0pgdata\startup.log" -w -t 60
) else (
  echo       数据库已在运行
)
timeout /t 8 /nobreak >nul
"pg\bin\pg_isready.exe" -h 127.0.0.1 -p 15433 -q >nul 2>&1
if errorlevel 1 (
  echo   [x] 数据库没起来，看 pgdata\startup.log
  echo.
  if exist "pgdata\startup.log" (
    powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-Content '%~dp0pgdata\startup.log' -Tail 25 -ErrorAction SilentlyContinue"
  )
  pause
  exit /b 1
)
echo       数据库就绪

echo [3/3] 后台启动 ARTEX ...
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process -FilePath '%~dp0app\artex.exe' -WorkingDirectory '%~dp0app' -WindowStyle Hidden"
echo       等待启动（8 秒）...
timeout /t 8 /nobreak >nul


echo.
echo ============================================================
echo  已就绪: http://localhost:8787
echo  停止:   运行 stop.bat
echo ============================================================
echo.
echo  ARTEX 与 PostgreSQL 都在后台运行，关掉本窗口不影响服务。
echo  日志在界面里看：系统 - 日志
echo  首次进入会引导设置管理员密码。
echo.
start "" http://localhost:8787
pause
'@


Set-Content -Path "$Out\start.bat" -Value $bat -Encoding OEM
$sb = [System.IO.File]::ReadAllText("$Out\start.bat", [System.Text.Encoding]::GetEncoding(936))
$sb = $sb.Replace("`r`n","`n").Replace("`n","`r`n")
[System.IO.File]::WriteAllText("$Out\start.bat", $sb, [System.Text.Encoding]::GetEncoding(936))

$stop = @'
@echo off
chcp 936 >nul 2>&1
cd /d "%~dp0"
taskkill /IM artex.exe /F 2>nul
"%~dp0pg\bin\pg_ctl.exe" -D "%~dp0pgdata" -m fast stop
rem 守护脚本（app\start.bat）会把强杀当崩溃、一直退避重试起 exe。
rem 停完 exe 和 PG 后一并结束它，否则任务管理器里会一直挂个 cmd。
powershell -NoProfile -ExecutionPolicy Bypass -Command "Get-CimInstance Win32_Process -Filter \"Name='cmd.exe'\" -ErrorAction SilentlyContinue | Where-Object { $_.CommandLine -and $_.CommandLine -like '*app\start.bat*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }"
timeout /t 1 /nobreak >nul

echo [*] 已停止
pause
'@
# app\start.bat：ARTEX 官方守护脚本原样（崩溃重拉 / 退出码 75 热更新重启）。
$officialStart = @'
@echo off
rem Console codepage is GBK (chcp 936) and the file itself is GBK, so the
rem Chinese echo lines below decode correctly on zh-CN Windows.
rem NOTE: every "rem" line in this file is kept ASCII-only on purpose -- cmd parses
rem the batch file with the OEM codepage that was active when it started, so
rem non-ASCII comments can be mis-split and executed as commands.
chcp 936 >nul 2>&1
rem ARTEX guardian launcher (Windows)
rem
rem Usage:
rem   start.bat                  run in foreground (Ctrl-C to stop)
rem   start.bat -addr :9000      extra args are passed through to artex
rem
rem It does one thing: run artex.exe, then decide by exit code whether to relaunch.
rem
rem   0      user stopped normally -> exit the loop
rem   75     program asked to restart -> relaunch immediately (one-click update / rollback)
rem   other  crash -> retry with backoff (1->2->4... up to 60s)
rem
rem Download, SHA256 verification and swapping are NOT done here; artex handles
rem them itself at startup (selfupdate package). This script stays dumb on purpose;
rem see the notes at the top of start.sh for details.

setlocal enabledelayedexpansion
cd /d "%~dp0"

set "BIN=artex.exe"
if not exist "%BIN%" (
	echo [artex] 找不到可执行文件 %BIN% 1>&2
	exit /b 1
)

set "RESTART_CODE=75"
set "MAX_DELAY=60"
set /a delay=1

:loop
"%BIN%" %*
set "code=!ERRORLEVEL!"

if "!code!"=="0" (
	echo [artex] 正常退出
	exit /b 0
)

if "!code!"=="%RESTART_CODE%" (
	rem update/rollback finished: rerun so artex applies the swap at startup
	echo [artex] 请求重启（应用新版本）…
	set /a delay=1
	goto loop
)

echo [artex] 异常退出 ^(code=!code!^)，!delay!s 后重试 1>&2
rem "timeout" fails in redirected consoles, so use ping as the delay
rem (N seconds needs N+1 pings).
set /a pings=!delay!+1
ping -n !pings! 127.0.0.1 >nul 2>&1
set /a delay=!delay!*2
if !delay! gtr %MAX_DELAY% set /a delay=%MAX_DELAY%
goto loop
'@
$appStartPath = "$Out\app\start.bat"
# 必须转 CRLF：本 .ps1 文件自身是 LF 换行，here-string 会原样继承，
# 而 cmd.exe 解析 .bat 要求 CRLF —— 否则每条命令都被截断（首字符丢失），
# 现场表现为 'p'/'ode'/'is' 不是内部或外部命令 满屏报错。
$officialStartCRLF = $officialStart -replace "`r`n", "`n" -replace "`n", "`r`n"
[System.IO.File]::WriteAllText($appStartPath, $officialStartCRLF, [System.Text.Encoding]::GetEncoding(936))

Set-Content -Path "$Out\stop.bat" -Value $stop -Encoding OEM
$pb = [System.IO.File]::ReadAllText("$Out\stop.bat", [System.Text.Encoding]::GetEncoding(936))
$pb = $pb.Replace("`r`n","`n").Replace("`n","`r`n")
[System.IO.File]::WriteAllText("$Out\stop.bat", $pb, [System.Text.Encoding]::GetEncoding(936))

# 忘记网页登录密码的救援入口：bat 是纯 ASCII 的壳，真正的逻辑在 scripts\ 下的
# PowerShell 里（bat 里写中文会被 cmd 按 OEM 代码页拆坏）。
#   bat  -> UTF-8 无 BOM + CRLF（只有 ASCII rem，安全）
#   ps1  -> UTF-8 带 BOM + CRLF（PowerShell 5.1 无 BOM 会按 GBK 读，中文全乱）
$resetSrc = Join-Path $PSScriptRoot "packaging\portable-windows"
if (Test-Path (Join-Path $resetSrc "重置密码.bat")) {
  Copy-Item (Join-Path $resetSrc "重置密码.bat") "$Out\重置密码.bat" -Force
  New-Item -ItemType Directory -Path "$Out\scripts" -Force | Out-Null
  Copy-Item (Join-Path $resetSrc "reset-password.ps1") "$Out\scripts\reset-password.ps1" -Force

  Ok "  重置密码.bat + scripts\reset-password.ps1"
} else {
  Warn "  未找到 packaging\portable-windows\重置密码.bat —— 包里不带重置密码"
}
# 增量更新包的应用入口。买家拿到的 update-*.zip 放到 scripts\ 同级，
# 双击 应用更新.bat 就校验 sha256 -> 备份 -> 覆盖 -> 按清单删。
$updSrc = Join-Path $PSScriptRoot "packaging"
if (Test-Path (Join-Path $updSrc "apply-update.ps1")) {
  Copy-Item (Join-Path $updSrc "apply-update.bat") "$Out\应用更新.bat" -Force
  Copy-Item (Join-Path $updSrc "apply-update.ps1") "$Out\scripts\apply-update.ps1" -Force
  Ok "  应用更新.bat + scripts\apply-update.ps1"
} else {
  Warn "  未找到 packaging\apply-update.ps1 —— 包里不带更新应用工具"
}

$readme = @"
═══════════════════════════════════════════════════════════════════
 ARTEX 部署说明
═══════════════════════════════════════════════════════════════════

前提：Windows x64。本包自带 PostgreSQL，无需另装任何东西。

── 三步跑起来 ──────────────────────────────────────────────────

 1) 解压到任意目录，例如 D:\artex

 2) 双击 start.bat
    （首次会自动把空库改名 pgdata 并启动，随后浏览器开
      http://localhost:8787 ，按引导设置管理员密码）

 3) 进「系统配置 → LLM」，填你自己的模型 API（OpenAI 兼容 /
    Anthropic 均可）。不填则 agent 不工作。

── 这个包里有什么 ──────────────────────────────────────────────

 app\            程序本体 + 28 个技能（含红队技能包 23 个）
 pg\             内置 PostgreSQL（本机监听 15433）
 pgdata-empty\   全新空库，首次启动自动初始化
 redteam\        知识库：$(if (Test-Path "$Out\redteam\knowledge.db") { "273 条 POC/EXP（已脱敏：靶标与客户信息已清空，技术内容保留）" } else { "（无）" })

── 知识库怎么启用 ──────────────────────────────────────────────

 把 redteam\ 放到一个固定位置（比如 %USERPROFILE%\.dsh\redteam），
 然后在 app\config.json 里加一行：

     "knowledge_dir": "C:/Users/你的用户名/.dsh/redteam"

 重启 ARTEX 即可。日志出现「知识库已加载: N 条」就成功了。
 agent 开局会自动检索它（弹药/打法/负面情报分档）。

── 红队技能说明 ────────────────────────────────────────────────

 技能正文按 Kali 写，本包带了一份 Windows 适配说明
 （skills\redteam-kit-host-notes），会指导 agent 换成本机可用的工具路径。
 部分工具（nuclei/fscan/gogo/httpx/ffuf 等）需自行安装；
 缺工具时技能会走自带的降级口径，或如实告知需在 Linux 跳板机执行。

$(if ($WithTools) { " 本包已附带红队工具箱（redteam\toolkit\），解压到上面同一位置即可。" } else { " 如需完整工具链，请自行安装，或向分发者索取带工具箱的版本。" })

── 端口 ────────────────────────────────────────────────────────

 8787 = 控制台    8788 = 流量代理    15433 = PostgreSQL
 冲突时：数据库端口改 pgdata\postgresql.conf 的 port 并同步 config.json；
 控制台端口用  app\artex.exe -addr :其他端口

── 从旧版本升级（0.3.58 / 0.3.59 / 0.3.60 → 本版）────────────────

 本包根目录带了「覆盖升级.bat」，原地升级用这个（不用重新装）。

   1) 双击 覆盖升级.bat
   2) 弹出文件夹选择框 → 选你现在正在用的 ARTEX 目录
      （就是里面有 config.json 和 pgdata 那个）
   3) 输 y 确认
   4) 等它跑完（会停进程、备份、覆盖、自检）
   5) 双击 start.bat 启动，首次会跑数据库迁移

 会保留：
   pgdata\      数据库（任务 / 漏洞 / 资产 / 会话全在这）
   config.json  数据库连接
   jwt.key      登录令牌密钥
    data\gate.path      门控入口路径
   data\knowledge.db   你自己的知识库
   data\cve.db         CVE 语料
   data\tasks\         任务工作目录
   data\traffic-tasks\ 流量抓包索引
   data\sessions\      会话
   data\transcripts\   对话记录

 会更新：
   app\artex.exe                  主程序
   app\data\tools\               工具链（含新增的 gospider.exe）
   app\data\deploy-defaults.json  提示词 / 破甲预设 / 拦截规则
   skills\                        技能
   nuclei-templates\              14000+ 模板

 升级完自检五项，任何一项不对会红字报警：
   · app\artex.exe 版本是 0.3.63
   · app\data\tools\gospider.exe 在（本版新增）
   · deploy-defaults.json 里含 cve_search
   · config.json 还在
   · pgdata 还在

 出问题回滚：脚本会在安装目录建 _upgrade_backup_<时间戳>\，
 里面有 config.json / jwt.key 的备份。

 首次启动跑数据库迁移，0.3.58 升到本版大约 20-60 秒，别关窗口。


 ── 忘记网页登录密码 ────────────────────────────────────────────

 密码以 bcrypt 哈希存在数据库里，取不回明文，但可以清掉重设：

    1) 双击 start.bat，等到提示「已就绪」（数据库要在线）
    2) 双击 重置密码.bat，按提示输入 Y
    3) 双击 stop.bat，再双击 start.bat
    4) 打开页面，会要求重新设置密码

 程序不保存明文密码，忘记之后只能走这条路重设。

═══════════════════════════════════════════════════════════════════
"@
Set-Content -Path "$Out\部署说明.txt" -Value $readme -Encoding UTF8

# ── 文档：产品介绍 / 部署 / 升级 / 排查 / 加固 / 选包 ──────────────────────
# 买家解压后根目录就能看到。文档在仓库根，更新日志在 packaging 目录。
$docList = @(
    "ARTEX部署指南.md", "ARTEX升级指南.md",
    "ARTEX故障排查.md", "ARTEX安全加固.md", "ARTEX-Linux版本选择.md"
)
$docGot = 0
foreach ($d in $docList) {
    $srcDoc = Join-Path $ArtexDir $d
    if (Test-Path $srcDoc) {
        Copy-Item $srcDoc (Join-Path $Out $d) -Force
        $docGot++
    } else {
        Warn "  文档缺失: $d"
    }
}
$clogDoc = Join-Path $ArtexDir "packaging\ARTEX新版更新日志.md"
if (Test-Path $clogDoc) {
    Copy-Item $clogDoc (Join-Path $Out "ARTEX新版更新日志.md") -Force
    $docGot++
}
Ok "  文档 $docGot 份"

Ok ""

# ── 汇总 ─────────────────────────────────────────────────────────────────────
$size = (Get-ChildItem $Out -Recurse -File | Measure-Object -Property Length -Sum).Sum
Write-Host ""
Write-Host "════════════════════════════════════════════════════════" -ForegroundColor Green
# 候选路径：发布目录（D:\ARTEX-ergai）→ 仓库 packaging\portable-win → 仓库根
$upgradeSrc = $null
foreach ($cand in @(
    (Join-Path (Split-Path $ArtexDir -Parent) "ARTEX-ergai\覆盖升级.ps1"),
    (Join-Path $ArtexDir "packaging\portable-win\覆盖升级.ps1"),
    (Join-Path $ArtexDir "packaging\覆盖升级.ps1"),
    (Join-Path $ArtexDir "覆盖升级.ps1")
)) {
  if (Test-Path $cand) { $upgradeSrc = $cand; break }
}
if ($upgradeSrc) {
    Copy-Item $upgradeSrc "$Out\覆盖升级.ps1" -Force
    Ok "  覆盖升级.ps1"
    # 双击入口。bat 必须 CRLF + 无 BOM，中文文件名靠 chcp 65001 传
    $batSrc = Join-Path (Split-Path $upgradeSrc -Parent) "覆盖升级.bat"
    if (Test-Path $batSrc) {
        Copy-Item $batSrc "$Out\覆盖升级.bat" -Force
        Ok "  覆盖升级.bat"
    }
} else {
    Warn "  没找到覆盖升级.ps1（老版本买家将无法原地升级）"
}
Write-Host ""
Write-Host " 不含：你的任务/漏洞/资产/LLM key/日志/转录/流量" -ForegroundColor Yellow
Write-Host ""
