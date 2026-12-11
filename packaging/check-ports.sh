#!/bin/bash
# 检查端口占用与可用性
echo "=== 443 占用详情 ==="
ss -tlnp 2>/dev/null | grep ':443 '
echo
echo "=== 80 占用详情 ==="
ss -tlnp 2>/dev/null | grep ':80 '
echo
echo "=== 常见 HTTPS 端口 ==="
for p in 443 8443 9443 10443 4443; do
  if ss -tln 2>/dev/null | grep -q ":$p "; then
    echo "  $p: 占用"
  else
    echo "  $p: 空闲"
  fi
done

echo
echo "=== nginx / certbot 是否可用 ==="
command -v nginx >/dev/null 2>&1 && nginx -v 2>&1 || echo "  nginx: 未安装"
command -v certbot >/dev/null 2>&1 && certbot --version 2>&1 || echo "  certbot: 未安装"

echo
echo "=== 现有证书 ==="
ls -la /etc/ssl/certs/*.pem /etc/letsencrypt/live/ 2>/dev/null | head -8

echo
echo "=== cloudflared 版本（可能用它做 HTTPS 隧道）==="
command -v cloudflared >/dev/null 2>&1 && cloudflared --version 2>&1 || ls -la /tmp/cloudflared 2>/dev/null
