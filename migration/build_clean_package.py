#!/usr/bin/env python3
"""构建 ARTEX 干净交付包（staging）。

原则：
  - 平台、技能、军火库、知识库、DSH toolkit、toolchain、pgsql 带上；
  - 不带你现有的 pgdata、任务/流量/会话/草稿、jwt.key、LLM 配置、登录密码；
  - 数据库在目标机器上初始化（空库），登录密码和 LLM 由接收方自己设置；
  - MCP 程序不打包，接收方自己添加。

用法：
  python build_clean_package.py --out D:\\ARTEX-Package-Staging
  python build_clean_package.py --out ... --skip-pgsql      # 快速看结构
  python build_clean_package.py --out ... --no-toolkit      # 不带 redteam\\toolkit
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sqlite3
import sys
import time
from pathlib import Path

SRC_ARTEX = Path(r"D:\ARTEX")
SRC_PGSQL = Path(r"D:\pgsql")
SRC_KB = Path(r"C:\Users\Ql\.dsh\redteam")
SRC_GOBIN = Path(r"C:\Users\Ql\go\bin")
SRC_PY = Path(r"D:\Python313")

# toolkit 顶层不带的私人/临时内容。安装包只保留工具本体。
TOOLKIT_EXCLUDE_NAMES = {
    "vps",                 # 含 SSH 私钥、代理脚本
    "runs",                # 个人运行记录
    "__pycache__",
    ".git",
    "Behinder",            # 与 Behinder_v4.1 里的 jar 完全相同（sha256 一致）
    "Behinder_v4.1.t00ls.zip",  # 与解压目录重复
    "thb_inlog.txt",       # Behinder 运行日志
    "jumper.log", "jumper.js",
    "hid.vbs", "hidjumper.vbs",
    "dga_jumper.py", "dga_jumper.xml", "dga_jumper_nocmd.xml",
    "p78.out", "p78_client.py", "p79.out", "p79.py", "result.txt",
    "run_jumper.cmd", "s5loop.cmd",
    "suo5_run_176.bat", "suo5_keepalive.cmd", "suo5_sched.out",
    "suo5_1082.log", "suo5_1086_wd.log", "suo5_direct_new.log",
    "suo5_direct_new.log.err", "zz_suo5_1084.log", "zz_suo5_1084.log.err",
}

TOOLKIT_EXCLUDE_SUFFIX = (".log", ".out", ".tmp", ".zip", ".pyc", ".orig")

# 主要工具清单。path 相对包根；dir 类型只校验存在性。
MANIFEST_TOOLS = [
    # 运行时
    ("python", "runtime", "toolchain/runtimes/python", ["worker", "pentest", "exploit"]),
    # 侦察
    ("nuclei", "vuln-scan", "toolchain/bin/nuclei.exe", ["worker", "pentest", "exploit"]),
    ("ffuf", "recon", "toolchain/bin/ffuf.exe", ["worker", "pentest"]),
    ("subfinder", "recon", "toolchain/bin/subfinder.exe", ["worker", "pentest"]),
    ("fscan", "recon", "redteam/toolkit/fscan", ["worker", "pentest"]),
    ("gogo", "recon", "redteam/toolkit/gogo", ["worker", "pentest"]),
    ("dnsx", "recon", "redteam/toolkit/dnsx", ["worker", "pentest"]),
    ("httpx", "recon", "redteam/toolkit/httpx", ["worker", "pentest"]),
    ("katana", "recon", "redteam/toolkit/katana", ["worker", "pentest"]),
    ("naabu", "recon", "redteam/toolkit/naabu", ["worker", "pentest"]),
    # Web 利用
    ("sqlmap", "web-exploit", "toolchain/python/sqlmap/sqlmap.py", ["worker", "pentest", "exploit"]),
    # 隧道
    ("frp", "tunnel", "redteam/toolkit/frp", ["worker", "exploit"]),
    ("chisel", "tunnel", "redteam/toolkit/chisel", ["worker", "exploit"]),
    ("suo5", "tunnel", "redteam/toolkit/suo5", ["worker", "exploit"]),
    ("ligolo", "tunnel", "ARTEX/data/tools/ligolo-proxy.exe", ["worker", "exploit"]),
    # WebShell 管理
    ("godzilla", "webshell", "redteam/toolkit/godzilla.jar", ["worker", "exploit"]),
    ("behinder", "webshell", "redteam/toolkit/Behinder_v4.1/Behinder.jar", ["worker", "exploit"]),
    ("antsword", "webshell", "redteam/toolkit/AntSword", ["worker", "exploit"]),
    # 凭据 / 后渗透
    ("mimikatz", "credential", "ARTEX/data/tools/mimikatz.exe", ["worker", "exploit"]),
    ("lazagne", "credential", "ARTEX/data/tools/laZagne.exe", ["worker", "exploit"]),
    ("peass", "post-exploit", "ARTEX/data/tools/peass", ["worker", "exploit"]),
]

# 当前机器上没有、但工具链里最好有的。只报告，不阻断打包。
MISSING_HINTS = [
    "hashcat", "john", "certipy", "rubeus", "sharphound", "kerbrute",
    "responder", "coercer", "masscan", "gowitness", "ysoserial",
    "jndiexploit", "phpggc", "donut",
]


def log(msg: str) -> None:
    print(f"[*] {msg}", flush=True)


def force_rmtree(path: Path) -> None:
    """删除只读文件也能成功（toolkit 里有 .git 对象）。"""
    def onerror(func, p, _exc):
        try:
            os.chmod(p, 0o700)
            func(p)
        except Exception:
            pass

    if path.exists():
        shutil.rmtree(path, onerror=onerror)


def sha256_file(path: Path) -> str:
    try:
        if not path.is_file() or path.stat().st_size > 512 * 1024 * 1024:
            return ""
        h = hashlib.sha256()
        with path.open("rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        return h.hexdigest()
    except OSError:
        return ""


def dir_size(path: Path) -> int:
    total = 0
    if not path.exists():
        return 0
    for p in path.rglob("*"):
        try:
            if p.is_file():
                total += p.stat().st_size
        except OSError:
            pass
    return total


def copy_file(src: Path, dst: Path) -> None:
    if not src.is_file():
        raise FileNotFoundError(src)
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)


def copy_tree(src: Path, dst: Path, ignore=None) -> None:
    if not src.exists():
        log(f"跳过不存在的目录: {src}")
        return
    shutil.copytree(src, dst, dirs_exist_ok=True, ignore=ignore, symlinks=False)


def ignore_artex_tools(dir_path: str, names: list[str]) -> set[str]:
    at_root = Path(dir_path).resolve() == (SRC_ARTEX / "data" / "tools").resolve()
    skip = {"__pycache__", ".delete-staging"}
    if at_root:
        # 只排除 data/tools/impacket 这个目录联接；不要误伤
        # postx-venv/Lib/site-packages/impacket 这个 Python 包。
        skip.add("impacket")
    return {n for n in names if n in skip or n.endswith((".log", ".tmp"))}


def ignore_toolkit(dir_path: str, names: list[str]) -> set[str]:
    out: set[str] = set()
    at_root = Path(dir_path).resolve() == (SRC_KB / "toolkit").resolve()
    for n in names:
        if at_root and n in TOOLKIT_EXCLUDE_NAMES:
            out.add(n)
            continue
        if n in (".git", "__pycache__") or n.endswith((".", " ")):
            out.add(n)
            continue
        if n.lower().endswith(TOOLKIT_EXCLUDE_SUFFIX) or ".bak" in n.lower():
            out.add(n)
    return out


def ignore_kb_backups(_dir_path: str, names: list[str]) -> set[str]:
    """跳过 Windows 不允许的文件名（结尾点/空格）和补丁备份副本。"""
    out: set[str] = set()
    for n in names:
        if n.endswith((".", " ")) or n.startswith("backup-") or n.startswith("before-restore-"):
            out.add(n)
    return out


def snapshot_kb(src_db: Path, dst_db: Path) -> None:
    """用 SQLite backup API 取一致性快照，避免直接拷贝 WAL。"""
    dst_db.parent.mkdir(parents=True, exist_ok=True)
    src = sqlite3.connect(f"file:{src_db.as_posix()}?mode=ro", uri=True)
    try:
        dst = sqlite3.connect(str(dst_db))
        try:
            src.backup(dst)
            dst.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        finally:
            dst.close()
    finally:
        src.close()


def write_text(path: Path, text: str, bom: bool = False) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    enc = "utf-8-sig" if bom else "utf-8"
    path.write_text(text, encoding=enc, newline="\n")


def write_json(path: Path, data, bom: bool = False) -> None:
    write_text(path, json.dumps(data, ensure_ascii=False, indent=2) + "\n", bom=bom)


def build_artex(out: Path, with_tools: bool = True) -> None:
    log("复制 ARTEX 平台（exe / skills%s）" % (" / data/tools" if with_tools else ""))
    dst = out / "ARTEX"
    dst.mkdir(parents=True, exist_ok=True)
    copy_file(SRC_ARTEX / "artex.exe", dst / "artex.exe")
    copy_file(SRC_ARTEX / "start.bat", dst / "start.bat")
    copy_tree(SRC_ARTEX / "skills", dst / "skills")
    if with_tools:
        copy_tree(SRC_ARTEX / "data" / "tools", dst / "data" / "tools", ignore=ignore_artex_tools)
    else:
        # 精简包：保留 data 目录，方便首次启动写日志/会话，但不带军火库。
        (dst / "data").mkdir(parents=True, exist_ok=True)
    for extra in ("LICENSE", "README.md"):
        p = SRC_ARTEX / extra
        if p.exists():
            copy_file(p, dst / extra)


def build_pgsql(out: Path, enabled: bool) -> None:
    if not enabled:
        log("跳过 pgsql（--skip-pgsql）")
        return
    log("复制 PostgreSQL 便携版（只带运行需要的 bin/lib/share）")
    dst = out / "pgsql"
    dst.mkdir(parents=True, exist_ok=True)
    # pgAdmin 4 有 715 MB，ARTEX 完全不用；doc/include/StackBuilder 也不是运行时必需。
    skip = {"pgAdmin 4", "doc", "include", "StackBuilder"}
    for entry in SRC_PGSQL.iterdir():
        if entry.name in skip:
            continue
        if entry.is_dir():
            copy_tree(entry, dst / entry.name)
        else:
            copy_file(entry, dst / entry.name)


def build_kb(out: Path, with_toolkit: bool) -> None:
    log("复制知识库（一致性快照）与附件")
    dst = out / "redteam"
    dst.mkdir(parents=True, exist_ok=True)
    snapshot_kb(SRC_KB / "knowledge.db", dst / "knowledge.db")
    for name in ("pocs", "patches", "skills"):
        ignore = ignore_kb_backups if name == "patches" else None
        copy_tree(SRC_KB / name, dst / name, ignore=ignore)
    if with_toolkit:
        log("复制 redteam/toolkit（已排除私钥、日志、临时文件）")
        copy_tree(SRC_KB / "toolkit", dst / "toolkit", ignore=ignore_toolkit)
    else:
        log("跳过 redteam/toolkit（--no-toolkit）")


def build_python_runtime(out: Path) -> None:
    """把基础 Python 运行时收进包，避免目标机必须装 Python。

    postx-venv 仍然保留（impacket/nxc/pypykatz 在它自己的 site-packages 里），
    启动脚本会把 pyvenv.cfg 的 home/executable 指到这里的便携运行时。
    """
    log("复制便携 Python 运行时（约 80 MB）")
    dst = out / "toolchain" / "runtimes" / "python"
    skip = {
        "site-packages", "test", "idlelib", "tkinter", "turtledemo",
        "Doc", "share", "include", "libs", "Scripts", "__pycache__",
        "玩家数据.md", "玩家数据.md.bak",
    }

    def ignore(_dir: str, names: list[str]) -> set[str]:
        return {n for n in names if n in skip or n.endswith((".pyc", ".log"))}

    copy_tree(SRC_PY, dst, ignore=ignore)


def build_toolchain(out: Path) -> tuple[list[dict], list[str]]:
    log("收集 toolchain（PATH 工具 + sqlmap）")
    tc = out / "toolchain"
    (tc / "bin").mkdir(parents=True, exist_ok=True)
    (tc / "python").mkdir(parents=True, exist_ok=True)

    for name in ("nuclei.exe", "ffuf.exe", "subfinder.exe"):
        src = SRC_GOBIN / name
        if src.exists():
            copy_file(src, tc / "bin" / name)
        else:
            log(f"缺少 PATH 工具: {src}")

    sqlmap_src = SRC_PY / "Lib" / "site-packages" / "sqlmap"
    if sqlmap_src.exists():
        copy_tree(sqlmap_src, tc / "python" / "sqlmap", ignore=lambda d, n: {"__pycache__"} & set(n))
        write_text(
            tc / "bin" / "sqlmap.cmd",
            '@echo off\r\n'
            'set "ROOT=%~dp0.."\r\n'
            '"%ROOT%\\..\\ARTEX\\data\\tools\\postx-venv\\Scripts\\python.exe" '
            '"%ROOT%\\python\\sqlmap\\sqlmap.py" %*\r\n',
        )
    else:
        log(f"缺少 sqlmap 源码: {sqlmap_src}")

    # frp 的包内二进制是 Linux 版（给 VPS/目标侧用），Windows 本机不要做 .cmd 包装器。
    # 技能里按 $DSH_HOME/redteam/toolkit/frp/... 使用完整路径。
    if not (tc / "bin" / "frpc.exe").exists():
        pass

    entries: list[dict] = []
    missing: list[str] = []
    platform_by_name = {
        "python": "windows/amd64",
        "nuclei": "windows/amd64", "ffuf": "windows/amd64", "subfinder": "windows/amd64",
        "sqlmap": "windows/amd64", "ligolo": "windows/amd64",
        "mimikatz": "windows/amd64", "lazagne": "windows/amd64", "peass": "windows/amd64",
        "godzilla": "windows/amd64", "behinder": "windows/amd64", "antsword": "windows/amd64",
        "frp": "linux/amd64", "fscan": "linux/amd64", "gogo": "linux/amd64",
        "dnsx": "linux/amd64", "httpx": "linux/amd64", "katana": "linux/amd64",
        "naabu": "linux/amd64", "chisel": "linux/amd64", "suo5": "linux/amd64",
    }
    for name, phase, rel, agents in MANIFEST_TOOLS:
        p = out / rel
        plat = platform_by_name.get(name, "windows/amd64")
        if p.exists():
            entries.append(
                {
                    "name": name,
                    "phase": phase,
                    "platform": plat,
                    "path": rel,
                    "sha256": sha256_file(p),
                    "agents": agents,
                    "status": "available",
                }
            )
        else:
            missing.append(name)
            entries.append(
                {
                    "name": name,
                    "phase": phase,
                    "platform": plat,
                    "path": rel,
                    "sha256": "",
                    "agents": agents,
                    "status": "missing",
                }
            )

    # 只报告当前机器本来就没有的工具，避免和上面的 missing 重复。
    hints = [n for n in MISSING_HINTS if n not in {e["name"] for e in entries}]
    write_json(tc / "manifest.json", {"schema": 1, "tools": entries, "suggested_missing": hints})

    write_text(
        tc / "env.cmd",
        "@echo off\r\n"
        "rem ARTEX 干净包环境：工具路径 / DSH_HOME / 知识库目录\r\n"
        'set "ROOT=%~dp0"\r\n'
        'if "%ROOT:~-1%"=="\\" set "ROOT=%ROOT:~0,-1%"\r\n'
        'set "DSH_HOME=%ROOT%"\r\n'
        'set "ARTEX_KB_DIR=%ROOT%\\redteam"\r\n'
        'set "ARTEX_HOME=%ROOT%\\ARTEX"\r\n'
        'set "PATH=%ROOT%\\toolchain\\bin;%PATH%"\r\n',
    )
    return entries, missing


CONFIG_TEMPLATE = {
    "database": {
        "host": "127.0.0.1",
        "port": 15433,
        "user": "postgres",
        "password": "__DB_PASSWORD__",
        "dbname": "artex",
        "sslmode": "disable",
    },
    "knowledge_dir": "__PKG_ROOT__\\redteam",
    "toolchain_dir": "__PKG_ROOT__\\toolchain",
    "tunnel_port_range": "24000-25000",
    "task_proxy_port_range": "25100-25199",
    "callback_addr": "",
}


def write_runtime_scripts(out: Path, with_arsenal: bool = True, with_kb: bool = True, with_toolchain: bool = True) -> None:
    log("生成初始化/启动/停止脚本和说明")
    (out / "ARTEX").mkdir(parents=True, exist_ok=True)
    cfg_template = dict(CONFIG_TEMPLATE)
    if not with_kb:
        cfg_template["knowledge_dir"] = ""
    if not with_toolchain:
        cfg_template["toolchain_dir"] = ""
    write_json(out / "config.clean.json", cfg_template)

    init_ps1 = r'''param(
  [int]$PgPort = 15433,
  [string]$DbPassword = ""
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$pgBin = Join-Path $root 'pgsql\bin'
$pgData = Join-Path $root 'pgdata'
$artexDir = Join-Path $root 'ARTEX'

if (Test-Path (Join-Path $pgData 'PG_VERSION')) {
  Write-Host "数据库已初始化：$pgData"
  exit 0
}
if (-not $DbPassword) {
  $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
  $DbPassword = -join (1..24 | ForEach-Object { $chars[(Get-Random -Maximum $chars.Length)] })
}

New-Item -ItemType Directory -Force -Path $pgData | Out-Null
$pwFile = Join-Path $env:TEMP ("artex-pg-" + [guid]::NewGuid().ToString('N') + ".txt")
Set-Content -LiteralPath $pwFile -Value $DbPassword -NoNewline -Encoding ascii
try {
  & (Join-Path $pgBin 'initdb.exe') -D $pgData -U postgres -A scram-sha-256 --pwfile=$pwFile -E UTF8 --locale=C | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "initdb 失败（退出码 $LASTEXITCODE）" }
} finally {
  Remove-Item -LiteralPath $pwFile -Force -ErrorAction SilentlyContinue
}

$log = Join-Path $pgData 'server.log'
$err = Join-Path $pgData 'server.err.log'
Start-Process -FilePath (Join-Path $pgBin 'postgres.exe') `
  -ArgumentList '-D', $pgData, '-p', $PgPort `
  -RedirectStandardOutput $log -RedirectStandardError $err -WindowStyle Hidden
$ok = $false
for ($i = 0; $i -lt 60; $i++) {
  if (netstat -an | Select-String ":$PgPort\s.*LISTENING") { $ok = $true; break }
  Start-Sleep -Seconds 1
}
if (-not $ok) { throw "PostgreSQL 未能在 60 秒内启动，见 $err" }

$env:PGPASSWORD = $DbPassword
& (Join-Path $pgBin 'createdb.exe') -h 127.0.0.1 -p $PgPort -U postgres artex
if ($LASTEXITCODE -ne 0) { throw "创建 artex 数据库失败" }
& (Join-Path $pgBin 'pg_ctl.exe') -D $pgData -m fast stop | Out-Null

$kbDir = Join-Path $root 'redteam'
$tcDir = Join-Path $root 'toolchain'
$kbValue = if (Test-Path $kbDir) { $kbDir } else { '' }
$tcValue = if (Test-Path $tcDir) { $tcDir } else { '' }
$cfg = [ordered]@{
  database = [ordered]@{
    host = '127.0.0.1'; port = $PgPort; user = 'postgres';
    password = $DbPassword; dbname = 'artex'; sslmode = 'disable'
  }
  knowledge_dir = $kbValue
  toolchain_dir = $tcValue
  tunnel_port_range = '24000-25000'
  task_proxy_port_range = '25100-25199'
  callback_addr = ''
}
$json = $cfg | ConvertTo-Json -Depth 5
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $artexDir 'config.json'), $json, $utf8NoBom)
Write-Host ""
Write-Host "初始化完成。"
Write-Host "数据库密码已写入 ARTEX\\config.json，不需要手动记。"
Write-Host "下一步：双击 启动.bat，浏览器里设置登录密码，然后在 LLM 页添加你自己的 Key。"
'''

    start_ps1 = r'''param([switch]$Open)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$pgPort = 15433

if (-not (Test-Path (Join-Path $root 'pgdata\PG_VERSION'))) {
  throw "还没有初始化数据库，请先运行 初始化数据库.ps1"
}

$env:DSH_HOME = $root
$kbDir = Join-Path $root 'redteam'
if (Test-Path $kbDir) { $env:ARTEX_KB_DIR = $kbDir }
$env:ARTEX_HOME = Join-Path $root 'ARTEX'
$tcBin = Join-Path $root 'toolchain\bin'
if (Test-Path $tcBin) { $env:PATH = $tcBin + ';' + $env:PATH }

# 重建 data/tools/impacket 目录联接（打包时排除了这个 junction）。
$junc = Join-Path $root 'ARTEX\data\tools\impacket'
$venvScripts = Join-Path $root 'ARTEX\data\tools\postx-venv\Scripts'
if ((Test-Path $venvScripts) -and -not (Test-Path $junc)) {
  try {
    New-Item -ItemType Junction -Path $junc -Target $venvScripts | Out-Null
  } catch {
    Write-Warning "创建 impacket 目录联接失败: $($_.Exception.Message)"
  }
}

# 把 impacket/nxc/pypykatz 的 venv 指到包内便携 Python，换机器/换盘符也能用。
$pyHome = Join-Path $root 'toolchain\runtimes\python'
$venvCfg = Join-Path $root 'ARTEX\data\tools\postx-venv\pyvenv.cfg'
if ((Test-Path $venvCfg) -and (Test-Path (Join-Path $pyHome 'python.exe'))) {
  $lines = Get-Content -LiteralPath $venvCfg
  $new = foreach ($line in $lines) {
    if ($line -match '^\s*home\s*=') { "home = $pyHome" }
    elseif ($line -match '^\s*executable\s*=') { "executable = $(Join-Path $pyHome 'python.exe')" }
    elseif ($line -match '^\s*command\s*=') { "command = $(Join-Path $pyHome 'python.exe') -m venv" }
    else { $line }
  }
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllLines($venvCfg, $new, $utf8NoBom)
}

if (-not (netstat -an | Select-String ":$pgPort\s.*LISTENING")) {
  Write-Host "启动 PostgreSQL ..."
  $pgData = Join-Path $root 'pgdata'
  Start-Process -FilePath (Join-Path $root 'pgsql\bin\postgres.exe') `
    -ArgumentList '-D', $pgData, '-p', $pgPort `
    -RedirectStandardOutput (Join-Path $pgData 'server.log') `
    -RedirectStandardError (Join-Path $pgData 'server.err.log') -WindowStyle Hidden
  $ok = $false
  for ($i = 0; $i -lt 60; $i++) {
    if (netstat -an | Select-String ":$pgPort\s.*LISTENING") { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  if (-not $ok) { throw "PostgreSQL 启动失败，见 pgdata\server.err.log" }
}

if (@(Get-Process artex -ErrorAction SilentlyContinue).Count -eq 0) {
  Write-Host "启动 ARTEX ..."
  Start-Process -FilePath (Join-Path $root 'ARTEX\start.bat') `
    -WorkingDirectory (Join-Path $root 'ARTEX') -WindowStyle Hidden
  $ok = $false
  for ($i = 0; $i -lt 40; $i++) {
    if (netstat -an | Select-String ':8787\s.*LISTENING') { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  if (-not $ok) { throw "ARTEX 启动失败，见 ARTEX\data\artex-err.log" }
}

Write-Host ""
Write-Host "已就绪: http://127.0.0.1:8787"
Write-Host "首次使用：浏览器里设置登录密码，然后到 LLM 页添加你自己的模型 Key。"
Write-Host "停止: 双击 停止.bat"
if ($Open) { Start-Process 'http://127.0.0.1:8787' }
'''

    stop_ps1 = r'''$ErrorActionPreference = 'Continue'
$root = $PSScriptRoot
Get-CimInstance Win32_Process | Where-Object {
  $_.Name -eq 'cmd.exe' -and $_.CommandLine -match 'ARTEX\\start\.bat'
} | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process artex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
if (netstat -an | Select-String ':15433\s.*LISTENING') {
  & (Join-Path $root 'pgsql\bin\pg_ctl.exe') -D (Join-Path $root 'pgdata') -m fast stop | Out-Null
}
Write-Host "已停止。"
'''

    write_text(out / "初始化数据库.ps1", init_ps1, bom=True)
    write_text(out / "启动.ps1", start_ps1, bom=True)
    write_text(out / "停止.ps1", stop_ps1, bom=True)

    reset_ps1 = r'''param([string]$NewPassword = "")
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$cfgPath = Join-Path $root 'ARTEX\config.json'
if (-not (Test-Path $cfgPath)) { throw "找不到 ARTEX\config.json，请先运行 初始化数据库.bat" }
$cfg = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
$port = [int]$cfg.database.port
$user = [string]$cfg.database.user
$db = [string]$cfg.database.dbname
$dbPass = [string]$cfg.database.password
$pgBin = Join-Path $root 'pgsql\bin'
$pgData = Join-Path $root 'pgdata'

function Read-Plain([string]$prompt) {
  $sec = Read-Host $prompt -AsSecureString
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)
  try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
  finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

if (-not $NewPassword) {
  $p1 = Read-Plain "输入新密码（至少 8 位）"
  $p2 = Read-Plain "再次输入新密码"
  if ($p1 -ne $p2) { throw "两次输入不一致" }
  $NewPassword = $p1
}
if ($NewPassword.Length -lt 8) { throw "密码至少 8 位" }

$started = $false
if (-not (netstat -an | Select-String ":$port\s.*LISTENING")) {
  Write-Host "启动 PostgreSQL ..."
  Start-Process -FilePath (Join-Path $pgBin 'postgres.exe') `
    -ArgumentList '-D', $pgData, '-p', $port `
    -RedirectStandardOutput (Join-Path $pgData 'server.log') `
    -RedirectStandardError (Join-Path $pgData 'server.err.log') -WindowStyle Hidden
  $ok = $false
  for ($i = 0; $i -lt 60; $i++) {
    if (netstat -an | Select-String ":$port\s.*LISTENING") { $ok = $true; break }
    Start-Sleep -Seconds 1
  }
  if (-not $ok) { throw "PostgreSQL 启动失败，见 pgdata\server.err.log" }
  $started = $true
}

$env:PGPASSWORD = $dbPass
$env:ARTEX_RESET_NEWPASS = $NewPassword
$sql = @"
\set ON_ERROR_STOP on
\getenv newpw ARTEX_RESET_NEWPASS
CREATE EXTENSION IF NOT EXISTS pgcrypto;
INSERT INTO settings(key, value)
VALUES ('auth.password_hash', crypt(:'newpw', gen_salt('bf', 10)))
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
"@
try {
  $sql | & (Join-Path $pgBin 'psql.exe') -h 127.0.0.1 -p $port -U $user -d $db -v ON_ERROR_STOP=1 -q
  if ($LASTEXITCODE -ne 0) { throw "写入失败（退出码 $LASTEXITCODE）" }
  Write-Host "密码已重置。用新密码登录即可，不需要重启 ARTEX。"
} finally {
  Remove-Item Env:ARTEX_RESET_NEWPASS -ErrorAction SilentlyContinue
  Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
  if ($started) { & (Join-Path $pgBin 'pg_ctl.exe') -D $pgData -m fast stop | Out-Null }
}
'''
    write_text(out / "重置密码.ps1", reset_ps1, bom=True)
    write_text(
        out / "重置密码.bat",
        "@echo off\r\nchcp 65001 >nul\r\n"
        "powershell -NoProfile -ExecutionPolicy Bypass -File \"%~dp0重置密码.ps1\"\r\n"
        "pause\r\n",
    )


    write_text(
        out / "启动.bat",
        "@echo off\r\nchcp 65001 >nul\r\n"
        "powershell -NoProfile -ExecutionPolicy Bypass -File \"%~dp0启动.ps1\" %*\r\n"
        "if errorlevel 1 pause\r\n",
    )
    write_text(
        out / "停止.bat",
        "@echo off\r\nchcp 65001 >nul\r\n"
        "powershell -NoProfile -ExecutionPolicy Bypass -File \"%~dp0停止.ps1\"\r\n"
        "pause\r\n",
    )
    write_text(
        out / "初始化数据库.bat",
        "@echo off\r\nchcp 65001 >nul\r\n"
        "powershell -NoProfile -ExecutionPolicy Bypass -File \"%~dp0初始化数据库.ps1\"\r\n"
        "pause\r\n",
    )

    full_guide = r"""ARTEX 干净交付包 · 安装与使用说明

