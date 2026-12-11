#!/bin/bash
# 停任务前先看清：哪些真在跑，哪些是僵尸
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 1. 所有未删除的任务 ==="
psql -h 127.0.0.1 -U artex -d artex -q -F ' | ' -A -c "
select t.id,
       left(coalesce(nullif(t.name,''),'(无名)'),26) as name,
       t.status,
       t.paused,
       to_char(t.updated_at, 'MM-DD HH24:MI') as updated,
       round(extract(epoch from (now() - t.updated_at))/3600, 1) as idle_h,
       coalesce((select count(*) from assets a where t.id = any(a.task_ids)), 0) as assets
from tasks t
where t.deleted_at is null
order by t.id;" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 2. 哪些任务最近 30 分钟还有活动 ==="
psql -h 127.0.0.1 -U artex -d artex -q -F ' | ' -A -c "
select task_id,
       count(*) as acts,
       to_char(max(created_at), 'MM-DD HH24:MI') as last_act,
       round(extract(epoch from (now() - max(created_at)))/60) as idle_min
from activity
where created_at > now() - interval '2 hours'
group by task_id order by max(created_at) desc limit 10;" 2>/dev/null | sed 's/^/  /'
if [ -z "$(psql -h 127.0.0.1 -U artex -d artex -t -A -c "select 1 from activity where created_at > now() - interval '2 hours' limit 1" 2>/dev/null)" ]; then
  echo "  （最近 2 小时没有活动记录）"
fi

echo
echo "=== 3. 每个任务的流量大小（清理顺序参考）==="
du -sh data/traffic-tasks/*/ 2>/dev/null | sort -rh | head -8 | sed 's/^/  /'

echo
echo "=== 4. 现在有 artex 相关的 worker 进程吗 ==="
ps -ef | grep -E '[a]rtex|[p]laywright-mcp|[f]fuf|[n]uclei' | grep -v grep | awk '{printf "  %s %s %s\n", $2, $7, substr($0, index($0,$8), 70)}' | head -10

echo
echo "=== 5. 磁盘与内存 ==="
df -h / | tail -1 | sed 's/^/  /'
free -m | head -2 | sed 's/^/  /'
