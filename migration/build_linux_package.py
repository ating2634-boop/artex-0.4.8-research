#!/usr/bin/env python3
"""构建 ARTEX Linux 完全版（amd64，Debian/Ubuntu 优先）。

包含：
  - Linux amd64 主程序（已内嵌前端）
  - skills
  - redteam 知识库 + pocs + patches + skills + toolkit（Linux/Windows 目标工具）
  - toolchain：Linux nuclei/ffuf/subfinder + sqlmap
  - data/tools：Linux 工具 + Windows 目标侧工具
  - install.sh / start.sh / stop.sh / README-LINUX.txt
  - artex-source.zip（AGPL 源码）

不包含：
  - data/tasks、traffic、sessions、jwt.key、config.json
  - 私有 vps 私钥、日志、临时脚本
  - PostgreSQL 二进制（install.sh 用系统 PostgreSQL）

用法：
  python build_linux_package.py --out D:\\ARTEX-Linux-Full --tar D:\\ARTEX-Linux-Full.tar.gz
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sqlite3
import tarfile
import time
from pathlib import Path

SRC_ARTEX = Path(r"D:\ARTEX")
SRC_KB = Path(r"C:\Users\Ql\.dsh\redteam")
SRC_LINUX = Path(r"D:\ARTEX-Linux-Build")
SRC_WINTOOLS = SRC_ARTEX / "data" / "tools"
SRC_SOURCE_ZIP = Path(r"D:\ARTEX-Source.zip")

TOOLKIT_EXCLUDE_NAMES = {
    "vps", "runs", "__pycache__", ".git",
    "Behinder",                 # 与 Behinder_v4.1 重复
    "Behinder_v4.1.t00ls.zip",
    "jdk11",                    # 这是 Windows JDK；Linux 用系统 default-jre
    "thb_inlog.txt",
    "jumper.log", "jumper.js", "hid.vbs", "hidjumper.vbs",
    "dga_jumper.py", "dga_jumper.xml", "dga_jumper_nocmd.xml",
    "p78.out", "p78_client.py", "p79.out", "p79.py", "result.txt",
    "run_jumper.cmd", "s5loop.cmd",
    "suo5_run_176.bat", "suo5_keepalive.cmd", "suo5_sched.out",
    "suo5_1082.log", "suo5_1086_wd.log", "suo5_direct_new.log",
    "suo5_direct_new.log.err", "zz_suo5_1084.log", "zz_suo5_1084.log.err",
}
TOOLKIT_EXCLUDE_SUFFIX = (".log", ".out", ".tmp", ".zip", ".pyc", ".orig", ".bak")


def log(msg: str) -> None:
    print(f"[*] {msg}", flush=True)


def sha256_file(p: Path) -> str:
    try:
        if not p.is_file() or p.stat().st_size > 512 * 1024 * 1024:
            return ""
        h = hashlib.sha256()
        with p.open("rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        return h.hexdigest()
    except OSError:
        return ""


def copy_file(src: Path, dst: Path, mode: int = 0o644) -> None:
    if not src.exists():
        raise FileNotFoundError(src)
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(src, dst)
    os.chmod(dst, mode)


def copy_tree(src: Path, dst: Path, ignore=None) -> None:
    if not src.exists():
        log(f"跳过不存在的目录: {src}")
        return
    shutil.copytree(src, dst, dirs_exist_ok=True, ignore=ignore, symlinks=False)


def ignore_toolkit(dir_path: str, names: list[str]) -> set[str]:
    at_root = Path(dir_path).resolve() == (SRC_KB / "toolkit").resolve()
    out: set[str] = set()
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


def ignore_patches(_dir: str, names: list[str]) -> set[str]:
    return {
        n for n in names
        if n.endswith((".", " ")) or n.startswith("backup-") or n.startswith("before-restore-")
    }


def snapshot_kb(src_db: Path, dst_db: Path) -> None:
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


def write_text(path: Path, text: str, mode: int = 0o644) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8", newline="\n")
    os.chmod(path, mode)


def write_json(path: Path, data, mode: int = 0o644) -> None:
    write_text(path, json.dumps(data, ensure_ascii=False, indent=2) + "\n", mode=mode)


def build_tree(out: Path) -> None:
    log("复制主程序、skills")
    copy_file(SRC_LINUX / "artex", out / "artex", 0o755)
    copy_tree(SRC_ARTEX / "skills", out / "skills")
    copy_file(SRC_ARTEX / "LICENSE", out / "LICENSE")
    copy_file(SRC_ARTEX / "VERSION", out / "VERSION")
    copy_file(SRC_ARTEX / "config.example.json", out / "config.example.json")
    copy_tree(SRC_ARTEX / "packaging", out / "packaging")
    if SRC_SOURCE_ZIP.exists():
        copy_file(SRC_SOURCE_ZIP, out / "artex-source.zip")

    log("复制知识库（一致性快照）与附件")
    kb = out / "redteam"
    kb.mkdir(parents=True, exist_ok=True)
    snapshot_kb(SRC_KB / "knowledge.db", kb / "knowledge.db")
    for name in ("pocs", "skills"):
        copy_tree(SRC_KB / name, kb / name)
    copy_tree(SRC_KB / "patches", kb / "patches", ignore=ignore_patches)
    log("复制 redteam/toolkit（排除私钥/日志/重复文件）")
    copy_tree(SRC_KB / "toolkit", kb / "toolkit", ignore=ignore_toolkit)

    log("组装 Linux toolchain")
    tc = out / "toolchain"
    (tc / "bin").mkdir(parents=True, exist_ok=True)
    (tc / "python").mkdir(parents=True, exist_ok=True)
    for name in ("nuclei", "ffuf", "subfinder"):
        copy_file(SRC_LINUX / "toolchain" / "bin" / name, tc / "bin" / name, 0o755)
    copy_tree(SRC_LINUX / "toolchain" / "python" / "sqlmap", tc / "python" / "sqlmap")
    write_text(
        tc / "bin" / "sqlmap",
        '#!/bin/sh\n'
        'ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)\n'
        'exec "$ROOT/data/tools/postx-venv/bin/python" "$ROOT/toolchain/python/sqlmap/sqlmap.py" "$@"\n',
        0o755,
    )

    log("组装 data/tools（Linux 工具 + Windows 目标工具）")
    dt = out / "data" / "tools"
    dt.mkdir(parents=True, exist_ok=True)
    linux_tools = [
        ("fscan/fscan", "fscan"),
        ("gogo/gogo", "gogo"),
        ("dnsx/dnsx", "dnsx"),
        ("httpx/httpx", "httpx"),
        ("katana/katana", "katana"),
        ("naabu/naabu", "naabu"),
        ("chisel/chisel", "chisel"),
        ("suo5/suo5-linux-amd64", "suo5"),
        ("frp/frpc", "frpc"),
        ("frp/frps", "frps"),
    ]
    for rel, name in linux_tools:
        src = SRC_KB / "toolkit" / rel
        if src.exists():
            copy_file(src, dt / name, 0o755)
        else:
            log(f"缺少 Linux 工具: {src}")
    copy_file(tc / "bin" / "subfinder", dt / "subfinder", 0o755)

    # data/tools 里给平台用的轻量包装器，指向 toolchain。
    for name in ("nuclei", "ffuf"):
        write_text(
            dt / name,
            '#!/bin/sh\n'
            'exec "$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)/toolchain/bin/'
            + name + '" "$@"\n',
            0o755,
        )

    copy_tree(SRC_WINTOOLS / "peass", dt / "peass")
    for name in ("mimikatz.exe", "laZagne.exe"):
        src = SRC_WINTOOLS / name
        if src.exists():
            copy_file(src, dt / name, 0o755)
    # Windows 目标侧常用工具（不要求 Linux 本机能执行）
    for rel, name in (
        ("fscan.exe", "fscan.exe"),
        ("gogo.exe", "gogo.exe"),
        ("suo5-windows-amd64.exe", "suo5.exe"),
    ):
        src = SRC_KB / "toolkit" / rel
        if src.exists():
            copy_file(src, dt / name, 0o755)

    write_text(
        out / "requirements.txt",
        "impacket\npypykatz\nnetexec\ncertipy-ad\n",
        0o644,
    )


def build_manifest(out: Path) -> dict:
    tc = out / "toolchain"
    entries = []

    def add(name, phase, rel, platform, agents, status="available"):
        p = out / rel
        if status == "available":
            final_status = "available" if p.exists() else "missing"
        else:
            final_status = status
        entries.append(
            {
                "name": name,
                "phase": phase,
                "platform": platform,
                "path": rel,
                "sha256": sha256_file(p),
                "agents": agents,
                "status": final_status,
            }
        )

    add("nuclei", "vuln-scan", "toolchain/bin/nuclei", "linux/amd64", ["worker", "pentest", "exploit"])
    add("ffuf", "recon", "toolchain/bin/ffuf", "linux/amd64", ["worker", "pentest"])
    add("subfinder", "recon", "toolchain/bin/subfinder", "linux/amd64", ["worker", "pentest"])
    add("sqlmap", "web-exploit", "toolchain/python/sqlmap/sqlmap.py", "linux/amd64", ["worker", "pentest", "exploit"])
    add("fscan", "recon", "redteam/toolkit/fscan", "linux/amd64", ["worker", "pentest"])
    add("gogo", "recon", "redteam/toolkit/gogo", "linux/amd64", ["worker", "pentest"])
    add("dnsx", "recon", "redteam/toolkit/dnsx", "linux/amd64", ["worker", "pentest"])
    add("httpx", "recon", "redteam/toolkit/httpx", "linux/amd64", ["worker", "pentest"])
    add("katana", "recon", "redteam/toolkit/katana", "linux/amd64", ["worker", "pentest"])
    add("naabu", "recon", "redteam/toolkit/naabu", "linux/amd64", ["worker", "pentest"])
    add("frp", "tunnel", "redteam/toolkit/frp", "linux/amd64", ["worker", "exploit"])
    add("chisel", "tunnel", "redteam/toolkit/chisel", "linux/amd64", ["worker", "exploit"])
    add("suo5", "tunnel", "redteam/toolkit/suo5", "linux/amd64", ["worker", "exploit"])
    add("godzilla", "webshell", "redteam/toolkit/godzilla.jar", "linux/amd64", ["worker", "exploit"])
    add("behinder", "webshell", "redteam/toolkit/Behinder_v4.1/Behinder.jar", "linux/amd64", ["worker", "exploit"])
    add("mimikatz", "credential", "data/tools/mimikatz.exe", "windows/amd64", ["worker", "exploit"])
    add("lazagne", "credential", "data/tools/laZagne.exe", "windows/amd64", ["worker", "exploit"])
    add("peass", "post-exploit", "data/tools/peass", "multi", ["worker", "exploit"])
    add("python-venv", "runtime", "data/tools/postx-venv", "linux/amd64", ["worker", "pentest", "exploit"], "install-time")

    suggested = [
        "ligolo", "masscan", "gowitness", "hashcat", "john",
        "ysoserial", "jndi", "phpggc", "donut", "rubeus", "sharphound",
    ]
    manifest = {"schema": 1, "tools": entries, "suggested_missing": suggested}
    write_json(tc / "manifest.json", manifest)
    return manifest


INSTALL_SH = r'''#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "$(id -u)" -ne 0 ]; then
  echo "请用 root 或 sudo 运行：sudo ./install.sh"
  exit 1
fi

echo "[1/6] 安装系统依赖"
if command -v apt-get >/dev/null 2>&1; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y postgresql postgresql-contrib python3 python3-venv python3-pip \
    default-jre-headless curl unzip ca-certificates nmap jq
elif command -v dnf >/dev/null 2>&1; then
  dnf install -y postgresql-server postgresql python3 python3-pip \
    java-17-openjdk-headless curl unzip ca-certificates nmap jq
  postgresql-setup --initdb >/dev/null 2>&1 || true
else
  echo "只支持 Debian/Ubuntu（apt）或 RHEL 系（dnf）；请手动安装 PostgreSQL/Python。"
  exit 1
fi

echo "[2/6] 启动 PostgreSQL"
if command -v systemctl >/dev/null 2>&1; then
  systemctl enable --now postgresql
fi
for i in $(seq 1 30); do
  if pg_isready -h 127.0.0.1 -p 5432 >/dev/null 2>&1; then break; fi
  sleep 1
done
if ! pg_isready -h 127.0.0.1 -p 5432 >/dev/null 2>&1; then
  echo "PostgreSQL 未在 127.0.0.1:5432 启动，请检查 systemctl status postgresql"
  exit 1
fi

echo "[3/6] 创建数据库和账号"
DB_PASS="$(head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"
if command -v runuser >/dev/null 2>&1; then
  PG_RUN=(runuser -u postgres --)
else
  PG_RUN=(sudo -u postgres)
fi
"${PG_RUN[@]}" psql -v ON_ERROR_STOP=1 -c \
  "DO \$\$ BEGIN IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname='artex') THEN CREATE ROLE artex LOGIN PASSWORD '${DB_PASS}'; ELSE ALTER ROLE artex WITH LOGIN PASSWORD '${DB_PASS}'; END IF; END \$\$;"
if ! "${PG_RUN[@]}" psql -tAc "SELECT 1 FROM pg_database WHERE datname='artex'" | grep -q 1; then
  "${PG_RUN[@]}" createdb -O artex artex
fi
if ! PGPASSWORD="$DB_PASS" psql -h 127.0.0.1 -p 5432 -U artex -d artex -c 'select 1' >/dev/null 2>&1; then
  echo "警告：TCP 密码认证失败。请检查 PostgreSQL 的 pg_hba.conf 是否允许 127.0.0.1 scram-sha-256。"
fi

if ! id -u artex >/dev/null 2>&1; then
  useradd -r -M -s /bin/false -d "$DIR" artex
fi

echo "[4/6] 创建 Python venv 并安装 impacket / pypykatz / netexec / certipy"
python3 -m venv "$DIR/data/tools/postx-venv"
"$DIR/data/tools/postx-venv/bin/pip" install --upgrade pip wheel
"$DIR/data/tools/postx-venv/bin/pip" install -r "$DIR/requirements.txt" || \
  echo "警告：pip 安装失败，请检查网络后重跑：$DIR/data/tools/postx-venv/bin/pip install -r $DIR/requirements.txt"
ln -sfn "$DIR/data/tools/postx-venv/bin" "$DIR/data/tools/impacket"

echo "[5/6] 写 config.json"
cat > "$DIR/config.json" <<EOF
{
  "database": {
    "host": "127.0.0.1",
    "port": 5432,
    "user": "artex",
    "password": "${DB_PASS}",
    "dbname": "artex",
    "sslmode": "disable"
  },
  "knowledge_dir": "$DIR/redteam",
  "toolchain_dir": "$DIR/toolchain",
  "tunnel_port_range": "24000-25000",
  "task_proxy_port_range": "25100-25199",
  "callback_addr": ""
}
EOF
chmod 600 "$DIR/config.json"

if [ ! -f /etc/artex.env ]; then
  cat > /etc/artex.env <<'EOF'
# 反弹 shell / 隧道回连平台用。填公网 IP 或域名：
# ARTEX_CALLBACK_ADDR=1.2.3.4
EOF
  chmod 600 /etc/artex.env
fi

echo "[6/6] 安装 systemd 服务并启动"
chmod +x "$DIR/artex" "$DIR/start.sh" "$DIR/stop.sh"
find "$DIR/toolchain/bin" "$DIR/data/tools" -type f -exec chmod +x {} \; 2>/dev/null || true
chown -R artex:artex "$DIR"

if command -v systemctl >/dev/null 2>&1; then
  cat > /etc/systemd/system/artex.service <<EOF
[Unit]
Description=ARTEX agentic pentest platform
After=network-online.target postgresql.service
Wants=network-online.target postgresql.service

[Service]
User=artex
WorkingDirectory=$DIR
Environment="DSH_HOME=$DIR"
Environment="ARTEX_KB_DIR=$DIR/redteam"
Environment="ARTEX_HOME=$DIR"
Environment="PATH=$DIR/toolchain/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
EnvironmentFile=-/etc/artex.env
ExecStart=$DIR/artex -addr 127.0.0.1:8787 -proxy 127.0.0.1:8788
Restart=on-failure
RestartSec=5s
LimitNOFILE=65535
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now artex
  echo ""
  echo "安装完成。"
  echo "打开：http://127.0.0.1:8787"
  echo "第一次打开会进入 /setup，设置登录密码；然后到 LLM 页添加你自己的 Key。"
  echo "日志：journalctl -u artex -f"
  echo "停止：systemctl stop artex"
else
  echo ""
  echo "没有 systemd，安装完成。"
  echo "前台启动：$DIR/start.sh"
  echo "打开：http://127.0.0.1:8787"
fi
'''

START_SH = r'''#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export DSH_HOME="$DIR"
export ARTEX_KB_DIR="$DIR/redteam"
export ARTEX_HOME="$DIR"
export PATH="$DIR/toolchain/bin:$PATH"
if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files artex.service >/dev/null 2>&1; then
  exec systemctl start artex
fi
exec "$DIR/artex" -addr "${ARTEX_ADDR:-127.0.0.1:8787}" -proxy "${ARTEX_PROXY:-127.0.0.1:8788}"
'''

STOP_SH = r'''#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files artex.service >/dev/null 2>&1; then
  exec systemctl stop artex
fi
pkill -f "$DIR/artex" || true
'''

README = r'''ARTEX Linux 完全版 · 安装与使用说明

============================================================
1. 适用环境
============================================================
- Debian 12 / Ubuntu 22.04 / 24.04，amd64。
- 建议 4 核 8 GB 内存、20 GB 空闲磁盘。
- 需要 root 或 sudo。
- 安装时需要联网（apt 安装 PostgreSQL/Python/nmap，pip 安装 Python 工具）。
- 不建议放在中文路径或带空格的目录；推荐 /opt/artex。

============================================================
2. 包含什么
============================================================
artex                   Linux amd64 主程序（前端已内嵌）
skills/                 47 个平台技能
redteam/                知识库 433 条 + pocs + patches + skills + toolkit
toolchain/              Linux nuclei / ffuf / subfinder / sqlmap
data/tools/             Linux 工具 + Windows 目标侧工具
install.sh              一键安装（PostgreSQL、venv、systemd）
start.sh / stop.sh      手动启停
README-LINUX.txt        本说明
artex-source.zip        AGPL 源码

不包含：
- data/tasks、traffic、sessions、jwt.key、config.json
- 私有 vps 私钥、日志、临时脚本
- PostgreSQL 二进制（使用系统 PostgreSQL）

============================================================
3. 安装
============================================================
tar xzf ARTEX-Linux-Full.tar.gz
cd ARTEX-Linux
sudo ./install.sh

install.sh 会：
1) apt/dnf 安装 PostgreSQL、Python3、venv、pip、nmap、Java（default-jre-headless）；
2) 启动 PostgreSQL，创建 artex 角色和 artex 数据库（随机密码）；
3) 创建 data/tools/postx-venv，安装 impacket / pypykatz / netexec / certipy-ad；
4) 创建 data/tools/impacket -> postx-venv/bin 软链接；
5) 写 config.json（数据库密码、知识库、工具链路径）；
6) 安装 systemd 服务 artex，并启动。

如果只想手动启动、不装 systemd：
  sudo ./start.sh
停止：
  sudo systemctl stop artex   或   sudo ./stop.sh

============================================================
4. 第一次使用
============================================================
1) 浏览器打开 http://127.0.0.1:8787
2) 进入 /setup，用户名固定 ARTEX，设置至少 8 位密码
3) 登录后：系统 → LLM，添加你自己的模型、Base URL、API Key
4) 可选：系统 → MCP，添加你自己的 MCP
5) 知识库页应能看到约 433 条；技能库约 47 个

============================================================
5. 工具说明
============================================================
- toolchain/bin：nuclei、ffuf、subfinder、sqlmap（Linux）
- data/tools：fscan、gogo、dnsx、httpx、katana、naabu、chisel、suo5、frp 等 Linux 工具
- data/tools 里还有 mimikatz.exe、laZagne.exe、winPEAS、fscan.exe、gogo.exe，
  这些是给 Windows 目标上传用的，不在 Linux 本机执行
- Python 工具在 data/tools/postx-venv，由 install.sh 创建
- 冰蝎/哥斯拉的 jar 使用系统 Java（install.sh 会装 default-jre-headless）；
  redteam/toolkit/jdk11 是 Windows JDK，Linux 包已排除
- nuclei 模板建议首次运行：
    ./toolchain/bin/nuclei -update-templates
- 缺少的工具（可自行补）：
    ligolo、masscan、gowitness、hashcat、john、ysoserial、JNDIExploit、phpggc、Donut

============================================================
6. 网络与回连地址
============================================================
- 默认只监听 127.0.0.1:8787（界面）和 127.0.0.1:8788（流量代理）。
- 需要远程访问：用 Nginx/Caddy 反代 + HTTPS，只暴露 443。
- 不要把 PostgreSQL 5432、8788 暴露到公网。
- 反弹 shell / 隧道回连地址：
    sudo nano /etc/artex.env
    ARTEX_CALLBACK_ADDR=你的公网IP
  然后 sudo systemctl restart artex
- 隧道端口池默认 24000-25000，任务代理 25100-25199，按需放行。

============================================================
7. 常用命令
============================================================
查看状态：systemctl status artex
查看日志：journalctl -u artex -f
重启：    sudo systemctl restart artex
停止：    sudo systemctl stop artex
启动：    sudo systemctl start artex
自检：    cd /opt/artex && ./artex doctor

============================================================
8. 常见问题
============================================================
Q: 打不开网页？
A: systemctl status artex；journalctl -u artex -n 100；
   看 data/artex-err.log；确认 8787 在监听。

Q: 数据库认证失败？
A: 检查 PostgreSQL pg_hba.conf 是否允许 127.0.0.1 scram-sha-256；
   重新执行 sudo ./install.sh 会重置 artex 角色密码并更新 config.json。

Q: pip 安装失败？
A: 检查网络/DNS；手动重跑：
   sudo /opt/artex/data/tools/postx-venv/bin/pip install -r /opt/artex/requirements.txt

Q: 知识库为空？
A: 确认 config.json 的 knowledge_dir 指向 /opt/artex/redteam，
   且 redteam/knowledge.db 存在。

Q: 工具 not found？
A: 确认用 systemd 启动（PATH 里有 toolchain/bin），
   或手动 export PATH=/opt/artex/toolchain/bin:$PATH；
   Linux 本机不能执行 Windows 的 .exe 目标工具。

Q: 想换端口？
A: 改 systemd 的 ExecStart 和 config.json；或者用反向代理。

============================================================
9. 安全
============================================================
- 首次登录后尽快改强密码。
- 不要把 8787/5432/8788 直接暴露到公网。
- 包内有攻击工具，仅在授权范围内使用。
- 定期备份：config.json、data/、PostgreSQL 数据库、redteam/。

============================================================
10. 许可证
============================================================
AGPL-3.0。源码在 artex-source.zip，构建方法见其中的 SOURCE-README.txt。
修改后通过网络提供服务或再分发时，需要按 AGPL 提供对应源码。
'''


def build_scripts(out: Path) -> None:
    log("生成 install.sh / start.sh / stop.sh / README")
    write_text(out / "install.sh", INSTALL_SH, 0o755)
    write_text(out / "start.sh", START_SH, 0o755)
    write_text(out / "stop.sh", STOP_SH, 0o755)
    write_text(out / "README-LINUX.txt", README, 0o644)


def make_tar(out: Path, tar_path: Path) -> None:
    log(f"打包 tar.gz: {tar_path}")
    if tar_path.exists():
        tar_path.unlink()
    root_name = "ARTEX-Linux"
    exec_names = {"artex", "install.sh", "start.sh", "stop.sh"}
    exec_dirs = ("toolchain/bin", "data/tools", "redteam/toolkit")

    def filter_ti(ti: tarfile.TarInfo) -> tarfile.TarInfo | None:
        rel = ti.name.split("/", 1)[1] if "/" in ti.name else ""
        if ti.isdir():
            ti.mode = 0o755
        elif ti.isfile():
            base = os.path.basename(rel)
            if rel in exec_names or base in exec_names:
                ti.mode = 0o755
            elif any(rel.startswith(d + "/") for d in exec_dirs):
                # 工具目录里的文件默认给可执行位；jar/文本多一个 x 位无副作用。
                ti.mode = 0o755
            else:
                ti.mode = 0o644
        ti.uid = ti.gid = 0
        ti.uname = ti.gname = "root"
        return ti

    with tarfile.open(tar_path, "w:gz", compresslevel=6) as tar:
        for p in sorted(out.rglob("*")):
            if not p.is_file():
                continue
            arc = Path(root_name) / p.relative_to(out)
            tar.add(p, arcname=str(arc), filter=filter_ti, recursive=False)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=r"D:\ARTEX-Linux-Full")
    ap.add_argument("--tar", default=r"D:\ARTEX-Linux-Full.tar.gz")
    args = ap.parse_args()

    out = Path(args.out).resolve()
    tar_path = Path(args.tar).resolve()
    if out.exists():
        log(f"清空输出目录: {out}")
        shutil.rmtree(out, onerror=lambda f, p, e: (os.chmod(p, 0o700), f(p)))
    out.mkdir(parents=True)

    t0 = time.time()
    build_tree(out)
    manifest = build_manifest(out)
    build_scripts(out)
    make_tar(out, tar_path)

    report = {
        "built_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "platform": "linux/amd64",
        "files": sum(1 for p in out.rglob("*") if p.is_file()),
        "tar_bytes": tar_path.stat().st_size,
        "tar_human": f"{tar_path.stat().st_size / (1024 ** 2):.1f} MiB",
        "tools": len(manifest["tools"]),
        "missing": [t["name"] for t in manifest["tools"] if t["status"] == "missing"],
        "excluded": [
            "data/tasks, traffic, sessions, transcripts, drafts, archives, tunnels",
            "config.json, jwt.key, pgdata, pgsql",
            "redteam/toolkit/vps（SSH 私钥）, runs, 日志, 临时脚本, 重复 zip",
        ],
    }
    write_json(out / "linux-package-report.json", report)
    log(f"完成：{tar_path}（{report['tar_human']}）")
    log(f"耗时：{time.time() - t0:.1f}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