============================================================
0. 这个包是什么
============================================================
- 一套完整的 ARTEX 平台：界面、Agent、工具链、知识库、PostgreSQL。
- 不带原机器的：任务、资产、漏洞、流量、凭据、LLM Key、登录密码、MCP 配置。
- 第一次启动时：新建空数据库 → 你设置登录密码 → 你添加自己的 LLM Key。

============================================================
1. 运行环境
============================================================
- Windows 10 / 11，64 位（x64）。
- 建议 8 GB 内存以上，至少 10 GB 空闲磁盘。
- 不需要安装 Python、Node、PostgreSQL，包里都带了。
- 建议解压到 D:\ARTEX 这类短路径。
  不要放在中文路径或带空格的目录（例如“桌面\新建文件夹”），
  否则个别工具会找不到路径。
- 不要在压缩包里直接双击运行，必须先完整解压。

============================================================
2. 安装前：退出杀毒软件
============================================================
- 包里有 fscan、mimikatz、winPEAS 等渗透工具，Defender/杀软可能直接删除。
- 安装和首次启动前，先退出杀软；装完后把下面三个目录加入排除：
    <包根>\ARTEX\data\tools
    <包根>\redteam\toolkit
    <包根>\toolchain
- 如果是公司电脑、杀软无法退出，找管理员加排除。
  否则会出现“工具莫名其妙消失”。

