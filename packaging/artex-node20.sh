#!/bin/bash
# 装 Node.js 20：用官方预编译 tar.xz（不走 apt，避开坏源和版本限制）
set -uo pipefail
NODE_VER=v20.18.1
NODE_DIR=/opt/node20

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

say "1. 下载 node $NODE_VER"
if [ -x "$NODE_DIR/bin/node" ]; then
  echo "  已有 $($NODE_DIR/bin/node --version)"
else
  TAR="node-${NODE_VER}-linux-x64.tar.xz"
  OK=0
  for base in \
    "https://npmmirror.com/mirrors/node/${NODE_VER}" \
    "https://cdn.npmmirror.com/binaries/node/${NODE_VER}" \
    "https://nodejs.org/dist/${NODE_VER}"; do
    echo "  试 $base"
    timeout 300 curl -sSL --max-time 280 -o /tmp/node.tar.xz "$base/$TAR" 2>/dev/null
    SZ=$(stat -c %s /tmp/node.tar.xz 2>/dev/null || echo 0)
    if [ "$SZ" -gt 10000000 ]; then
      echo "  ✓ $((SZ/1024/1024)) MB"
      OK=1
      break
    fi
  done
  [ "$OK" -eq 0 ] && { echo "  ✗ 下不到"; exit 1; }

  say "2. 解压到 $NODE_DIR"
  rm -rf "$NODE_DIR"
  mkdir -p "$NODE_DIR"
  tar -xJf /tmp/node.tar.xz -C "$NODE_DIR" --strip-components=1
  echo "  ✓ $("$NODE_DIR/bin/node" --version)"
fi

say "3. 软链到 /usr/local/bin（覆盖 Debian 的 node 12）"
for c in node npm npx; do
  ln -sf "$NODE_DIR/bin/$c" "/usr/local/bin/$c"
done
hash -r 2>/dev/null || true
for c in node npm npx; do
  echo "  $c -> $(command -v $c 2>/dev/null) ($($c --version 2>&1 | head -1))"
done

say "4. 配 npm 国内镜像"
npm config set registry https://registry.npmmirror.com 2>&1 | tail -1
npm config set fund false 2>/dev/null
npm config set audit false 2>/dev/null
npm config set puppeteer_download_host https://cdn.npmmirror.com/binaries/chrome-for-testing 2>/dev/null
echo "  registry: $(npm config get registry)"

say "5. 测试 npx 拉包"
timeout 180 npx -y cowsay@1.6.0 NodeOK 2>&1 | head -10

say "6. MCP browser 的配置（表结构）"
APP=/opt/artex
cd "$APP" || exit 1
PGPASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$PGPASS"
echo "  --- 列 ---"
psql -h 127.0.0.1 -U artex -d artex -tAc \
  "select column_name from information_schema.columns where table_name='mcp_servers' order by ordinal_position" 2>&1 | tr '\n' ' '
echo
echo "  --- 内容 ---"
psql -h 127.0.0.1 -U artex -d artex -c "select * from mcp_servers" 2>&1 | head -20
