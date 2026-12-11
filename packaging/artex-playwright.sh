#!/bin/bash
# 预拉 @playwright/mcp + 下载 Chromium，让 browser MCP 首次启动不用等
set -uo pipefail
export PATH=/usr/local/bin:$PATH

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

say "1. 确认 node 环境"
echo "  node $(node --version)  npm $(npm --version)  npx $(npx --version)"
echo "  registry: $(npm config get registry)"

say "2. 预拉 @playwright/mcp（-y 自动确认）"
timeout 420 npx -y @playwright/mcp@latest --help 2>&1 | head -15
echo "  ---"
echo "  已缓存的包："
ls /root/.npm/_npx/*/node_modules 2>/dev/null | head -10

say "3. 装 Playwright 的 Chromium"
# 全局装一份 playwright 用来下载浏览器，避免每次 npx 都重新解析
if [ -d /opt/playwright-browsers ] && [ -n "$(ls -A /opt/playwright-browsers 2>/dev/null)" ]; then
  echo "  已有浏览器："
  ls /opt/playwright-browsers | head -5
else
  say "  创建目录并下载"
  mkdir -p /opt/playwright-browsers
  export PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers
  # Playwright 官方推荐用 CDN，国内慢；npmmirror 有镜像
  export PLAYWRIGHT_DOWNLOAD_HOST=https://cdn.npmmirror.com/binaries/playwright

  echo "  用 npx 触发下载（这会拉一个临时的 playwright 包）"
  timeout 900 npx -y playwright@latest install chromium 2>&1 | tail -20

  if [ -z "$(ls -A /opt/playwright-browsers 2>/dev/null)" ]; then
    echo "  镜像失败，换官方源重试"
    unset PLAYWRIGHT_DOWNLOAD_HOST
    timeout 900 npx -y playwright@latest install chromium 2>&1 | tail -15
  fi
  echo "  下载结果："
  du -sh /opt/playwright-browsers 2>/dev/null
  ls /opt/playwright-browsers 2>/dev/null | head -5
fi

say "4. 检查 browser-mcp-proxy.json"
if [ -f /opt/artex/data/browser-mcp-proxy.json ]; then
  cat /opt/artex/data/browser-mcp-proxy.json
else
  echo "  ! 不存在（hunter/fofa 走代理时才需要）"
fi

say "5. 手动跑一次 MCP（看它能不能起来）"
export PLAYWRIGHT_BROWSERS_PATH=/opt/playwright-browsers
export NODE_EXTRA_CA_CERTS=/opt/artex/data/traffic/_ca/mitmproxy-ca-cert.pem
cd /opt/artex
timeout 60 npx -y @playwright/mcp@latest --headless --config /opt/artex/data/browser-mcp-proxy.json --help 2>&1 | head -20
echo "  退出码: $?"

say "6. 重启 ARTEX，让 MCP 重新装配"
systemctl restart artex
sleep 12
systemctl is-active artex
echo
echo "  --- MCP 相关日志 ---"
grep -iE 'mcp|browser|npx' /opt/artex/data/artex-err.log 2>/dev/null | tail -10

say "完成"
