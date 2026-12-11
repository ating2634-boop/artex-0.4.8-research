#!/bin/bash
# 在服务器上准备代理池端到端测试环境
set -uo pipefail

echo "=== 1. 现有数据库 ==="
su postgres -c "cd /tmp && psql -t -A -c \"select datname from pg_database order by 1\"" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 2. 建临时库 artex_ptest ==="
su postgres -c "cd /tmp && psql -q -c 'DROP DATABASE IF EXISTS artex_ptest'" 2>&1 | tail -1
su postgres -c "cd /tmp && psql -q -c 'CREATE DATABASE artex_ptest OWNER artex'" 2>&1 | tail -1
su postgres -c "cd /tmp && psql -t -A -c \"select 'created: ' || datname from pg_database where datname='artex_ptest'\"" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 3. 二进制 ==="
ls -la /tmp/artex-pooltest 2>/dev/null | awk '{print "  " $5 " 字节"}'

echo
echo "=== 4. 起测试实例（端口 8799，独立 data 目录）==="
pkill -f 'artex-pooltest' 2>/dev/null
sleep 1
mkdir -p /tmp/pt-data
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' /opt/artex/config.json | head -1)
export ARTEX_PG_DSN="postgres://artex:${P}@127.0.0.1:5432/artex_ptest?sslmode=disable"
export DSH_HOME=/tmp/pt-data
nohup /tmp/artex-pooltest -addr 127.0.0.1:8799 -data /tmp/pt-data > /tmp/pt.log 2>&1 &
sleep 10
echo "  8799: $(ss -lnt 2>/dev/null | grep -c ':8799')"
echo "  日志尾部:"
tail -4 /tmp/pt.log | sed 's/^/    /'