============================================================
3. 目录说明
============================================================
ARTEX\
  artex.exe          平台主程序（前端已内嵌）
  skills\            平台技能库（47 个技能）
  data\tools\        平台自带军火库（Windows 工具）
  start.bat          守护启动脚本
redteam\
  knowledge.db       知识库（约 433 条）
  pocs\              知识库 POC 附件
  patches\           知识库补丁/脚本
  skills\            知识库自带技能
  toolkit\           DSH 工具集（多数是 Linux 侧工具）
toolchain\
  bin\               nuclei、ffuf、subfinder、sqlmap 包装器
  python\sqlmap\     sqlmap 源码
  runtimes\python\   便携 Python 3.13（impacket/nxc/pypykatz/sqlmap 都用它）
  manifest.json      工具清单
pgsql\               PostgreSQL 便携版
初始化数据库.bat/.ps1
启动.bat/.ps1
停止.bat/.ps1
重置密码.bat/.ps1
安装说明.txt

刚解压时没有 pgdata、ARTEX\config.json、ARTEX\data\jwt.key，这是正常的；
第一次运行“初始化数据库.bat”后才会生成。

============================================================
4. 第一步：初始化数据库（只做一次）
============================================================
双击 初始化数据库.bat。

它会自动做这些事：
1) 在 pgdata\ 下新建一个空数据库集群；
2) 生成一个 24 位随机数据库密码（不需要你记）；
3) 启动 PostgreSQL，创建 artex 库，再停掉；
4) 把数据库密码、知识库路径、工具链路径写入 ARTEX\config.json。

