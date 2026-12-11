#!/bin/bash
# 查看 / 重置 ARTEX 账号
APP=/opt/artex
cd "$APP" || exit 1

PGPASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$PGPASS"

echo "=== users 表 ==="
psql -h 127.0.0.1 -U artex -d artex -c "select id, username, length(password_hash) as hash_len, created_at from users order by id" 2>&1 | head -15

echo
echo "=== 有没有 settings 里的初始密码痕迹 ==="
psql -h 127.0.0.1 -U artex -d artex -tAc "select key, left(value, 40) from settings where key ilike '%pass%' or key ilike '%admin%' or key ilike '%user%'" 2>&1 | head -10

echo
echo "=== 表总数 / 关键表 ==="
psql -h 127.0.0.1 -U artex -d artex -tAc "select count(*) from information_schema.tables where table_schema='public'"
