#!/bin/bash
# 导出服务器上的 prompt 到文件，供本地 diff
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

mkdir -p /opt/artex/prompt-dump
for k in worker worker.intranet exploit planner pentest; do
  psql -h 127.0.0.1 -U artex -d artex -t -A -c \
    "select p.template_text from agents a join agent_prompts p on p.id=a.current_prompt_id where a.key='$k'" \
    2>/dev/null > "/opt/artex/prompt-dump/$k.txt"
  printf "  %-16s %s 字节\n" "$k" "$(stat -c %s "/opt/artex/prompt-dump/$k.txt")"
done

echo
echo "=== worker 的头 5 行 / 尾 5 行 ==="
head -5 /opt/artex/prompt-dump/worker.txt | sed 's/^/  H| /'
echo "  ..."
tail -5 /opt/artex/prompt-dump/worker.txt | sed 's/^/  T| /'
