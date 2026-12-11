#!/bin/bash
# 在服务器上测网关型代理池（真实 CLIProxy）
set -uo pipefail

echo "=== 1. 准备 ==="
pkill -f 'artex-pooltest' 2>/dev/null; sleep 2
rm -rf /tmp/pt-data; mkdir -p /tmp/pt-data/tools/mihomo
# mihomo 从正式部署借
if [ -f /opt/artex/data/tools/mihomo/mihomo-linux-amd64 ]; then
  cp /opt/artex/data/tools/mihomo/mihomo-linux-amd64 /tmp/pt-data/tools/mihomo/ 2>/dev/null
  chmod +x /tmp/pt-data/tools/mihomo/mihomo-linux-amd64
  echo "  mihomo 已就位"
else
  echo "  ! 找不到 mihomo"
fi

echo
echo "=== 2. 起测试实例（8799，artex_ptest 库）==="
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' /opt/artex/config.json | head -1)
export ARTEX_PG_DSN="postgres://artex:${P}@127.0.0.1:5432/artex_ptest?sslmode=disable"
nohup /tmp/artex-pooltest -addr 127.0.0.1:8799 -data /tmp/pt-data > /tmp/pt.log 2>&1 &
sleep 12
echo "  8799: $(ss -lnt 2>/dev/null | grep -c ':8799')"
grep -E '版本|listening' /tmp/pt.log | head -2 | sed 's/^/    /'

echo
echo "=== 3. 初始化登录 ==="
LB=/tmp/pl.json
printf '%s' '{"username":"ARTEX","password":"PoolTest123!"}' > "$LB"
TOK=$(curl -s --max-time 15 -X POST "http://127.0.0.1:8799/api/auth/init" \
  -H 'Content-Type: application/json' --data-binary @"$LB" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
if [ -z "$TOK" ]; then
  TOK=$(curl -s --max-time 15 -X POST "http://127.0.0.1:8799/api/auth/login" \
    -H 'Content-Type: application/json' --data-binary @"$LB" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
fi
rm -f "$LB"
echo "  token: ${#TOK} 字符"
echo "$TOK" > /tmp/pt-token.txt

if [ -z "$TOK" ]; then
  echo "  ! 登录失败，后面跳过"
  exit 1
fi

echo
echo "=== 4. 配网关型代理池（CLIProxy）==="
GW=/tmp/gw.json
cat > "$GW" <<'JSON'
{
  "host": "us2.cliproxy.io",
  "port": 3010,
  "username": "aj5r1286355-region-US",
  "password": "itwgyyrd",
  "duration": 15,
  "node_count": 5,
  "scheme": "http"
}
JSON
curl -s --max-time 60 -X POST "http://127.0.0.1:8799/api/proxy-pool/gateway" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' \
  --data-binary @"$GW" | head -c 500
rm -f "$GW"
echo
