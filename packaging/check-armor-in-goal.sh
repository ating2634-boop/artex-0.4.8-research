#!/bin/bash
# 查任务 goal 里有没有破甲文本
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 1. 当前破甲配置 ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c \
  "select key || ' = ' || left(replace(value, chr(10), ' '), 60) from settings where key like 'armor%' order by key" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 2. armor_prompt 的长度和开头 ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c \
  "select '长度=' || length(value) || ' 开头=' || left(replace(value, chr(10), ' '), 80) from settings where key='armor_prompt'" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 3. 所有任务的 goal 里有没有「运营方配置」 ==="
psql -h 127.0.0.1 -U artex -d artex -t -A -F ' | ' -c \
  "select id,
          length(goal) as goal_len,
          case when goal like '%运营方配置%' then '有破甲' else '无破甲' end,
          case when goal like '%50off%' then '50off' else '' end,
          left(replace(replace(goal, chr(10), ' '), chr(13), ''), 60)
   from tasks order by id" 2>/dev/null | sed 's/^/  /'

echo
echo "=== 4. 50off 那个任务的 goal 尾部（看破甲是否拼在末尾）==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c \
  "select right(replace(replace(goal, chr(10), ' ¶ '), chr(13), ''), 600) from tasks where goal like '%50off%' limit 1" 2>/dev/null | sed 's/^/  /'