正常结束会看到“初始化完成”。
耗时约 1-3 分钟。

如果失败：
- 端口 15433 被占用：关掉占用程序，或让管理员用 -PgPort 换端口。
- 报缺少 DLL：安装 Microsoft Visual C++ 2015-2022 Redistributable (x64)。
- 路径有中文/空格：换到 D:\ARTEX 再试。
- 权限不足：右键“以管理员身份运行”初始化数据库.bat。
- 详细日志：pgdata\server.log、pgdata\server.err.log。

============================================================
5. 第二步：启动
============================================================
双击 启动.bat。

它会自动做这些事：
1) 设置 DSH_HOME 和 PATH，让技能能找到 redteam\toolkit 和 toolchain 工具；
2) 把 postx-venv 指到包内便携 Python；
3) 重建 data\tools\impacket 目录联接；
4) 启动 PostgreSQL；
5) 启动 ARTEX；
6) 提示“已就绪: http://127.0.0.1:8787”。

首次启动可能需要 10-30 秒。
然后用浏览器打开：http://127.0.0.1:8787

如果打不开：
- 看 ARTEX\data\artex-err.log
- 看 pgdata\server.err.log
- 检查 8787 和 15433 端口是否被占用
- 不要直接双击 ARTEX\artex.exe；请走 启动.bat，
  它会设置环境变量和守护进程。

