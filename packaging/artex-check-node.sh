#!/bin/bash
# 排查 browser MCP 启动失败：npx 不存在
APP=/opt/artex
cd "$APP" || exit 1

echo "=== 1. node / npm / npx 有没有 ==="
for c in node npm npx; do
  p=$(command -v $c 2>/dev/null)
  if [ -n "$p" ]; then
    echo "  $c -> $p ($($c --version 2>&1 | head -1))"
  else
    echo "  $c -> 没有"
  fi
done

echo
echo "=== 2. MCP 配置里的 browser ==="
PGPASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
PGPASSWORD="$PGPASS" psql -h 127.0.0.1 -U artex -d artex -tAc \
  "select key || ' :: ' || coalesce(command,'') || ' ' || coalesce(args::text,'') from mcp_servers order by key" 2>&1 | head -20

echo
echo "=== 3. 日志里的 MCP 报错 ==="
grep -iE 'mcp|browser|npx' data/artex-err.log 2>/dev/null | tail -12 | sed 's/^/  /'

echo
echo "=== 4. 已装的 node 相关包 ==="
dpkg -l 2>/dev/null | grep -iE 'nodejs|npm' | head -5

echo
echo "=== 5. 网络能否访问 NodeSource ==="
curl -sS --max-time 10 -o /dev/null -w "  nodesource: %{http_code}\n" https://deb.nodesource.com/setup_20.x 2>&1
curl -sS --max-time 10 -o /dev/null -w "  淘宝镜像: %{http_code}\n" https://npmmirror.com/mirrors/node/ 2>&1
