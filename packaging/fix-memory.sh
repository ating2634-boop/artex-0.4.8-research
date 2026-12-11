#!/bin/bash
# 1) 加 swap（4 GB，防 OOM）
# 2) 装定时清理：playwright-mcp 组数超阈值就杀最老的
set -uo pipefail

echo "=== 1. 加 swap ==="
if swapon --show 2>/dev/null | grep -q swapfile; then
  echo "  swap 已存在："
  swapon --show | sed 's/^/    /'
else
  if [ -f /swapfile ]; then
    echo "  /swapfile 已在但没启用，启用"
    swapon /swapfile 2>&1 | sed 's/^/    /'
  else
    echo "  创建 4 GB swapfile…"
    fallocate -l 4G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=4096 status=none
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null 2>&1
    swapon /swapfile
  fi
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  # swappiness 调低：只在真撑不住时才用 swap，别让热数据进盘
  sysctl -w vm.swappiness=10 >/dev/null 2>&1
  grep -q '^vm.swappiness' /etc/sysctl.conf || echo 'vm.swappiness=10' >> /etc/sysctl.conf
  echo "  ✓ swap 已启用"
  free -m | sed 's/^/  /'
fi

echo
echo "=== 2. 写清理脚本 ==="
cat > /opt/artex/reap-playwright.sh <<'REAP'
#!/bin/bash
# playwright-mcp 进程回收。
#
# 背景：ARTEX 每次装配 browser MCP 会起一组 npx → sh → node（三层），
# 装配结束后 agent 侧有 defer cleanup() + mcpx.Close()（Kill 进程组），
# 但实测仍有残留堆积（2026-10-30 那天堆到 18 组、1.4 GB，把 4 GB 内存吃光，
# 8787 响应从 0.03s 掉到超时）。这个脚本做兜底：
#   组数 > MAX 时，按启动时间杀最老的，保留最新的 KEEP 组。
MAX=${MAX:-4}      # 超过这个组数就动手
KEEP=${KEEP:-2}    # 保留最新的几组

mapfile -t PIDS < <(ps -eo pid,etimes,cmd 2>/dev/null \
  | grep 'node .*playwright-mcp' | grep -v grep \
  | sort -k2 -rn | awk '{print $1}')

N=${#PIDS[@]}
if [ "$N" -le "$MAX" ]; then
  exit 0
fi

LOG=/opt/artex/data/reap.log
echo "[$(date '+%F %T')] playwright 组数 $N > $MAX，开始回收" >> "$LOG"

KILLED=0
for p in "${PIDS[@]:$KEEP}"; do
  PP=$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')
  GPP=$(ps -o ppid= -p "$PP" 2>/dev/null | tr -d ' ')
  for x in "$GPP" "$PP" "$p"; do
    if [ -n "$x" ] && [ "$x" != "1" ] && [ "$x" != "0" ]; then
      kill -9 "$x" 2>/dev/null && KILLED=$((KILLED+1))
    fi
  done
done

sleep 2
N2=$(ps -eo cmd 2>/dev/null | grep -c 'node .*playwright-mcp')
AV=$(free -m | awk '/^Mem:/{print $7}')
echo "[$(date '+%F %T')] 发了 $KILLED 个 kill，组数 $N → $N2，可用内存 ${AV} MB" >> "$LOG"
REAP
chmod +x /opt/artex/reap-playwright.sh
echo "  ✓ /opt/artex/reap-playwright.sh"

echo
echo "=== 3. 装定时任务（每 15 分钟）==="
CRON='*/15 * * * * /opt/artex/reap-playwright.sh'
if crontab -l 2>/dev/null | grep -q 'reap-playwright'; then
  echo "  已存在"
else
  (crontab -l 2>/dev/null; echo "$CRON") | crontab -
  echo "  ✓ 已加"
fi
crontab -l 2>/dev/null | grep reap | sed 's/^/    /'

echo
echo "=== 4. 先手动跑一次 ==="
bash /opt/artex/reap-playwright.sh
echo "  当前组数: $(ps -eo cmd 2>/dev/null | grep -c 'node .*playwright-mcp')"

echo
echo "=== 5. 最终状态 ==="
free -m | sed 's/^/  /'
echo
echo "  8787 响应："
for i in 1 2 3; do
  T=$(curl -sS --max-time 10 -o /dev/null -w '%{http_code} %{time_total}s' http://127.0.0.1:8787/ 2>&1)
  echo "    第 $i 次: $T"
done
echo
echo "  8443 响应："
for i in 1 2; do
  T=$(curl -sk --max-time 10 -o /dev/null -w '%{http_code} %{time_total}s' https://127.0.0.1:8443/ 2>&1)
  echo "    第 $i 次: $T"
done