============================================================
6. 第三步：设置登录密码
============================================================
- 第一次打开会进入 /setup 页面。
- 用户名固定为 ARTEX，界面只让你设置密码。
- 密码至少 8 位；设置完成后自动登录。
- 没有默认密码。
- 如果直接进入登录页，说明数据库不是新库，或 config.json 不对。
- 忘记密码见第 12 节。

============================================================
7. 第四步：配置 LLM
============================================================
- 左侧：系统 → LLM。
- 添加一个 profile：
   名称：随便起
   协议：OpenAI / Anthropic / OpenAI Responses，按你的网关选择
   Base URL：你的模型网关地址
   Model：模型名
   API Key：你自己的 Key
- 保存后点“测试”或“设为默认”。
- 没有 LLM 配置时，任务无法规划/执行。
- 本包不包含任何 Key，也不包含原机器的 LLM 配置。

============================================================
8. 可选：MCP
============================================================
- 本包不包含 MCP 程序。
- 需要时：系统 → MCP → 添加 MCP，填命令/参数/环境变量或远程 URL。
- 不用的 MCP 不要启用，避免每次装配等超时。
- MCP 的 Node/Python/uv 依赖需要你自己安装。

============================================================
9. 知识库和技能
============================================================
- 知识库：系统 → 知识库，应能看到约 433 条。
- 如果看到 0 条或提示 knowledge_dir：
   检查 ARTEX\config.json 的 knowledge_dir 是否指向 <包根>\redteam；
   检查 redteam\knowledge.db 是否存在；
   确认是用 启动.bat 启动的，不是直接跑 artex.exe。
