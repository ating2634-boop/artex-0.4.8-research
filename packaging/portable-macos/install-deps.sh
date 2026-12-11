#!/usr/bin/env bash
# ARTEX macOS 依赖安装：Homebrew 包 + PostgreSQL 初始化 + Python 工具 + config.json
set -euo pipefail
cd "$(dirname "$0")"
say() { printf "\n==> %s\n" "$*"; }
die() { printf "\n!! %s\n" "$*" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || die "这个脚本只适用于 macOS"
command -v brew >/dev/null 2>&1 || die "未检测到 Homebrew，请先安装：https://brew.sh"

say "安装系统依赖（PostgreSQL 16 / Python / Nmap / JDK）"
brew install postgresql@16 python@3.13 nmap openjdk || true

PGBIN="$(brew --prefix postgresql@16)/bin"
export PATH="$PGBIN:$PATH"
command -v initdb >/dev/null 2>&1 || die "postgresql@16 安装异常"

say "初始化包内 PostgreSQL 集群与 artex 库"
PGDATA="$(pwd)/pgdata"
if [ ! -f "$PGDATA/PG_VERSION" ]; then
  initdb -D "$PGDATA" -U postgres -E UTF8 --locale=C >/dev/null
fi
# 非正常关机（断电/强制重启）会留下 postmaster.pid，pg_ctl 见到锁文件会拒绝启动；
# 原来的判断是「有这个文件就跳过启动」，进程其实已经死了 → 永远起不来。
if [ -f "$PGDATA/postmaster.pid" ] && ! pg_ctl -D "$PGDATA" status >/dev/null 2>&1; then
  printf "    清理上次异常退出残留的 postmaster.pid\n"
  rm -f "$PGDATA/postmaster.pid"
fi
if ! pg_ctl -D "$PGDATA" status >/dev/null 2>&1; then
  pg_ctl -D "$PGDATA" -l "$PGDATA/server.log" start
fi
for i in $(seq 1 60); do pg_isready -h 127.0.0.1 -q && break; sleep 1; done

PGPASS_FILE=.pgpass.generated
if [ ! -f "$PGPASS_FILE" ]; then
  head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20 > "$PGPASS_FILE"
  chmod 600 "$PGPASS_FILE"
fi
PGPASS="$(cat "$PGPASS_FILE")"
psql -h 127.0.0.1 -U postgres -v ON_ERROR_STOP=1 -q \
  -c "ALTER USER postgres PASSWORD '$PGPASS';" \
  -c "SELECT 'CREATE DATABASE artex' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname='artex')\gexec" >/dev/null || true
# 破甲模式默认开关不在这里预置：此刻 settings 表还没建（由 ARTEX 首次启动迁移创建），
# 插入必然失败。真正的默认（破甲开关 + 预设 + 拦截规则）由 start-artex.sh 在面板就绪后
# 一次性应用 defaults.sql 完成。
printf "    数据库 artex 就绪（密码见 %s）\n" "$PGPASS_FILE"
printf "    破甲默认配置将在首次启动后自动应用\n"

# Python 工具：venv 落在 data/tools/python313/，并造出 Windows 那套
# python.exe + Scripts/*.py 布局 —— autobind 的路径是写死的，不这么做
# mac/Linux 上 impacket 家族一个都登记不上。细节见 python-tools.sh 顶部注释。
. ./python-tools.sh

# ── 修 Python shim 的转发路径 ─────────────────────────────────────────
#
# python-tools.sh 早期版本的 shim 去 bin/ 找 "impacket-secretsdump"，但 venv
# 里实际是 "bin/secretsdump.py"，结果 9 个 Python 工具全报"venv 不完整"。
fix_py_shims() {
  local sc="data/tools/python313/Scripts"
  local py="data/tools/python313/bin/python"
  [ -d "$sc" ] || return 0
  [ -x "$py" ] || return 0

  write_one() {
    local name="$1" base="$2"
    [ -e "data/tools/python313/bin/$base" ] || return 0
    cat > "$sc/$name.py" <<PYEOF
#!/usr/bin/env python3
"""转发到 venv 里的 bin/$base"""
import os, subprocess, sys
_here = os.path.dirname(os.path.abspath(__file__))
_venv = os.path.dirname(_here)
_target = os.path.join(_venv, "bin", "$base")
_py = os.path.join(_venv, "bin", "python")
if not os.path.exists(_target):
    sys.stderr.write("找不到 %s\n" % _target); sys.exit(127)
sys.exit(subprocess.call([_py, _target] + sys.argv[1:]))
PYEOF
    chmod +x "$sc/$name.py"
  }

  write_one secretsdump      secretsdump.py
  write_one psexec           psexec.py
  write_one wmiexec          wmiexec.py
  write_one atexec           atexec.py
  write_one smbclient        smbclient.py
  write_one GetNPUsers       GetNPUsers.py
  write_one GetUserSPNs      GetUserSPNs.py
  write_one _sqlmap-cli      sqlmap
  write_one _pypykatz-cli    pypykatz
  if [ -e data/tools/python313/bin/nxc ]; then
    write_one _nxc-cli       nxc
    write_one _nxcdb-cli     nxcdb
  else
    rm -f "$sc/_nxc-cli.py" "$sc/_nxcdb-cli.py" 2>/dev/null || true
  fi
  printf "    Python 工具入口已修正\n"
}
fix_py_shims

# ── Node.js（browser MCP 靠 npx 启动）──────────────────────────────────
#
# macOS 上 brew 装 node 最省事；没 brew 就用官方 pkg（这里只提示，不强行装）。
install_node() {
  export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
  if command -v npx >/dev/null 2>&1; then
    local V
    V="$(node --version 2>/dev/null || echo unknown)"
    printf "    Node 已就绪：%s\n" "$V"
    return 0
  fi
  if command -v brew >/dev/null 2>&1; then
    printf "    用 brew 装 node…\n"
    brew install node 2>&1 | tail -3 || true
  fi
  if command -v npx >/dev/null 2>&1; then
    printf "    Node %s 已就绪\n" "$(node --version)"
  else
    printf "    ! 没有 Node。browser MCP 将不可用（其他功能不受影响）\n"
    printf "      手动装：brew install node   或到 nodejs.org 下 pkg\n"
  fi
}
install_node

# ── 让 browser MCP 用系统 Chromium ────────────────────────────────────
#
# macOS 上 Playwright 自带的 Chromium 能下，但为了和 Linux 行为一致（以及
# 避免每次 npx 重下一次 150MB），统一指向系统装的 chrome。
configure_browser_mcp() {

# ── playwright 进程回收 ──────────────────────────────────────────────
#
# macOS 没有 OOM killer，但 playwright 堆积一样会把机器拖慢（每个任务一组
# npx → sh → node，约 75 MB）。装个 launchd 定时任务，每 15 分钟回收一次。
setup_playwright_reaper() {
  local DEST="$HOME/Library/LaunchAgents/com.artex.reap-playwright.plist"
  local SCRIPT="$(pwd)/reap-playwright.sh"

  cat > "$SCRIPT" <<'REAP'
#!/bin/bash
# 超阈值就按启动时间杀最老的 playwright-mcp，保留最新的 KEEP 组
MAX=${MAX:-2}
KEEP=${KEEP:-2}
mapfile -t PIDS < <(ps -eo pid,etimes,cmd 2>/dev/null | grep 'node .*playwright-mcp' | grep -v grep | sort -k2 -rn | awk '{print $1}')
N=${#PIDS[@]}
[ "$N" -le "$MAX" ] && exit 0
for p in "${PIDS[@]:$KEEP}"; do
  PP=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  GPP=$(ps -o ppid= -p "$PP" 2>/dev/null | tr -d ' ')
  for x in "$GPP" "$PP" "$p"; do
    [ -n "$x" ] && [ "$x" != "1" ] && kill -9 "$x" 2>/dev/null
  done
done
REAP
  chmod +x "$SCRIPT"

  mkdir -p "$HOME/Library/LaunchAgents"
  cat > "$DEST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.artex.reap-playwright</string>
  <key>ProgramArguments</key><array><string>$SCRIPT</string></array>
  <key>StartInterval</key><integer>900</integer>
  <key>RunAtLoad</key><false/>
</dict>
</plist>
PLIST
  launchctl unload "$DEST" 2>/dev/null || true
  launchctl load "$DEST" 2>/dev/null && printf "    playwright 回收: 每 15 分钟（launchd）\n" || \
    printf "    ! launchd 加载失败，手动跑：MAX=2 %s\n" "$SCRIPT"
}
setup_playwright_reaper

  local CHROME=""
  for c in \
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
    "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
    [ -x "$c" ] && CHROME="$c" && break
  done
  if [ -z "$CHROME" ]; then
    printf "    ! 没找到 Chrome/Chromium（browser MCP 会退回 Playwright 自带浏览器）\n"
    return 0
  fi
  printf "    chromium: %s\n" "$CHROME"

  local CFG=data/browser-mcp-proxy.json
  if [ -f "$CFG" ]; then
    python3 - "$CFG" <<'PY' 2>/dev/null || true
import json, sys
p = sys.argv[1]
d = json.load(open(p))
lo = d.setdefault("browser", {}).setdefault("launchOptions", {})
args = lo.get("args") or []
for a in ("--disable-dev-shm-usage",):
    if a not in args:
        args.append(a)
lo["args"] = args
json.dump(d, open(p, "w"), ensure_ascii=False, indent=2)
PY
  fi
  echo "$CHROME" > data/.chromium-path
  printf "    chromium 路径已记录（启动时写入 MCP 配置）\n"
}
configure_browser_mcp

# ── nuclei 模板 ───────────────────────────────────────────────────────
# 包里自带，只要建软链让 nuclei 默认能找到（它找 ~/nuclei-templates）
if [ -d nuclei-templates ]; then
  CNT=$(find nuclei-templates -name '*.yaml' 2>/dev/null | wc -l)
  printf "    nuclei 模板 %s 个（包内）\n" "$CNT"
  if [ ! -e "$HOME/nuclei-templates" ]; then
    ln -sfn "$(pwd)/nuclei-templates" "$HOME/nuclei-templates" 2>/dev/null || true
  fi
  mkdir -p "$HOME/.config/nuclei"
  cat > "$HOME/.config/nuclei/config.yaml" <<NUCLEI
templates:
  - $(pwd)/nuclei-templates
update-check: false
disable-update-check: true
NUCLEI
  printf "    已写 ~/.config/nuclei/config.yaml\n"
fi

say "生成 config.json"
if [ -f config.json ]; then
  printf "    config.json 已存在，保留不动\n"
else
  cat > config.json <<JSON
{
  "database": {
    "host": "127.0.0.1",
    "port": 5432,
    "user": "postgres",
    "password": "$PGPASS",
    "dbname": "artex",
    "sslmode": "disable"
  },
  "knowledge_dir": "$(pwd)/redteam"
}
JSON
  chmod 600 config.json
  printf "    config.json 已生成\n"
fi

# 包里带的工具二进制：下网来的文件带 quarantine，Gatekeeper 会拦；解压也可能丢执行位
if [ -d data/tools ]; then
  xattr -dr com.apple.quarantine data/tools 2>/dev/null || true
  find data/tools -maxdepth 1 -type f -exec chmod +x {} \; 2>/dev/null || true
fi

chmod +x artex-* start.sh start-artex.sh 2>/dev/null || true
xattr -dr com.apple.quarantine . 2>/dev/null || true

say "完成"
cat <<EOF
下一步：
  1. 启动：./start-artex.sh
  2. 浏览器打开 http://127.0.0.1:8787 ，首次进 /setup 设置登录密码
  3. 到「API KEY 配置」填模型 Key

说明：
  - PostgreSQL 数据目录在包内 pgdata/，停止：pg_ctl -D pgdata stop（brew 的 bin 已在安装时加入 PATH）
  - toolkit 里带的是 Linux 版扫描器，macOS 不可直接用；nmap 已通过 brew 安装
  - 冰蝎/哥斯拉是 Java jar，openjdk 已由脚本安装
EOF
