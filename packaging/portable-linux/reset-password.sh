#!/usr/bin/env bash
# ARTEX 登录密码重置（macOS / Linux）
#
# 密码以 bcrypt 哈希存在 settings.auth.password_hash 里，取不回明文。
# 本脚本删掉该行，程序下次打开页面会走「设置密码」流程。
#
# 用法：./reset-password.sh     （在包根执行；脚本自己 cd 到包根）

set -euo pipefail
cd "$(dirname "$0")"

say() { printf '   %s\n' "$*"; }
die() { printf '   [x] %s\n' "$*" >&2; exit 1; }

echo
say "ARTEX 登录密码重置"
say "--------------------------------------------"
echo

# ── 找 psql ─────────────────────────────────────────────────
PSQL="$(command -v psql || true)"
if [ -z "$PSQL" ] && command -v brew >/dev/null 2>&1; then
  BREW_PSQL="$(brew --prefix postgresql@16 2>/dev/null || true)/bin/psql"
  [ -x "$BREW_PSQL" ] && PSQL="$BREW_PSQL"
fi
[ -n "$PSQL" ] || die "找不到 psql。先跑 ./install-deps.sh 装 PostgreSQL。"

[ -f app/config.json ] || die "找不到 app/config.json —— 请在 ARTEX 包根执行本脚本。"

PY="$(command -v python3 || true)"
[ -n "$PY" ] || die "找不到 python3（install-deps.sh 会装）。"

PGPORT="$("$PY" -c "import json;print(json.load(open('app/config.json'))['database']['port'])" 2>/dev/null || true)"
PGPASS="$("$PY" -c "import json;print(json.load(open('app/config.json'))['database']['password'])" 2>/dev/null || true)"
[ -n "$PGPORT" ] && [ -n "$PGPASS" ] || die "config.json 里缺 database.password 或 database.port"

say "数据库: 127.0.0.1:$PGPORT / artex"
echo

# ── 数据库必须在线 ──────────────────────────────────────────
if command -v pg_isready >/dev/null 2>&1; then
  pg_isready -h 127.0.0.1 -p "$PGPORT" -q 2>/dev/null || \
    die "数据库没在运行。先跑 ./start-artex.sh，等到提示「已就绪」，再运行本脚本。"
else
  "$PY" - "$PGPORT" <<'PYEOF' || die "数据库没在运行。先跑 ./start-artex.sh。"
import socket, sys
s = socket.socket(); s.settimeout(3)
try:
    s.connect(("127.0.0.1", int(sys.argv[1])))
except Exception:
    sys.exit(1)
PYEOF
fi

# ── 确认 ────────────────────────────────────────────────────
say "本操作会清除 ARTEX 网页登录密码，之后打开页面重新设置。"
echo
printf '   继续？[y/N] '
read -r ans || true
case "$ans" in
  y|Y|yes|YES) ;;
  *) say "已取消。"; exit 0 ;;
esac
echo

# ── 执行 ────────────────────────────────────────────────────
export PGPASSWORD="$PGPASS"
export PGCLIENTENCODING=UTF8
RC=0
"$PSQL" -h 127.0.0.1 -p "$PGPORT" -U postgres -d artex -q \
  -c "DELETE FROM settings WHERE key='auth.password_hash';" || RC=$?
unset PGPASSWORD PGCLIENTENCODING

if [ "$RC" -ne 0 ]; then
  echo
  die "执行失败，看上面的报错。"
fi

echo
say "[ok] 密码已清除。"
echo
say "接下来："
say "  1. Ctrl-C 停掉 start-artex.sh（如果还开着）"
say "  2. 重新 ./start-artex.sh"
say "  3. 打开页面，会要求重新设置密码"
echo
