#!/usr/bin/env bash
# 启动包装：选二进制、导出 KB/工具路径并把 venv 加进 PATH，再交给守护脚本。
#
# 兼容两种包布局：
#   universal  包里同时有 artex-arm64 与 artex-amd64，按 uname -m 自动选
#   single     包里只有 artex-arm64 或 artex-amd64 之一（单架构包），直接用
set -euo pipefail
cd "$(dirname "$0")"

# ── 选二进制 ────────────────────────────────────────────────
# start.sh 里写死 BIN=./artex；这里用一个符号链接把实际用到的那份指过去。
ARCH="$(uname -m)"

pick_bin() {
  # 单架构包：只有一份，不看架构（避免买家拿到「不是这台的包」却卡在架构检查）
  local have_arm=0 have_amd=0
  [ -f ./artex-arm64 ] && have_arm=1
  [ -f ./artex-amd64 ] && have_amd=1

  if [ "$have_arm" = 1 ] && [ "$have_amd" = 1 ]; then
    case "$ARCH" in
      arm64)  echo ./artex-arm64 ;;
      x86_64) echo ./artex-amd64 ;;
      *) echo "[artex] 不支持的架构: $ARCH" >&2; return 1 ;;
    esac
    return 0
  fi

  if [ "$have_arm" = 1 ]; then
    if [ "$ARCH" != "arm64" ]; then
      echo "[artex] 这个包是 Apple Silicon 版（arm64），当前机器是 $ARCH" >&2
      echo "        请换 Intel 版（x86_64）的包。" >&2
      return 1
    fi
    echo ./artex-arm64
    return 0
  fi

  if [ "$have_amd" = 1 ]; then
    if [ "$ARCH" = "arm64" ]; then
      # Apple Silicon 能跑 Intel 二进制，但要有 Rosetta 2；没有就明确报错
      if ! /usr/bin/pgrep -q oahd 2>/dev/null && [ ! -x /Library/Apple/usr/libexec/oah/translate ]; then
        echo "[artex] 这个包是 Intel 版（x86_64），在 Apple Silicon 上需要 Rosetta 2：" >&2
        echo "        softwareupdate --install-rosetta --agree-to-license" >&2
        echo "        或者换 arm64 版的包（更快）。" >&2
        return 1
      fi
    fi
    echo ./artex-amd64
    return 0
  fi

  echo "[artex] 包不完整：既没有 artex-arm64 也没有 artex-amd64" >&2
  return 1
}

SRC="$(pick_bin)" || exit 1
[ -f "$SRC" ] || { echo "[artex] 找不到 $SRC" >&2; exit 1; }

# 从网上下载的可执行文件带 quarantine 属性，Gatekeeper 会拦；解压也可能丢执行位
xattr -d com.apple.quarantine "$SRC" 2>/dev/null || true
chmod +x "$SRC" 2>/dev/null || true

ln -sfn "$(basename "$SRC")" ./artex
echo "[artex] 机器架构 $ARCH，使用 $SRC"

# ── 环境变量 ────────────────────────────────────────────────
export DSH_HOME="$(pwd)"
export ARTEX_HOME="$(pwd)"
export ARTEX_KB_DIR="$(pwd)/redteam"
# Python 工具装在 data/tools/python313/（autobind 只扫那里），
# 把它加进 PATH，让 shell 里也能直接敲 secretsdump / sqlmap。
if [ -d data/tools/python313/bin ]; then PATH="$(pwd)/data/tools/python313/bin:$PATH"; fi
export PATH

if command -v brew >/dev/null 2>&1; then
  PGBIN="$(brew --prefix postgresql@16 2>/dev/null || true)/bin"
  [ -d "$PGBIN" ] && case ":$PATH:" in *":$PGBIN:"*) ;; *) PATH="$PGBIN:$PATH"; export PATH ;; esac
fi

# ── 起 PostgreSQL（如果没在跑）──────────────────────────────
if command -v pg_isready >/dev/null 2>&1 && ! pg_isready -h 127.0.0.1 -q 2>/dev/null; then
  if [ -f pgdata/PG_VERSION ]; then
    pg_ctl -D "$(pwd)/pgdata" -l "$(pwd)/pgdata/server.log" start >/dev/null 2>&1 || true
    for i in $(seq 1 30); do pg_isready -h 127.0.0.1 -q 2>/dev/null && break; sleep 1; done
  fi
fi

# ── 部署者默认配置：首次启动后应用一次（幂等）──────────────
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

# ── 给 browser MCP 指到本机 Chrome ────────────────────────────────────
#
# install-deps.sh 那步只能改 config 文件（那时 mcp_servers 表还没建）。
# 这里等表建好，把 --executable-path 写进去。幂等靠 data/.mcp-chromium-fixed。
(
  [ -f data/.mcp-chromium-fixed ] && exit 0
  CHROME="$([ -f data/.chromium-path ] && cat data/.chromium-path || true)"
  if [ -z "$CHROME" ]; then
    for c in \
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" \
      "/Applications/Chromium.app/Contents/MacOS/Chromium"; do
      [ -x "$c" ] && CHROME="$c" && break
    done
  fi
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

  for i in $(seq 1 20); do
    T="$(PGPASSWORD="$PGP2" "$PSQ" -h 127.0.0.1 -p "$PGPORT2" -U "$PGU" -d artex -tAc "SELECT to_regclass('public.mcp_servers') IS NOT NULL" 2>/dev/null | tr -d '[:space:]')"
    [ "$T" = "t" ] && break
    sleep 2
  done
  [ "$T" = "t" ] || exit 0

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
