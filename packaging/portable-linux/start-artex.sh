#!/usr/bin/env bash
# 启动包装：导出 KB/工具路径并把 Python venv 加进 PATH，再交给守护脚本。
set -euo pipefail
cd "$(dirname "$0")"

export DSH_HOME="$(pwd)"
export ARTEX_HOME="$(pwd)"
export ARTEX_KB_DIR="$(pwd)/redteam"
# Python 工具装在 data/tools/python313/（autobind 只扫那里），
# 把它加进 PATH，让 shell 里也能直接敲 secretsdump / sqlmap。
if [ -d data/tools/python313/bin ]; then PATH="$(pwd)/data/tools/python313/bin:$PATH"; fi
export PATH

# 部署者默认配置：首次启动后应用一次（幂等，靠 defaults.deployment_state 标记）
(
  for i in $(seq 1 90); do
    curl -s -o /dev/null --max-time 2 http://127.0.0.1:8787/ && break
    sleep 2
  done
  CFGJSON="$(pwd)/config.json"
  [ -f "$CFGJSON" ] || exit 0
  PGPASS2="$(python3 -c "import json;print(json.load(open('$CFGJSON'))['database']['password'])" 2>/dev/null)"
  PGPORT2="$(python3 -c "import json;print(json.load(open('$CFGJSON'))['database']['port'])" 2>/dev/null)"
  [ -n "$PGPASS2" ] || exit 0
  PSQ="$(command -v psql || true)"
  if [ -z "$PSQ" ] && command -v brew >/dev/null 2>&1; then
    [ -x "$(brew --prefix postgresql@16 2>/dev/null)/bin/psql" ] && PSQ="$(brew --prefix postgresql@16)/bin/psql"
  fi
  [ -n "$PSQ" ] || exit 0
  APPLIED="$(PGPASSWORD="$PGPASS2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U postgres -d artex -tAc "SELECT value FROM settings WHERE key='defaults.deployment_state'" 2>/dev/null)"
  if [ "$APPLIED" != "applied" ]; then
    # 等 ARTEX 首次启动把表建好（最多 40 秒）
    for i in $(seq 1 20); do
      T="$(PGPASSWORD="$PGPASS2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U postgres -d artex -tAc "SELECT to_regclass('public.settings') IS NOT NULL" 2>/dev/null | tr -d '[:space:]')"
      [ "$T" = "t" ] && break
      sleep 2
    done
    ARMOR=""
    for try in 1 2 3; do
      PGPASSWORD="$PGPASS2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U postgres -d artex -q -v ON_ERROR_STOP=1 -f "$(pwd)/defaults.sql" 2>&1 | grep -i error || true
      ARMOR="$(PGPASSWORD="$PGPASS2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U postgres -d artex -tAc "SELECT value FROM settings WHERE key='armor_enabled'" 2>/dev/null | tr -d '[:space:]')"
      [ "$ARMOR" = "true" ] && break
      sleep 2
    done
    if [ "$ARMOR" = "true" ]; then
      PGPASSWORD="$PGPASS2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U postgres -d artex -q -c "INSERT INTO settings(key,value) VALUES('defaults.deployment_state','applied') ON CONFLICT (key) DO UPDATE SET value='applied'" 2>/dev/null
      printf "已应用部署者默认配置（破甲开关全开 / 预设 4 套 / 拦截规则 8 条）\n"
    else
      printf "部署者默认配置没能应用成功（armor_enabled 未变成 true）；面板可用，破甲可在 系统设置 里手动开启，下次启动会重试\n" >&2
    fi
  fi
) &
# 面板就绪后自动打开浏览器。放在后台子 shell 里，不阻塞 start.sh 的 exec。
(
  for i in $(seq 1 60); do
    if curl -s -o /dev/null --max-time 2 http://127.0.0.1:8787/ 2>/dev/null; then
      break
    fi
    sleep 2
  done
  # 只在真有图形界面时开；纯 SSH / 无显示环境跳过（否则会报错或卡住）
  if [ -n "${DISPLAY:-}" ] || [ "$(uname -s)" = "Darwin" ]; then
    URL="http://127.0.0.1:8787"
    if command -v open >/dev/null 2>&1; then
      open "$URL" >/dev/null 2>&1 || true
    elif command -v xdg-open >/dev/null 2>&1; then
      xdg-open "$URL" >/dev/null 2>&1 || true
    elif command -v gio >/dev/null 2>&1; then
      gio open "$URL" >/dev/null 2>&1 || true
    fi
  fi
) &

# ── 给 browser MCP 指到系统 chromium ──────────────────────────────────
#
# install-deps.sh 那一步只能改配置文件（那时 settings/mcp_servers 表还没建）。
# 这里等表建好之后，把 --executable-path 写进 mcp_servers.args，重启一次
# ARTEX 生效。只在没写过的时候写（幂等，靠 data/.mcp-chromium-fixed 标记）。
(
  [ -f data/.mcp-chromium-fixed ] && exit 0
  CHROME="$([ -f data/.chromium-path ] && cat data/.chromium-path || true)"
  [ -n "$CHROME" ] || CHROME="$(command -v chromium || command -v chromium-browser || true)"
  [ -n "$CHROME" ] || exit 0

  for i in $(seq 1 70); do
    curl -s -o /dev/null --max-time 2 http://127.0.0.1:8787/ 2>/dev/null && break
    sleep 2
  done

  CFGJSON="$(pwd)/config.json"
  [ -f "$CFGJSON" ] || exit 0
  PGU="$(python3 -c "import json;print(json.load(open('$CFGJSON'))['database'].get('user','postgres'))" 2>/dev/null)"
  PGP2="$(python3 -c "import json;print(json.load(open('$CFGJSON'))['database']['password'])" 2>/dev/null)"
  PGPORT2="$(python3 -c "import json;print(json.load(open('$CFGJSON'))['database'].get('port',5432))" 2>/dev/null)"
  [ -n "$PGP2" ] || exit 0
  PSQ="$(command -v psql || true)"
  [ -n "$PSQ" ] || exit 0

  # 等 mcp_servers 表出现
  for i in $(seq 1 20); do
    T="$(PGPASSWORD="$PGP2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U "$PGU" -d artex -tAc "SELECT to_regclass('public.mcp_servers') IS NOT NULL" 2>/dev/null | tr -d '[:space:]')"
    [ "$T" = "t" ] && break
    sleep 2
  done
  [ "$T" = "t" ] || exit 0

  # 只在还没带 --executable-path 时才改
  HAS="$(PGPASSWORD="$PGP2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U "$PGU" -d artex -tAc \
    "SELECT args::text FROM mcp_servers WHERE name='browser'" 2>/dev/null)"
  case "$HAS" in
    *executable-path*) : ;;
    "["*)
      PGPASSWORD="$PGP2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U "$PGU" -d artex -q -c \
        "UPDATE mcp_servers SET args = jsonb_build_array('@playwright/mcp','--headless','--executable-path','$CHROME','--config','$(pwd)/data/browser-mcp-proxy.json') WHERE name='browser'" 2>/dev/null \
        && printf "已把 browser MCP 指向 %s\n" "$CHROME" \
        && touch data/.mcp-chromium-fixed
      ;;
  esac
) &

exec ./start.sh "$@"
