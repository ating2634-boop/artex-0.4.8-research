#!/bin/bash
# 止血：清掉堆积的 playwright-mcp 进程，只留最新的一两组
set -uo pipefail

echo "=== 清理前 ==="
free -m | head -2 | sed 's/^/  /'
N=$(ps -eo cmd 2>/dev/null | grep -c 'npm exec @playwright/mcp')
echo "  npm exec 组数: $N"

# 按启动时间排序（etime 越小的越新），保留最新的 2 组，其余全杀
# 做法：取所有 node playwright-mcp 的 PID，按 /proc/PID/stat 的启动时间排
echo
echo "=== 按启动时间列出所有 playwright 相关 PID ==="
ALL=$(ps -eo pid,etimes,cmd 2>/dev/null | grep -E 'npm exec @playwright/mcp|node .*playwright-mcp|sh -c playwright-mcp' | grep -v grep | sort -k2 -rn)
echo "$ALL" | awk '{printf "  PID %-8s 运行 %-8ss  %s\n", $1, $2, substr($0, index($0,$3), 60)}' | head -20

# 找出所有 node playwright-mcp 的 PID，按运行时长降序，跳过最新的 2 个
NODEPIDS=$(ps -eo pid,etimes,cmd 2>/dev/null | grep 'node .*playwright-mcp' | grep -v grep | sort -k2 -rn | awk '{print $1}')
KEEP=$(echo "$NODEPIDS" | head -2)
KILL=$(echo "$NODEPIDS" | tail -n +3)

echo
echo "=== 保留（最新的 2 组）==="
for p in $KEEP; do echo "  PID $p  $(ps -o etimes= -p $p 2>/dev/null | tr -d ' ')s"; done

echo
echo "=== 杀掉 ==="
CNT=0
for p in $KILL; do
  # 杀 node 父进程前，先杀掉它的 npm/sh 父链（避免它们重启 node）
  PPID_=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  GPPID=$(ps -o ppid= -p "$PPID_" 2>/dev/null | tr -d ' ')
  for x in "$GPPID" "$PPID_" "$p"; do
    [ -n "$x" ] && [ "$x" != "1" ] && kill -9 "$x" 2>/dev/null && CNT=$((CNT+1))
  done
done
echo "  发了 $CNT 个 kill"

sleep 3

echo
echo "=== 清理后 ==="
free -m | head -2 | sed 's/^/  /'
N2=$(ps -eo cmd 2>/dev/null | grep -c 'npm exec @playwright/mcp')
echo "  npm exec 组数: $N2"
echo "  ARTEX 主进程: $(ps -eo rss,cmd | grep '/opt/artex/artex -addr' | grep -v grep | awk '{printf "%.0f MB", $1/1024}')"

echo
echo "=== 8787 响应（清完再测）==="
for i in 1 2 3; do
  T=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code} %{time_total}s' http://127.0.0.1:8787/ 2>&1)
  echo "  第 $i 次: $T"
done
