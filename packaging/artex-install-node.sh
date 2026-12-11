#!/bin/bash
# 装 Node.js 20（browser MCP 靠 npx 启动）
set -uo pipefail

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

say "1. 加 NodeSource 源"
if command -v node >/dev/null 2>&1; then
  echo "  已有 node $(node --version)"
else
  curl -fsSL https://deb.nodesource.com/setup_20.x -o /tmp/nodesource.sh 2>&1 | tail -2
  bash /tmp/nodesource.sh 2>&1 | tail -5
  say "2. 装 nodejs"
  apt-get install -y -qq nodejs 2>&1 | tail -5
fi

say "3. 验证"
for c in node npm npx; do
  if command -v $c >/dev/null 2>&1; then
    echo "  ✓ $c -> $(command -v $c)  ($($c --version 2>&1 | head -1))"
  else
    echo "  ✗ $c 还是没装好"
  fi
done

say "4. 配 npm 国内镜像（npx 拉包快很多）"
if command -v npm >/dev/null 2>&1; then
  npm config set registry https://registry.npmmirror.com 2>&1 | tail -2
  echo "  registry: $(npm config get registry)"
  npm config set fund false 2>/dev/null
  npm config set audit false 2>/dev/null
fi

say "5. 测试 npx 能拉包吗"
timeout 120 npx -y cowsay@1.6.0 hello 2>&1 | head -8
echo "  （能打印出牛就说明 npx + registry 都正常）"

say "6. 看 MCP 表结构（找 browser 的启动命令）"
APP=/opt/artex
cd "$APP" || exit 1
PGPASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$PGPASS"
psql -h 127.0.0.1 -U artex -d artex -tAc \
  "select table_name from information_schema.tables where table_schema='public' and table_name ilike '%mcp%'" 2>&1

echo
echo "  表里的内容（尝试两种可能的结构）："
psql -h 127.0.0.1 -U artex -d artex -c "select * from mcp limit 5" 2>&1 | head -12
