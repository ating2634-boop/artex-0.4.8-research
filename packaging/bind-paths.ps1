# ══════════════════════════════════════════════════════════════════════════════
#  bind-paths.ps1 —— 把「解压到哪」绑进配置与数据库
#
#  为什么需要：
#    程序本身不认路径，但有两样东西会记住绝对路径 ——
#      · config.json 的 knowledge_dir
#      · 数据库 settings.python_interpreter 与 tools 表里各工具的用法说明
#    打包那台机器上的 D:\ARTEX 换到别人机器上就不存在了，所以首次启动时
#    必须按**实际解压位置**重写一遍。
#
#  用法（start.bat 会自动调，不用手跑）：
#     powershell -NoProfile -ExecutionPolicy Bypass -File app\bind-paths.ps1 -Root "D:\artex"
#     powershell ... -Root "D:\artex" -BindTools    # 数据库已起，顺带绑工具路径
#
#  幂等：重复执行结果一致。缺什么工具就跳过什么，绝不写进不存在的路径。
#
#  编码注意（踩过的坑）：
#    1. 本文件必须带 UTF-8 BOM —— PowerShell 5.1 读无 BOM 的 UTF-8 会按 GBK 解析，中文全炸。
#    2. SQL 里所有中文值用 dollar-quoting 内嵌进 UTF-8 的 .sql 文件，
#       不走 psql 的 -v 变量 —— 命令行参数编码取决于控制台代码页（GBK），
#       和 UTF-8 的 SQL 文件混在一起会报 "invalid multibyte character"。
#    3. 调 psql 时显式设 PGCLIENTENCODING=UTF8。
# ══════════════════════════════════════════════════════════════════════════════
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Root,
  [switch]$BindTools
)

$ErrorActionPreference = "Stop"
function Info($m) { Write-Host "[*] $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "[+] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "[!] $m" -ForegroundColor Yellow }

