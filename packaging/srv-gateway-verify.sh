#!/bin/bash
# 启用网关型代理池，验证 mihomo 能出网 + 换 IP
set -uo pipefail

TOK=$(cat /tmp/pt-token.txt)
B="http://127.0.0.1:8799"

echo "=== 1. 启用 ==="
curl -s --max-time 120 -X POST "$B/api/proxy-pool/enable" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{}' | head -c 300
echo
sleep 8

echo
echo "=== 2. mihomo 状态 ==="
ss -lnt 2>/dev/null | grep -E ':1789[01]' | sed 's/^/  /'
grep -iE 'error|fatal|invalid' /tmp/pt-data/proxy-pool/*.log 2>/dev/null | head -3

echo
echo "=== 3. 状态（含出口 IP）==="
curl -s --max-time 60 "$B/api/proxy-pool?probe=1" -H "Authorization: Bearer $TOK" | python3 -c "
import json,sys
d=json.load(sys.stdin)
print('  kind=%s enabled=%s running=%s' % (d.get('kind'), d.get('enabled'), d.get('mihomo_running')))
print('  nodes=%d  current=%s' % (len(d.get('nodes') or []), d.get('current_node')))
print('  exit_ip=%s' % (d.get('exit_ip') or '(空)'))
print('  exit_error=%s' % (d.get('exit_error') or '(无)'))
print('  skipped=%s' % (d.get('skipped') or '(无)'))
" 2>&1

echo
echo "=== 4. 通过代理池实际出网 ==="
echo -n "  直连 IP:      "
curl -s --max-time 15 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'; echo
echo -n "  走 17890:     "
curl -s --max-time 30 -x http://127.0.0.1:17890 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'; echo

echo
echo "=== 5. 换节点后再测（应换 IP）==="
curl -s --max-time 120 -X POST "$B/api/proxy-pool/rotate" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{}' | head -c 150
echo
sleep 5
echo -n "  换后 走 17890: "
curl -s --max-time 30 -x http://127.0.0.1:17890 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'; echo

echo
echo "=== 6. 换 sid 后再测（同一节点新 IP）==="
curl -s --max-time 120 -X POST "$B/api/proxy-pool/gateway/rotate-sid" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{}' | head -c 200
echo
sleep 5
echo -n "  换 sid 后:     "
curl -s --max-time 30 -x http://127.0.0.1:17890 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'; echo
