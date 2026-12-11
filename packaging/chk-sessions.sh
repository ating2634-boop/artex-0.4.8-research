#!/bin/bash
cd /opt/artex || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 1. sessions 表实际内容 ==="
psql -h 127.0.0.1 -U artex -d artex -c "
select id, kind,
       left(coalesce(name,'(空)'), 18) as name,
       length(coalesce(remark,'')) as remark_len,
       created_by_task,
       left(replace(coalesce(remark,''), chr(10), ' '), 55) as remark_head
from sessions order by id;" 2>&1 | head -15

echo
echo "=== 2. 任务 49 的 goal ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c "
select '长度: ' || length(goal) from tasks where id=49" 2>&1
psql -h 127.0.0.1 -U artex -d artex -t -A -c "
select '前80字: ' || left(replace(goal, chr(10), ' '), 80) from tasks where id=49" 2>&1
psql -h 127.0.0.1 -U artex -d artex -t -A -c "
select '含破甲: ' || case when goal like '%运营方配置%' then '是' else '否' end from tasks where id=49" 2>&1

echo
echo "=== 3. 任务 49 状态 ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -F ' | ' -c "
select id, status, paused, to_char(created_at, 'MM-DD HH24:MI') from tasks where id=49" 2>&1

echo
echo "=== 4. 有没有别的任务也是 remark=goal ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -F ' | ' -c "
select s.id, s.created_by_task,
       length(coalesce(s.remark,'')) as remark_len,
       length(coalesce(t.goal,'')) as goal_len,
       case when s.remark = t.goal then '备注=goal' else '不同' end
from sessions s left join tasks t on t.id = s.created_by_task
order by s.id;" 2>&1
