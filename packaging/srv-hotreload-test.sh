#!/bin/bash
# 一次性跑完：清理 → 启动 → 启用 → 验证 hot reload
exec 2>&1
set -uo pipefail

pkill -f 'pt-data/tools/mihomo' 2>/dev/null
pkill -f 'artex-pooltest' 2>/dev/null
sleep 3

P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' /opt/artex/config.json | head -1)
export ARTEX_PG_DSN="postgres://artex:${P}@127.0.0.1:5432/artex_ptest?sslmode=disable"

setsid /tmp/artex-pooltest -addr 127.0.0.1:8799 -data /tmp/pt-data </dev/null >/tmp/pt.log 2>&1 &
sleep 12
echo "8799_listen=$(ss -lnt 2>/dev/null | grep -c ':8799')"

LB=/tmp/pl3.json
printf '%s' '{"username":"ARTEX","password":"PoolTest123!"}' > "$LB"
TOK=$(curl -s --max-time 15 -X POST "http://127.0.0.1:8799/api/auth/login" -H 'Content-Type: application/json' --data-binary @"$LB" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
if [ -z "$TOK" ]; then
  TOK=$(curl -s --max-time 15 -X POST "http://127.0.0.1:8799/api/auth/init" -H 'Content-Type: application/json' --data-binary @"$LB" 2>/dev/null | sed -n 's/.*"token":"\([^"]*\)".*/\1/p')
fi
rm -f "$LB"
echo "token_len=${#TOK}"
[ -z "$TOK" ] && exit 1
echo "$TOK" > /tmp/pt-token.txt

echo "--- enable ---"
curl -s --max-time 120 -X POST "http://127.0.0.1:8799/api/proxy-pool/enable" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{}' | head -c 200
echo
sleep 8

echo -n "exit_before="
curl -s --max-time 30 -x http://127.0.0.1:17890 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'
echo

echo "--- rotate-sid (hot reload) ---"
T0=$(date +%s%N)
curl -s --max-time 60 -X POST "http://127.0.0.1:8799/api/proxy-pool/gateway/rotate-sid" \
  -H "Authorization: Bearer $TOK" -H 'Content-Type: application/json' -d '{}' | head -c 250
T1=$(date +%s%N)
echo
echo "rotate_ms=$(( (T1-T0)/1000000 ))"
sleep 4
echo -n "exit_after="
curl -s --max-time 30 -x http://127.0.0.1:17890 https://ipv4.icanhazip.com 2>/dev/null | tr -d '\n'
echo

echo "--- mihomo 进程是否连续（PID 没变=没重启）---"
pgrep -f 'pt-data/tools/mihomo' | head -1
