#!/usr/bin/env bash
# ARTEX Linux 依赖安装：系统包 + PostgreSQL 初始化 + Python 工具 + config.json
set -euo pipefail
cd "$(dirname "$0")"
say() { printf "\n==> %s\n" "$*"; }
die() { printf "\n!! %s\n" "$*" >&2; exit 1; }
# root 直接跑时 $SUDO 为空，`$SUDO -u postgres psql` 会展开成 `-u postgres psql` 而报
# "command not found"。统一走 as_pg，root / 非 root 都能用。
as_pg() {
  if [ "$(id -u)" -eq 0 ]; then runuser -u postgres -- "$@"; else sudo -u postgres -- "$@"; fi
}

[ "$(uname -s)" = "Linux" ] || die "这个脚本只适用于 Linux"

# 架构自检：一份脚本给 amd64 / arm64 两个包共用，不能写死 x86_64。
# 用包内 artex 的真实架构与本机 uname -m 对照，发错包就当场报出来。
ARCH="$(uname -m)"
case "$ARCH" in
  x86_64)        WANT="x86-64" ;;
  aarch64|arm64) WANT="aarch64" ;;
  *)             die "不支持的 CPU 架构：$ARCH（本包只提供 amd64 / arm64）" ;;
esac
if [ -f artex ]; then
  GOT="$(file -b artex 2>/dev/null || echo unknown)"
  case "$GOT" in
    *"$WANT"*) : ;;
    *) die "包内 artex 架构是 [$GOT]，与本机 $ARCH 不匹配——请换成对应架构的包" ;;
  esac
fi

SUDO=""
[ "$(id -u)" -ne 0 ] && SUDO="sudo"

say "安装系统依赖（PostgreSQL / Nmap / JDK / Python / Chromium / 基础工具）"
# JDK 用 17 而不是 21：Debian 11 (bullseye) 仓库里最高只有 17，写 21 会让整个
# apt install 直接失败。17 足够跑冰蝎/哥斯拉/cfr/jadx 这些。
if command -v apt-get >/dev/null 2>&1; then
  $SUDO apt-get update -qq 2>/dev/null || true
  # --allow-unauthenticated 不该常开；如果用户的 sources.list 里有坏源（比如装过
  # cloudflare warp 留下的 pkg.cloudflareclient.com），update 会报 GPG 错但装包还能成
  $SUDO apt-get install -y -qq postgresql postgresql-contrib nmap \
    python3 python3-venv python3-pip curl unzip ca-certificates git file \
    openjdk-17-jre-headless chromium 2>&1 | tail -5 || \
  $SUDO apt-get install -y -qq postgresql postgresql-contrib nmap \
    python3 python3-venv python3-pip curl unzip ca-certificates git file \
    default-jre chromium-browser 2>&1 | tail -5 || true
elif command -v dnf >/dev/null 2>&1; then
  $SUDO dnf install -y postgresql-server nmap java-17-openjdk-headless \
    python3 python3-pip curl unzip file chromium 2>&1 | tail -3 || true
  $SUDO postgresql-setup --initdb || true
elif command -v yum >/dev/null 2>&1; then
  $SUDO yum install -y postgresql-server nmap java-17-openjdk-headless \
    python3 python3-pip curl unzip file chromium 2>&1 | tail -3 || true
  $SUDO postgresql-setup initdb || true
else
  die "未识别的包管理器（需要 apt-get / dnf / yum）"
fi

say "启动 PostgreSQL"
if command -v systemctl >/dev/null 2>&1; then
  $SUDO systemctl enable --now postgresql || $SUDO systemctl enable --now postgresql-17 || true
else
  $SUDO service postgresql start || true
fi
for i in $(seq 1 30); do pg_isready -h 127.0.0.1 -q && break; sleep 1; done

say "初始化数据库 artex"
PGPASS_FILE=.pgpass.generated
if [ ! -f "$PGPASS_FILE" ]; then
  head -c 18 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 20 > "$PGPASS_FILE"
  chmod 600 "$PGPASS_FILE"
fi
PGPASS="$(cat "$PGPASS_FILE")"
as_pg psql -v ON_ERROR_STOP=1 -q \
  -c "ALTER USER postgres PASSWORD '$PGPASS';" \
  -c "SELECT 'CREATE DATABASE artex' WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname='artex')\gexec" \
  >/dev/null || true