$Root    = (Resolve-Path $Root).Path.TrimEnd('\')
$CfgPath = Join-Path $Root "app\config.json"
if (-not (Test-Path $CfgPath)) { Warn "找不到 $CfgPath"; exit 1 }

# ── 1. knowledge_dir 固化成绝对路径 ─────────────────────────────────────────
# 相对路径依赖「进程工作目录」；有人直接双击 app\artex.exe 就会指到 app\redteam。
# 这里写成解压后的真实路径，之后无论怎么启动都对。
$cfg = Get-Content $CfgPath -Raw | ConvertFrom-Json
$kbAbs = Join-Path $Root "redteam"
if ($cfg.PSObject.Properties.Name -contains "knowledge_dir") {
  $cfg.knowledge_dir = $kbAbs
} else {
  $cfg | Add-Member -NotePropertyName knowledge_dir -NotePropertyValue $kbAbs
}
$json = $cfg | ConvertTo-Json -Depth 6
# Go 的 encoding/json 遇到 BOM 会报「未提供 database」，必须无 BOM
[System.IO.File]::WriteAllText($CfgPath, $json, (New-Object System.Text.UTF8Encoding($false)))
Ok "knowledge_dir → $kbAbs"
Info "（知识库 $(if (Test-Path (Join-Path $kbAbs 'knowledge.db')) { '已找到' } else { '缺失，相关功能将停用' })）"

if (-not $BindTools) { exit 0 }

# ── 2. 绑 Python 解释器与工具命令 ───────────────────────────────────────────
$cfg   = Get-Content $CfgPath -Raw | ConvertFrom-Json
$pgBin = Join-Path $Root "pg\bin\psql.exe"
if (-not (Test-Path $pgBin)) { Warn "找不到 psql：$pgBin"; exit 1 }

# 工具清单：相对包根的路径 → key / 用途。只写实际存在的那些。
$TOOLS = @(
  @{ key = "nuclei";    rel = "data\tools\nuclei.exe";                       desc = "nuclei 模板化漏洞扫描（CVE/暴露面/默认口令）" },
  @{ key = "ffuf";      rel = "data\tools\ffuf.exe";                         desc = "目录/参数 fuzz（可替代 dirb、wfuzz）" },
  @{ key = "naabu";     rel = "data\tools\naabu.exe";                        desc = "ProjectDiscovery 快速端口扫描" },
  @{ key = "subfinder"; rel = "data\tools\subfinder.exe";                    desc = "子域枚举（被动源聚合）" },
  @{ key = "dnsx";      rel = "data\tools\dnsx.exe";                         desc = "DNS 批量解析与爆破" },
  @{ key = "chisel";    rel = "data\tools\chisel.exe";                       desc = "HTTP/WebSocket 隧道；走平台 tunnel 子系统部署，不要裸跑" },
  @{ key = "mimikatz";  rel = "data\tools\mimikatz.exe";                     desc = "Windows 凭据提取（目标侧投递执行）" },
  @{ key = "lazagne";   rel = "data\tools\laZagne.exe";                      desc = "本机保存口令批量提取（目标侧投递执行）" },
  @{ key = "ligolo";    rel = "data\tools\ligolo-agent.exe";                 desc = "ligolo-ng 目标侧 agent（TUN 组网）" },
  @{ key = "peass";     rel = "data\tools\peass\winPEASx64.exe";             desc = "提权枚举脚本集（Windows）" },
  @{ key = "gogo";      rel = "redteam\toolkit\gogo\gogo_windows_amd64.exe"; desc = "gogo v2 内网自动化扫描（大网段首选）" },
  @{ key = "fscan";     rel = "redteam\toolkit\fscan\fscan_windows_x64.exe"; desc = "fscan 内网综合扫描（存活/端口/未授权）" },
  @{ key = "suo5";      rel = "redteam\toolkit\suo5-windows-amd64.exe";      desc = "suo5 WebShell SOCKS5 隧道（内网突破首选）" },
  @{ key = "dirsearch"; rel = "data\tools\dirsearch\dirsearch.py";           desc = "目录/文件爆破（Python）。必须先进它自己的目录再跑，否则 import lib 失败" },
  @{ key = "oneforall"; rel = "data\tools\oneforall\oneforall.py";           desc = "子域收集 OneForAll（Python）。必须先进它自己的目录再跑，否则 import export 失败" }
)

# Python 工具入口（secretsdump / nxc / sqlmap …）：必须 <python> <Scripts\xxx.py> 两段式，
# 直接跑那些 105KB 的 .exe launcher 会找不到解释器。
$PYTOOLS = @(
  @{ key = "secretsdump"; rel = "Scripts\secretsdump.py";     desc = "impacket：远程导出 SAM/LSA/NTDS（需域凭据或哈希）" },
  @{ key = "psexec";      rel = "Scripts\psexec.py";          desc = "impacket：PsExec 远程执行，拿 SYSTEM" },
  @{ key = "wmiexec";     rel = "Scripts\wmiexec.py";         desc = "impacket：WMI 远程执行（比 PsExec 隐蔽）" },
  @{ key = "atexec";      rel = "Scripts\atexec.py";          desc = "impacket：计划任务远程执行" },
  @{ key = "smbclient";   rel = "Scripts\smbclient.py";       desc = "impacket：SMB 文件浏览与上传下载" },
  @{ key = "getnpusers";  rel = "Scripts\GetNPUsers.py";      desc = "impacket：AS-REP roasting 取可爆破哈希" },
  @{ key = "getuserspns"; rel = "Scripts\GetUserSPNs.py";     desc = "impacket：Kerberoasting 取服务票据" },
  @{ key = "nxc";         rel = "Scripts\_nxc-cli.py";        desc = "NetExec：SMB/WinRM/LDAP/MSSQL 协议执行与口令喷洒" },
  @{ key = "sqlmap";      rel = "Scripts\_sqlmap-cli.py";     desc = "sqlmap：SQL 注入检测与利用" },
  @{ key = "pypykatz";    rel = "Scripts\_pypykatz-cli.py";   desc = "pypykatz：LSASS dump 离线解析" }
)

$pyRel = "data\tools\python313\python.exe"
$pyAbs = Join-Path $Root $pyRel
# 兼容两种布局：优先便携版 python313（自包含，能直接分发），
# 其次旧的 postx-venv（依赖外部 base Python，只在开发机上可用）。
if (-not (Test-Path $pyAbs)) {
  $alt = Join-Path $Root "data\tools\postx-venv\Scripts\python.exe"
  if (Test-Path $alt) { $pyAbs = $alt }
}
$hasPy = Test-Path $pyAbs
$pyHome    = Split-Path $pyAbs -Parent

# 收集真实存在的工具
$found = @()
foreach ($t in $TOOLS) {
  if (Test-Path (Join-Path $Root $t.rel)) {
    $found += @{ key = $t.key; abs = (Join-Path $Root $t.rel); desc = $t.desc; kind = "exe" }
  }
}
if ($hasPy) {
  foreach ($t in $PYTOOLS) {
    $abs = Join-Path $pyHome $t.rel
    if (Test-Path $abs) { $found += @{ key = $t.key; abs = $abs; desc = $t.desc; kind = "pyscript" } }
  }
}
if ($found.Count -eq 0 -and -not $hasPy) {
  Warn "包里没有工具链（data\tools / redteam\toolkit 均不存在），跳过工具绑定"
  exit 0
}

# ── 3. 生成 SQL（全部值内嵌，不走 -v）──────────────────────────────────────
# dollar-quoting 的标签，碰到内容里已有该标记就换一个
function SqlLit([string]$s) {
  $tag = "artex"
  $i = 0
  while ($s.Contains("`$$tag`$")) { $i++; $tag = "artex$i" }
  return "`$$tag`$$s`$$tag`$"
}

$agentsJson = '["worker","worker.intranet","pentest","exploit","cloud","avevasion","reverser","payout_analyst","code_auditor","mainagent","auto"]'
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("SET client_encoding = 'UTF8';")
[void]$sb.AppendLine("DO `$do`$ BEGIN IF to_regclass('public.tools') IS NULL THEN RAISE NOTICE 'tools 表不存在，跳过工具绑定'; RETURN; END IF; END `$do`$;")

if ($hasPy) {
  [void]$sb.AppendLine("INSERT INTO settings (key, value) VALUES ('python_interpreter', $(SqlLit $pyAbs))")
  [void]$sb.AppendLine("  ON CONFLICT (key) DO UPDATE SET value = excluded.value WHERE COALESCE(settings.value,'') = '';")
}

foreach ($f in $found) {
  switch ($f.kind) {
    "pyscript" { $usage = "$($f.desc)  用法: `"$pyAbs`" `"$($f.abs)`" <参数>" }
    "exe" {
      if ($f.key -eq "dirsearch" -or $f.key -eq "oneforall") {
        $dir = Split-Path $f.abs -Parent
        $leaf = Split-Path $f.abs -Leaf
        $usage = "$($f.desc)  用法: cd `"$dir`" ; `"$pyAbs`" `"$leaf`" <参数>"
      } else {
        $usage = "$($f.desc)  用法: `"$($f.abs)`" <参数>  (直接用绝对路径，不要用裸命令名)"
      }
    }
  }
  [void]$sb.AppendLine("INSERT INTO tools (key, system, description, schema, agents, enabled, kind, exec)")
  [void]$sb.AppendLine("VALUES ($(SqlLit $f.key), false, $(SqlLit $usage), '{}'::jsonb, $(SqlLit $agentsJson)::jsonb, true, 'shell', '{}'::jsonb)")
  [void]$sb.AppendLine("  ON CONFLICT (key) DO UPDATE SET description = excluded.description, enabled = true;")
}

$sqlFile = Join-Path $env:TEMP ("artex-bind-" + [guid]::NewGuid().ToString("N") + ".sql")
[System.IO.File]::WriteAllText($sqlFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

# ── 4. 执行 ────────────────────────────────────────────────────────────────
# 显式声明客户端编码：Windows 控制台默认 GBK，不声明会让 psql 误判 UTF-8 的 SQL 文件
$env:PGCLIENTENCODING = "UTF8"
$env:PGPASSWORD = "$($cfg.database.password)"
try {
  $psqlArgs = @(
    "-h", "127.0.0.1",
    "-p", "$($cfg.database.port)",
    "-U", "$($cfg.database.user)",
    "-d", "$($cfg.database.dbname)",
    "-v", "ON_ERROR_STOP=1",
    "-q",
    "-f", $sqlFile
  )
  $out = & $pgBin @psqlArgs 2>&1
  if ($LASTEXITCODE -ne 0) {
    Warn "工具路径绑定失败（psql 退出码 $LASTEXITCODE）"
    $out | Select-Object -First 6 | ForEach-Object { Write-Host "    $_" }
    exit 1
  }
  if ($hasPy) { Ok "python_interpreter → $pyAbs" }
  Ok "已绑定 $($found.Count) 个工具的命令路径"
  Info (($found | ForEach-Object { $_.key }) -join ", ")
}
finally {
  Remove-Item $sqlFile -Force -ErrorAction SilentlyContinue
  Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
  Remove-Item Env:\PGCLIENTENCODING -ErrorAction SilentlyContinue
}
