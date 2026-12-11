#!/bin/bash
cd /opt/artex || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 各 agent 当前 prompt 版本与关键内容 ==="
psql -h 127.0.0.1 -U artex -d artex -q -F ' | ' -A -c "
select a.key,
       p.version,
       length(p.template_text) as chars,
       case when p.template_text like '%收尾必须有正文%' then '有' else '无' end as body_rule,
       case when p.template_text like '%ScopeSentry%' then '有' else '-' end as ss,
       to_char(p.created_at,'MM-DD HH24:MI:SS') as created
from agents a join agent_prompts p on p.id = a.current_prompt_id
where a.key in ('planner','worker','worker.intranet','mainagent')
order by a.key;" 2>&1

echo
echo "=== planner 最新版本的尾部 200 字（确认内容真的落库）==="
psql -h 127.0.0.1 -U artex -d artex -t -A -c "
select right(template_text, 200) from agent_prompts p join agents a on a.id=p.agent_id
where a.key='planner' and p.id=a.current_prompt_id;" 2>&1 | sed 's/^/  /'

echo
echo "=== 版本历史（planner）==="
psql -h 127.0.0.1 -U artex -d artex -q -F ' | ' -A -c "
select version, length(template_text) as chars, coalesce(nullif(note,''),'-') as note,
       to_char(created_at,'MM-DD HH24:MI') as t
from agent_prompts p join agents a on a.id=p.agent_id
where a.key='planner' order by version desc limit 6;" 2>&1