- 技能库：系统 → 技能库，应能看到 47 个技能。
- 技能里引用的 $DSH_HOME/redteam/toolkit 由 启动.ps1 设置，
  DSH_HOME=<包根>，所以请用 启动.bat。

============================================================
10. 工具链
============================================================
- toolchain\manifest.json 是工具清单。
- toolchain\bin 已加入 PATH：nuclei、ffuf、subfinder、sqlmap 等。
- toolchain\runtimes\python 是便携 Python 3.13；
  impacket / nxc / pypykatz / sqlmap 都用它，目标机不需要系统 Python。
- redteam\toolkit 里多数是 Linux 侧工具（frp、fscan、gogo、dnsx、httpx、
  katana、naabu、chisel、suo5 等），用于上传到 VPS/目标；
  Windows 本机工具在 ARTEX\data\tools 和 toolchain\bin。
- 已排除 redteam\toolkit\vps（SSH 私钥）、日志、临时脚本、.git、重复 zip。
- 缺失工具（需要可自行补）：
  hashcat、john、Certipy、Rubeus、SharpHound、Kerbrute、Responder、
  Coercer、masscan、gowitness、ysoserial、JNDIExploit、phpggc、Donut。
- 工具被杀软删了：加排除后从原包重新解压对应目录。

============================================================
11. 停止、重启、备份
============================================================
- 停止：双击 停止.bat（先停 ARTEX，再停 PostgreSQL）。
- 重启：停止.bat → 启动.bat。
- 备份（先停服务）：
    ARTEX\config.json
    ARTEX\data\（至少 jwt.key、tasks、traffic、sessions）
    pgdata\（数据库）
    redteam\（知识库）
