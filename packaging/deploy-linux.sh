#!/bin/bash
# ARTEX 部署到 Debian 11 / x86_64
# 不走 install-deps.sh（那脚本装 openjdk-21，Debian 11 没有，set -e 会中断）
set -uo pipefail

DEPLOY=/opt/artex-deploy
APP=/opt/artex
LOG=/tmp/artex-deploy.log

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*" | tee -a "$LOG"; }
die() { printf "\n!! %s\n" "$*" | tee -a "$LOG" >&2; exit 1; }

cd "$DEPLOY" || die "找不到 $DEPLOY"

# ── 1. 解压 ─────────────────────────────────────────────
if [ ! -d "$APP" ] || [ ! -f "$APP/artex" ]; then
  say "解压到 $APP"
  mkdir -p "$APP"
  tar -xzf artex.tar.gz -C "$APP" --strip-components=1 || die "解压失败"
else
  say "$APP 已存在，跳过解压"
fi

# Windows 上打的 tar 不保留可执行位（解出来全是 -rw-rw-rw-），
# 必须显式补，否则 ./artex 直接报 Permission denied
chmod +x "$APP/artex" 2>/dev/null
chmod +x "$APP"/*.sh 2>/dev/null
[ -f "$APP/artex" ] || die "解压后没有 artex 文件"

# ── 2. 系统依赖 ─────────────────────────────────────────
say "安装系统依赖（PG13 / nmap / JDK17 / python3-venv）"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq 2>&1 | tail -2 | tee -a "$LOG"
# Debian 11 里 JDK 最高 17；ARTEX 只在使用 cfr/jadx 反编译时才要 java，缺了不影响主程序
apt-get install -y -qq \
  postgresql postgresql-contrib \
  nmap python3 python3-venv python3-pip \
  curl unzip ca-certificates file procps \
  openjdk-17-jre-headless 2>&1 | tail -5 | tee -a "$LOG"
say "依赖安装完成"

# ── 3. PostgreSQL ───────────────────────────────────────
say "启动 PostgreSQL"
systemctl enable --now postgresql 2>&1 | tee -a "$LOG" || service postgresql start 2>&1 | tee -a "$LOG"
for i in $(seq 1 40); do pg_isready -h 127.0.0.1 -q && break; sleep 1; done
pg_isready -h 127.0.0.1 || die "PostgreSQL 起不来"
PGVER=$(psql --version | grep -oE '[0-9]+' | head -1)
say "PostgreSQL $PGVER 就绪"

# ── 4. 建库与账号 ───────────────────────────────────────
say "初始化数据库 artex"
PGPASS_FILE="$APP/.pgpass.generated"
if [ ! -f "$PGPASS_FILE" ]; then
  head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24 > "$PGPASS_FILE"
  chmod 600 "$PGPASS_FILE"
fi
DBPASS=$(cat "$PGPASS_FILE")

# 让 PG 监听 127.0.0.1:5432（默认就是）
# 建角色和库（幂等）
runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_roles WHERE rolname='artex'" | grep -q 1 \
  || runuser -u postgres -- psql -c "CREATE ROLE artex LOGIN PASSWORD '$DBPASS'" 2>&1 | tee -a "$LOG"
runuser -u postgres -- psql -c "ALTER ROLE artex WITH PASSWORD '$DBPASS'" 2>&1 | tee -a "$LOG" >/dev/null
runuser -u postgres -- psql -tAc "SELECT 1 FROM pg_database WHERE datname='artex'" | grep -q 1 \
  || runuser -u postgres -- createdb -O artex artex 2>&1 | tee -a "$LOG"
say "数据库 artex / 角色 artex 就绪"

# pg_trgm 扩展（schema.sql 里用到）
runuser -u postgres -- psql -d artex -c "CREATE EXTENSION IF NOT EXISTS pg_trgm" 2>&1 | tee -a "$LOG" >/dev/null

# ── 5. config.json ──────────────────────────────────────
say "生成 config.json"
if [ ! -f "$APP/config.json" ]; then
  cat > "$APP/config.json" <<JSON
{
  "database": {
    "host": "127.0.0.1",
    "port": 5432,
    "user": "artex",
    "password": "$DBPASS",
    "dbname": "artex",
    "sslmode": "disable"
  },
  "knowledge_dir": "redteam",
  "addr": "127.0.0.1:8787",
  "workers": 3
}
JSON
  chmod 600 "$APP/config.json"
  say "已写入（数据库密码见 $PGPASS_FILE）"
else
  say "config.json 已存在，保留"
fi

# ── 6. Python 工具 ──────────────────────────────────────
say "初始化 Python 工具链（impacket / nxc / sqlmap / dirsearch …）"
if [ -f "$APP/python-tools.sh" ]; then
  ( cd "$APP" && bash python-tools.sh 2>&1 | tail -25 | tee -a "$LOG" ) || say "python-tools.sh 有报错，不影响主程序"
else
  say "没有 python-tools.sh，跳过"
fi

# ── 7. 权限与启动 ───────────────────────────────────────
say "设置权限并启动"
chmod +x "$APP/artex" "$APP"/*.sh 2>/dev/null || true
mkdir -p "$APP/data/tmp" "$APP/data/tasks" "$APP/data/transcripts"

# 单独起（不占终端）
cd "$APP"
nohup ./artex >> data/artex-out.log 2>> data/artex-err.log &
echo $! > /tmp/artex.pid
say "已启动 PID=$(cat /tmp/artex.pid)，等它初始化…"

for i in $(seq 1 90); do
  if ss -tln 2>/dev/null | grep -q ':8787 '; then break; fi
  sleep 1
done

if ss -tln 2>/dev/null | grep -q ':8787 '; then
  say "8787 已监听"
else
  say "8787 没起来，日志末尾："
  tail -30 "$APP/data/artex-err.log" | tee -a "$LOG"
fi

# ── 8. 健康检查 ─────────────────────────────────────────
sleep 3
say "健康检查"
curl -sS --max-time 10 http://127.0.0.1:8787/api/health | tee -a "$LOG"
echo

say "启动日志里的关键行"
grep -E '\[kb\]|\[cve\]|\[autobind\]|listening|dashboard|初始' "$APP/data/artex-err.log" 2>/dev/null | tail -10 | tee -a "$LOG"

say "部署完成。日志：$LOG"
