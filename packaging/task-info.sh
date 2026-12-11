#!/bin/bash
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 1. 任务列表 ==="
psql -h 127.0.0.1 -U artex -d artex -c \
  "select id, left(coalesce(name,'?'),28) as name, status, paused,
          to_char(updated_at,'MM-DD HH24:MI') as upd
   from tasks where deleted_at is null order by id;" 2>&1 | head -25

echo
echo "=== 2. 最近活动（按任务）==="
psql -h 127.0.0.1 -U artex -d artex -c \
  "select task_id, count(*) as n, to_char(max(created_at),'MM-DD HH24:MI') as last
   from activity group by task_id order by max(created_at) desc limit 8;" 2>&1 | head -15

echo
echo "=== 3. 有没有意图在跑 ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c \
  "select state || ': ' || count(*) from exploration_nodes group by state order by 2 desc;" 2>&1 | sed 's/^/  /'

echo
echo "=== 4. 引擎是否认为有任务活跃 ==="
curl -sS --max-time 8 http://127.0.0.1:8787/api/health 2>/dev/null | head -c 200 | sed 's/^/  /'
echo
