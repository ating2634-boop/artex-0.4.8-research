#!/bin/bash
APP=/opt/artex
cd "$APP" || exit 1
P=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
export PGPASSWORD="$P"

echo "=== 数据量（这些是真实任务记录，不是垃圾）==="
for t in tasks findings assets intents sessions; do
  N=$(psql -h 127.0.0.1 -U artex -d artex -tAc "select count(*) from $t" 2>/dev/null | tr -d ' ')
  [ -n "$N" ] && printf "  %-12s %s 条\n" "$t" "$N"
done

echo
echo "=== 流量抓包（涨得最快的地方）==="
du -sh data/traffic-tasks/*/ 2>/dev/null | sort -rh | head -8

echo
echo "=== 任务工作目录 ==="
du -sh data/tasks/*/ 2>/dev/null | sort -rh | head -8

echo
echo "=== 磁盘现状 ==="
df -h / | tail -1
echo "  /opt/artex = $(du -sh . | cut -f1)"
echo
echo "=== ARTEX 自带的清理入口 ==="
echo "  面板：系统 → 垃圾清理（/system/cleanup）"
echo "  只清临时文件，不动任务数据"
echo
echo "=== 手动清流量（跑完的任务）==="
cat <<'EOF'
  # 看哪些任务占地方
  du -sh data/traffic-tasks/*/

  # 删某个任务的流量（先确认 task id 对应哪个任务）
  rm -rf data/traffic-tasks/<task_id>

  # 删任务工作目录（下载的样本、日志、证据）
  rm -rf data/tasks/<task_id>
EOF