- 换机器：整个目录复制过去，改 config.json 的 knowledge_dir、
  toolchain_dir、callback_addr；或者重新初始化数据库（得到空库）。

============================================================
12. 忘记密码 / 重置密码
============================================================
- 方法一（保留数据）：
   双击 重置密码.bat，按提示输入新密码。
   它会读取 ARTEX\config.json 的数据库连接，启动 PostgreSQL，
   在库里生成 bcrypt 哈希并写回 settings.auth.password_hash，然后停库。
   重置后不需要重启 ARTEX，直接用新密码登录。
- 方法二（放弃数据）：
   停止服务，删除 pgdata\ 和 ARTEX\config.json，
   重新运行 初始化数据库.bat，再打开 /setup 设置新密码。
   注意：方法二会清空任务、资产、漏洞、凭据等数据库数据；
   知识库在 redteam\ 里，不受影响。

============================================================
13. 远程访问与安全
============================================================
- 默认只监听 127.0.0.1:8787，只有本机能访问。
- 需要别人访问时：用 Nginx/Caddy 反代 + HTTPS，
  不要直接把 8787 暴露到公网。
- 不要把 PostgreSQL 15433、流量代理 8788 暴露到公网。
- 首次登录后尽快改强密码；LLM Key 不要写进公开文档。
- 包里有渗透工具，仅在授权范围内使用。

============================================================
14. 常见问题
============================================================
Q: 启动后浏览器打不开？
A: 看 ARTEX\data\artex-err.log；确认 8787 在监听；
   用 启动.bat，不要直接跑 artex.exe。

Q: 初始化数据库失败？
A: 见第 4 节。最常见是 VC++ 运行库、路径带中文/空格、15433 被占用。

Q: 知识库是空的？
A: 检查 config.json 的 knowledge_dir、redteam\knowledge.db 是否存在、
   是否用 启动.bat 启动。

Q: 工具提示 not found？
A: 用 启动.bat；检查 DSH_HOME 和 PATH；
   Linux 工具不能在 Windows 本机直接运行。

Q: MCP 连不上？
A: 本包不带 MCP；检查命令/路径/URL；不用的先禁用。

Q: 登录页没有设置密码的选项？
A: 数据库已初始化过；用原密码登录，或按第 12 节重置。

Q: 想换端口？
A: 默认 PostgreSQL 15433、ARTEX 8787。
   换端口需要同时改 config.json、初始化脚本和启动脚本，
   建议在干净环境里用默认端口。

============================================================
15. 首次使用检查清单
============================================================
[ ] 已退出杀软，并给三个工具目录加排除
[ ] 初始化数据库成功
[ ] 启动.bat 提示“已就绪”
[ ] /setup 设置密码并登录
[ ] LLM 页添加并测试通过
[ ] 知识库能看到约 433 条
[ ] 技能库能看到 47 个
[ ] 命令行能调用 nuclei / sqlmap
[ ] 建一个测试任务能跑

============================================================
16. 说明
============================================================
- 这是“干净包”，不是原机器的完整克隆：
  没有原任务、原资产、原漏洞、原凭据，也没有原 LLM Key 和登录密码。
- 知识库内容随包带上，如需清空或脱敏，请自行处理 redteam\knowledge.db。
- 如果你需要“原机器一模一样”的副本，那是另一种包（clone 模式），
  会包含原数据库和全部敏感数据，不要混用。
"""

    minimal_guide = r"""ARTEX 精简包 · 安装与使用说明
（不含军火库、知识库、工具链）

============================================================
0. 这个包是什么
============================================================
- 一套可运行的 ARTEX 平台：界面、Agent、技能库、PostgreSQL。
- 不含：
    ARTEX\data\tools\   平台军火库
    redteam\            知识库、POC、toolkit
    toolchain\          额外工具和便携 Python
- 不含原机器的任务、资产、漏洞、流量、凭据、LLM Key、登录密码、MCP 配置。
- 第一次启动时：新建空数据库 → 你设置登录密码 → 你添加自己的 LLM Key。
- 工具和知识库需要你自己补；补法见第 6 节。

============================================================
1. 运行环境
============================================================
- Windows 10 / 11，64 位（x64）。
- 建议 4 GB 内存以上，至少 2 GB 空闲磁盘。
- 不需要安装 Python、Node、PostgreSQL，包里带了 PostgreSQL。
- 解压到 D:\ARTEX 这类短路径，不要用中文路径或带空格的目录。
- 先在压缩工具里完整解压，不要在压缩包里直接运行。

============================================================
2. 安装前：退出杀毒软件
============================================================
- 本包本身不含攻击工具；但后续你自己补的工具可能被杀软删除。
- 建议先把 <包根>\ARTEX\data\tools 加入排除（如果以后补工具）。
- 公司电脑无法退出杀软时，找管理员加排除。

============================================================
3. 第一步：初始化数据库（只做一次）
============================================================
双击 初始化数据库.bat。
它会：
1) 在 pgdata\ 下新建空数据库集群；
2) 生成随机数据库密码；
3) 创建 artex 库；
4) 写入 ARTEX\config.json（knowledge_dir 和 toolchain_dir 为空）。
正常结束会看到“初始化完成”，耗时 1-3 分钟。

失败时：
- 端口 15433 被占用：关掉占用程序。
- 缺 DLL：安装 Microsoft Visual C++ 2015-2022 Redistributable (x64)。
- 路径有中文/空格：换到 D:\ARTEX。
- 权限不足：以管理员身份运行。
- 日志：pgdata\server.log、pgdata\server.err.log。

