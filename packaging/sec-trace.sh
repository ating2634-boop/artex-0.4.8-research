#!/bin/bash
# 查 1080 / tor 是谁拉起来的、有没有 watchdog 或 systemd 单元在守护
set -uo pipefail

echo "═══ 1. 当前 1080 归属 ═══"
ss -lntp 2>/dev/null | grep ':1080' || echo "  无"

PID=$(ss -lntp 2>/dev/null | grep ':1080' | grep -oP 'pid=\K[0-9]+' | head -1)
if [ -n "${PID:-}" ]; then
    echo "  PID=$PID"
    echo "  cmd: $(tr '\0' ' ' < /proc/$PID/cmdline 2>/dev/null)"
    PPID=$(awk '/^PPid:/{print $2}' /proc/$PID/status 2>/dev/null)
    echo "  父进程 PPID=$PPID"
    echo "  父 cmd: $(tr '\0' ' ' < /proc/$PPID/cmdline 2>/dev/null | head -c 200)"
    echo "  start: $(ps -o lstart= -p $PID 2>/dev/null)"
fi

echo
echo "═══ 2. 有没有 systemd 单元在管 tor / px5d ═══"
systemctl list-units --all --no-pager 2>/dev/null | grep -iE 'tor|px5|socks' || echo "  无相关 unit"
echo "  ---"
systemctl list-unit-files --no-pager 2>/dev/null | grep -iE 'tor|px5|socks' || echo "  无相关 unit file"

echo
echo "═══ 3. cron / at 里有没有重启逻辑 ═══"
for u in root; do
    crontab -l -u $u 2>/dev/null | grep -vE '^\s*#' | grep -iE 'tor|px5|1080|srv' || echo "  $u 的 crontab 无相关"
done
echo "  /etc/cron.* :"
grep -rls 'tor\|px5d\|1080' /etc/cron.d /etc/cron.daily /etc/cron.hourly /etc/crontab 2>/dev/null || echo "    无"

echo
echo "═══ 4. tor 进程详情 ═══"
pgrep -a tor 2>/dev/null | head -5 || echo "  无 tor"

echo
echo "═══ 5. 找 px5d / tor 的启动脚本 ═══"
ls -la /usr/local/bin/px5d.py 2>/dev/null
find /root /opt /tmp /etc -maxdepth 3 -name '*px5*' -o -maxdepth 3 -name '*torrc*' 2>/dev/null | head -10