# 破甲模式默认开关不在这里预置：此刻 settings 表还没建（由 ARTEX 首次启动迁移创建），
# 插入必然失败。真正的默认（破甲开关 + 预设 + 拦截规则）由 start-artex.sh 在面板就绪后
# 一次性应用 defaults.sql 完成。
printf "    数据库 artex 就绪（密码见 %s）\n" "$PGPASS_FILE"
printf "    破甲默认配置将在首次启动后自动应用\n"

# Python 工具：venv 落在 data/tools/python313/，并造出 Windows 那套
# python.exe + Scripts/*.py 布局 —— autobind 的路径是写死的，不这么做
# Linux 上 impacket 家族一个都登记不上。细节见 python-tools.sh 顶部注释。
. ./python-tools.sh

# ── 修 Python shim 的转发路径 ─────────────────────────────────────────
#
# python-tools.sh 早期版本生成的 shim 去 bin/ 找 "impacket-secretsdump"，
# 但 venv 里实际落地的是 "bin/secretsdump.py"（impacket 用 .py 后缀装脚本）。
# 结果 9 个 Python 工具全报"venv 不完整"。这里统一重写成正确路径。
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
  # nxc 需要 Python 3.11+，本机版本不够就不建 shim（避免 autobind 登记一个跑不了的）
  if [ -e data/tools/python313/bin/nxc ]; then
    write_one _nxc-cli       nxc
    write_one _nxcdb-cli     nxcdb
  else
    rm -f "$sc/_nxc-cli.py" "$sc/_nxcdb-cli.py" 2>/dev/null || true
  fi
  printf "    Python 工具入口已修正\n"
}
fix_py_shims

# ── 装 Node.js 20（browser MCP 靠 npx 启动）────────────────────────────
#
# 为什么不用 apt：
#   Debian 11 的 apt 里是 nodejs 12，而且那个包不带 npm/npx；
#   NodeSource 的脚本在源不干净时（装过 cloudflare warp 之类）会失败。
# 用官方预编译 tar.xz 最稳：解压即用，不依赖发行版。
install_node20() {
  export PATH=/usr/local/bin:$PATH
  if command -v npx >/dev/null 2>&1; then
    local V
    V="$(node --version 2>/dev/null || echo unknown)"
    case "$V" in
      v1[89]*|v2[0-9]*) printf "    Node 已就绪：%s\n" "$V"; return 0 ;;
      *) printf "    现有 Node %s 太旧，装 20\n" "$V" ;;
    esac
  fi

  local VER=v20.18.1
  local DIR=/opt/node20
  if [ -x "$DIR/bin/node" ]; then
    ln -sf "$DIR/bin/node" /usr/local/bin/node
    ln -sf "$DIR/bin/npm"  /usr/local/bin/npm
    ln -sf "$DIR/bin/npx"  /usr/local/bin/npx
    printf "    Node %s 已就绪\n" "$("$DIR/bin/node" --version)"
    return 0
  fi

  local TAR="node-${VER}-linux-x64.tar.xz"
  [ "$(uname -m)" = "aarch64" ] && TAR="node-${VER}-linux-arm64.tar.xz"
  local GOT=0
  for base in \
    "https://npmmirror.com/mirrors/node/${VER}" \
    "https://cdn.npmmirror.com/binaries/node/${VER}" \
    "https://nodejs.org/dist/${VER}"; do
    $SUDO curl -sSL --max-time 280 -o /tmp/node.tar.xz "$base/$TAR" 2>/dev/null || continue
    local SZ
    SZ=$(stat -c %s /tmp/node.tar.xz 2>/dev/null || echo 0)
    if [ "$SZ" -gt 10000000 ]; then GOT=1; break; fi
  done
  if [ "$GOT" -eq 0 ]; then
    printf "    ! Node 下载失败（browser MCP 将不可用，其他功能不受影响）\n"
    return 0
  fi

  $SUDO rm -rf "$DIR"
  $SUDO mkdir -p "$DIR"
  $SUDO tar -xJf /tmp/node.tar.xz -C "$DIR" --strip-components=1
  for c in node npm npx; do $SUDO ln -sf "$DIR/bin/$c" "/usr/local/bin/$c"; done
  hash -r 2>/dev/null || true
  printf "    Node %s 已装到 %s\n" "$("$DIR/bin/node" --version)" "$DIR"

  # 国内镜像，npx 拉包快很多
  npm config set registry https://registry.npmmirror.com >/dev/null 2>&1 || true
  npm config set fund false >/dev/null 2>&1 || true
  npm config set audit false >/dev/null 2>&1 || true
  printf "    npm registry: %s\n" "$(npm config get registry 2>/dev/null)"
}
install_node20