============================================================
4. 第二步：启动
============================================================
双击 启动.bat。
它会启动 PostgreSQL 和 ARTEX，并提示：
    已就绪: http://127.0.0.1:8787

浏览器打开这个地址。
打不开时看：
- ARTEX\data\artex-err.log
- pgdata\server.err.log
- 8787 / 15433 是否被占用
不要直接双击 ARTEX\artex.exe，请走 启动.bat。

============================================================
5. 第三步：设置密码和 LLM
============================================================
- 第一次打开进入 /setup，用户名固定 ARTEX，设置至少 8 位密码。
- 登录后：系统 → LLM，添加你自己的模型、Base URL、API Key。
- 没有 LLM 配置时，任务无法规划/执行。
- MCP 默认没有，需要时在 MCP 页自己加。

============================================================
6. 以后补工具和知识库
============================================================
工具：
- 把工具放到 ARTEX\data\tools\，或新建 toolchain\bin\ 并把该目录加入 PATH。
- 补完后重启 ARTEX。
知识库：
- 需要 DSH 的 redteam 目录（knowledge.db + pocs）。
- 把整个 redteam 目录放到 <包根>\redteam\；
- 编辑 ARTEX\config.json，把 knowledge_dir 改成 <包根>\redteam；
- 重启 ARTEX，知识库页应能看到条目。
- 也可以用 启动.ps1 启动，它会自动设置 ARTEX_KB_DIR。

============================================================
7. 停止、备份、重置密码
============================================================
- 停止：双击 停止.bat。
- 备份（先停服务）：ARTEX\config.json、pgdata\、ARTEX\data\。
- 忘记密码：双击 重置密码.bat，按提示输入新密码。
- 放弃数据：删除 pgdata\ 和 ARTEX\config.json，重新初始化。

============================================================
8. 安全与常见问题
============================================================
- 默认只监听 127.0.0.1:8787；需要远程访问时用 Nginx/Caddy + HTTPS，
  不要把 8787/15433 直接暴露到公网。
- 打不开网页：看 ARTEX\data\artex-err.log、pgdata\server.err.log。
- 知识库为空：本包默认没有知识库；按第 6 节补。
- 工具 not found：本包默认没有工具；按第 6 节补。
- 登录页没有设置密码：数据库已初始化过，用原密码登录或按第 7 节重置。

============================================================
9. 首次使用检查清单
============================================================
[ ] 初始化数据库成功
[ ] 启动.bat 提示“已就绪”
[ ] /setup 设置密码并登录
[ ] LLM 页添加并测试通过
[ ] 需要工具/知识库时，按第 6 节补
"""

    guide = full_guide if (with_arsenal and with_kb and with_toolchain) else minimal_guide
    write_text(out / "安装说明.txt", guide, bom=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True, help="输出目录")
    ap.add_argument("--skip-pgsql", action="store_true", help="跳过 pgsql（快速看结构）")
    ap.add_argument("--no-toolkit", action="store_true", help="不带 redteam/toolkit")
    ap.add_argument("--no-arsenal", action="store_true", help="不带 ARTEX/data/tools 军火库")
    ap.add_argument("--no-kb", action="store_true", help="不带 redteam 知识库/附件/技能")
    ap.add_argument("--no-toolchain", action="store_true", help="不带 toolchain 和便携 Python")
    ap.add_argument("--minimal", action="store_true", help="等价于 --no-arsenal --no-kb --no-toolchain")
    args = ap.parse_args()

    with_arsenal = not (args.no_arsenal or args.minimal)
    with_kb = not (args.no_kb or args.minimal)
    with_toolchain = not (args.no_toolchain or args.minimal)

    out = Path(args.out).resolve()
    if out.exists():
        log(f"输出目录已存在，先清空: {out}")
        force_rmtree(out)
    out.mkdir(parents=True)

    t0 = time.time()
    build_artex(out, with_tools=with_arsenal)
    build_pgsql(out, not args.skip_pgsql)
    if with_kb:
        build_kb(out, not args.no_toolkit)
    else:
        log("跳过 redteam 知识库（--no-kb/--minimal）")
    entries: list[dict] = []
    missing: list[str] = []
    if with_toolchain:
        build_python_runtime(out)
        entries, missing = build_toolchain(out)
    else:
        log("跳过 toolchain / 便携 Python（--no-toolchain/--minimal）")
    write_runtime_scripts(out, with_arsenal=with_arsenal, with_kb=with_kb, with_toolchain=with_toolchain)

    report = {
        "built_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "source": str(SRC_ARTEX),
        "size_bytes": dir_size(out),
        "size_human": f"{dir_size(out) / (1024 ** 3):.2f} GiB",
        "tool_entries": len(entries),
        "missing_tools": missing,
        "suggested_missing": [n for n in MISSING_HINTS if n not in {e["name"] for e in entries}]
        if with_toolchain
        else [],
        "excluded": [
            "pgdata（目标机 initdb 新建空库）",
            "data/tasks, data/traffic*, data/sessions, data/transcripts, data/drafts, data/archives, data/tunnels",
            "data/jwt.key, data/browser-mcp-proxy.json, data/*.log",
            "LLM profiles / 登录密码 / MCP 配置",
            "redteam/sessions.json, settings.json, mcp-servers.json, engagements, runs, out",
            "redteam/toolkit/vps（SSH 私钥）, runs, 日志, 临时脚本, 重复 zip",
        ],
    }
    if not with_arsenal:
        report["excluded"].append("ARTEX/data/tools（--no-arsenal/--minimal）")
    if not with_kb:
        report["excluded"].append("redteam（--no-kb/--minimal）")
    if not with_toolchain:
        report["excluded"].append("toolchain 与便携 Python（--no-toolchain/--minimal）")
    write_json(out / "package-report.json", report)
    log(f"完成：{out}")
    log(f"体积：{report['size_human']}；缺失工具：{', '.join(missing) or '无'}")
    log(f"耗时：{time.time() - t0:.1f}s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
