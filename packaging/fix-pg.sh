#!/bin/bash
# 启动 PostgreSQL 并查明 16:26 崩溃的原因
set -uo pipefail

echo "=== 1. PG 服务单元 ==="
systemctl list-units 'postgresql*' --no-pager 2>/dev/null | head -8 | sed 's/^/  /'

echo
echo "=== 2. 启动 ==="
if systemctl start postgresql@13-main 2>/dev/null; then
  echo "  用 postgresql@13-main 启动成功"
elif pg_ctlcluster 13 main start 2>&1; then
  echo "  用 pg_ctlcluster 启动成功"
else
  echo "  两种方式都失败，看日志"
fi

sleep 5
echo
echo "=== 3. 验证 ==="
pg_isready -h 127.0.0.1 2>&1 | sed 's/^/  /'
systemctl is-active postgresql@13-main 2>/dev/null | sed 's/^/  postgresql@13-main: /'
ps -ef | grep '[p]ostgres' | head -3 | sed 's/^/  /'

echo
echo "=== 4. 能连上吗 ==="
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' /opt/artex/config.json | head -1)
PGPASSWORD="$P" psql -h 127.0.0.1 -U artex -d artex -t -A -c "select 'ok tasks=' || count(*) from tasks" 2>&1 | sed 's/^/  /'

echo
echo "=== 5. 崩溃前发生了什么（16:20-16:27 的日志）==="
grep -E '2026-10-30 16:2[0-7]' /var/log/postgresql/postgresql-13-main.log 2>/dev/null | grep -vE 'terminating connection|has commanded|In a moment' | head -20 | sed 's/^/  /'

echo
echo "=== 6. 有没有 OOM killer 干掉 postgres ==="
dmesg 2>/dev/null | grep -iE 'oom|killed process' | tail -5 | sed 's/^/  /'
if ! dmesg 2>/dev/null | grep -qi 'out of memory'; then echo "  （dmesg 里没有 OOM 记录）"; fi
journalctl -k --since '2026-10-30 16:20' --until '2026-10-30 16:30' 2>/dev/null | grep -iE 'oom|killed' | head -5 | sed 's/^/  /'

echo
echo "=== 7. 磁盘当时够不够 ==="
df -h / | tail -1 | sed 's/^/  /'
echo "  PG 数据目录:"
du -sh /var/lib/postgresql/13/main 2>/dev/null | sed 's/^/    /'

echo
echo "=== 8. 重启 artex ==="
systemctl restart artex
sleep 8
systemctl is-active artex | sed 's/^/  artex: /'

echo
echo "=== 9. 端到端 ==="
GATE=$(cat /opt/artex/data/gate.path)
curl -sS --max-time 8 -o /dev/null -w "  8787: %{http_code} %{time_total}s\n" "http://127.0.0.1:8787$GATE" 2>&1
curl -sk --max-time 8 -o /dev/null -w "  8443: %{http_code} %{time_total}s\n" "https://127.0.0.1:8443$GATE" 2>&1