# ── 让 browser MCP 用系统 Chromium ────────────────────────────────────
#
# Playwright 新版不再支持 Debian 11（报 "Playwright does not support
# chromium on debian11-x64"），只能让它用系统装的 chromium：
#   1. MCP 的 args 加 --executable-path /usr/bin/chromium
#   2. launchOptions 加 --no-sandbox（root 跑 chromium 必须）
configure_browser_mcp() {

# ── 内存耗尽防护 ─────────────────────────────────────────────────────
#
# 这台机器如果跑多个任务，browser MCP 的 playwright 进程会堆积（每个任务
# 一组 npx → sh → node，约 75 MB）。堆到十几组就把内存吃光，然后 OOM killer
# 开始杀进程 —— 2026-10-30 那天它先杀了 PostgreSQL 的 checkpointer，整个 PG
# 集群崩溃，artex 连不上库就无限重启（日志里 153 次），磁盘还满着恢复不了，
# 表现为「页面进不去」。
#
# 两道防线：
#   1. 给 PG 最高 OOM 保护（永远最后被杀）、artex 次之
#   2. 定时回收堆积的 playwright，超阈值就杀最老的
setup_oom_guard() {
  # 1) systemd drop-in。PG 的服务单元名带版本号，先探测是哪个
  local PGUNIT=""
  if systemctl list-unit-files 'postgresql@*.service' 2>/dev/null | grep -q 'postgresql@'; then
    PGUNIT=$(systemctl list-unit-files 'postgresql@*.service' --no-legend 2>/dev/null | awk '{print $1}' | head -1)
  fi
  if [ -n "$PGUNIT" ]; then
    local D="/etc/systemd/system/${PGUNIT}.d"
    $SUDO mkdir -p "$D"
    $SUDO tee "$D/oom.conf" >/dev/null <<'EOF'
[Service]
# 被 OOM 杀掉会导致整个集群崩溃 + 客户端无限重连，必须最后才牺牲
OOMScoreAdjust=-1000
EOF
    printf "    PG 保护: %s\n" "$PGUNIT"
  else
    printf "    ! 没识别到 postgresql@ 服务（可能用别的部署方式，跳过 PG 保护）\n"
  fi

  # artex 自己：比 PG 更容易被杀，但不该是第一个
  $SUDO mkdir -p /etc/systemd/system/artex.service.d
  $SUDO tee /etc/systemd/system/artex.service.d/oom.conf >/dev/null <<'EOF'
[Service]
OOMScoreAdjust=-500
EOF
  $SUDO systemctl daemon-reload 2>/dev/null || true
  printf "    artex 保护: OOMScoreAdjust=-500\n"

  # 2) playwright 回收脚本，每 15 分钟跑一次
  $SUDO tee /opt/artex-reap-playwright.sh >/dev/null <<'REAP'
#!/bin/bash
# playwright-mcp 进程回收。超阈值就按启动时间杀最老的，保留最新的 KEEP 组。
MAX=${MAX:-2}
KEEP=${KEEP:-2}
mapfile -t PIDS < <(ps -eo pid,etimes,cmd 2>/dev/null \
  | grep 'node .*playwright-mcp' | grep -v grep \
  | sort -k2 -rn | awk '{print $1}')
N=${#PIDS[@]}
[ "$N" -le "$MAX" ] && exit 0
for p in "${PIDS[@]:$KEEP}"; do
  PP=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  GPP=$(ps -o ppid= -p "$PP" 2>/dev/null | tr -d ' ')
  for x in "$GPP" "$PP" "$p"; do
    if [ -n "$x" ] && [ "$x" != "1" ] && [ "$x" != "0" ]; then
      kill -9 "$x" 2>/dev/null
    fi
  done
done
REAP
  $SUDO chmod +x /opt/artex-reap-playwright.sh
  if command -v crontab >/dev/null 2>&1; then
    if ! crontab -l 2>/dev/null | grep -q 'artex-reap-playwright'; then
      (crontab -l 2>/dev/null; echo '*/15 * * * * /opt/artex-reap-playwright.sh') | crontab - 2>/dev/null || \
        printf "    ! 装 cron 任务失败（可能没 cron，手动加：*/15 * * * * /opt/artex-reap-playwright.sh）\n"
    fi
    printf "    playwright 回收: 每 15 分钟（阈值 2 组）\n"
  else
    printf "    ! 没装 cron，playwright 回收没启用\n"
  fi
}
setup_oom_guard

  # 这一步要连数据库，只能在 ARTEX 起过一次之后做；这里先改配置文件，
  # DB 里的 args 由 start-artex.sh 的那段迁移处理（见该脚本）。
  local CHROME
  CHROME="$(command -v chromium || command -v chromium-browser || true)"
  if [ -z "$CHROME" ]; then
    printf "    ! 没有 chromium（browser MCP 将不可用）\n"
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
for a in ("--no-sandbox", "--disable-dev-shm-usage", "--disable-gpu"):
    if a not in args:
        args.append(a)
lo["args"] = args
json.dump(d, open(p, "w"), ensure_ascii=False, indent=2)
PY
    printf "    launchOptions 已加 --no-sandbox\n"
  fi

  # 记下 chromium 路径，start-artex.sh 会用它去改 DB 里 MCP 的 args
  echo "$CHROME" > data/.chromium-path
  printf "    chromium 路径已记录（启动时写入 MCP 配置）\n"
}
configure_browser_mcp

# ksubdomain：上游只发 linux x86_64，arm64 机器上没有这个二进制。
# 它做的是无状态高速子域爆破，subfinder + dnsx 已经能覆盖，不影响主流程。
if [ "$(uname -m)" = "aarch64" ] && [ ! -x data/tools/ksubdomain ]; then
  printf "    提示：arm64 无 ksubdomain 官方二进制，子域枚举用 subfinder/dnsx\n"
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

# 包里带的工具二进制：解压后可能丢执行位
if [ -d data/tools ]; then
  find data/tools -maxdepth 1 -type f -exec chmod +x {} \; 2>/dev/null || true
fi

chmod +x artex start.sh start-artex.sh 2>/dev/null || true

say "检查 nuclei 模板"
# 包里自带 nuclei-templates（14000+ 模板）。联网 update 只在本地没有时才做 ——
# 隔离内网装不了，不能把它当必需步骤。
if [ -d nuclei-templates ]; then
  CNT=$(find nuclei-templates -name '*.yaml' 2>/dev/null | wc -l)
  printf "    包内模板 %s 个\n" "$CNT"
  # nuclei 默认找 ~/nuclei-templates
  if [ ! -e "$HOME/nuclei-templates" ]; then
    ln -sfn "$(pwd)/nuclei-templates" "$HOME/nuclei-templates" 2>/dev/null || true
    printf "    已软链到 %s/nuclei-templates\n" "$HOME"
  fi
  mkdir -p "$HOME/.config/nuclei"
  cat > "$HOME/.config/nuclei/config.yaml" <<NUCLEI
templates:
  - $(pwd)/nuclei-templates
update-check: false
disable-update-check: true
NUCLEI
  printf "    已写 ~/.config/nuclei/config.yaml（关掉联网更新检查）\n"
elif [ -x data/tools/nuclei ]; then
  printf "    包里没有模板，尝试联网更新（可能较慢，失败也不影响主程序）\n"
  timeout 300 data/tools/nuclei -update-templates >/dev/null 2>&1 || \
    printf "    ! 更新失败。离线环境可忽略；联网后可手动跑 data/tools/nuclei -update-templates\n"
fi

say "完成"
cat <<EOF
下一步：
  1. 启动：./start-artex.sh
  2. 浏览器打开 http://127.0.0.1:8787 ，首次进 /setup 设置登录密码
  3. 到「API KEY 配置」填模型 Key

公网服务器强烈建议再加一步：
  4. 安全加固：sudo bash harden-server.sh --yes
     做三件事：只允许密钥登录 SSH、收窄公网端口、收紧 config.json 权限。
     不跑也不会报错，但公网机器会被持续暴力破解（实测两个月攒了 6.4 万次尝试）。
     注意：跑之前要先把你的公钥放进 ~/.ssh/authorized_keys，脚本检测到公钥
     才会禁用密码登录，没有公钥会自动跳过，不会把你锁在外面。

说明：
  - start-artex.sh 会导出 DSH_HOME / ARTEX_HOME / ARTEX_KB_DIR，并把 .venv 加进 PATH
  - redteam/toolkit 里带的是 Linux 版扫描器（fscan/gogo/subfinder/dnsx/httpx/katana/naabu/chisel/frp/suo5）
  - 冰蝎/哥斯拉是 Java jar，装了 JDK 后可直接跑
EOF
