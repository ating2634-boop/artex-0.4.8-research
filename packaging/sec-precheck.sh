#!/bin/bash
# 摸清暴露面处置的前置信息：
#   1. 现有防火墙状态
#   2. 哪些监听是 OOB 回连服务（必须保留对外，否则渗透任务收不到回连）
#   3. 哪些是纯内部服务（可以只绑 127.0.0.1）
#   4. ARTEX 自己的暂存下载端点有没有把 /tmp 露出去
set -uo pipefail

echo "═══ 1. 防火墙现状 ═══"
if command -v nft >/dev/null 2>&1 && nft list ruleset 2>/dev/null | grep -q .; then
    echo "  nftables 规则："
    nft list ruleset 2>/dev/null | head -30 | sed 's/^/    /'
else
    echo "  nftables: 空或无"
fi
echo "  --- iptables ---"
iptables -L INPUT -n --line-numbers 2>/dev/null | head -15 | sed 's/^/    /' || echo "    读不到"
echo "  --- ufw ---"
ufw status 2>/dev/null | head -10 || echo "    ufw 未安装/未启用"

echo
echo "═══ 2. 各监听进程的工作目录（判断是否为 OOB 回连）═══"
ss -lntp 2>/dev/null | awk 'NR>1 && $4 !~ /^127\.0\.0\.1|^\[::1\]/ {print $4, $6}' | \
while read -r addr proc; do
    pid=$(echo "$proc" | grep -oP 'pid=\K[0-9]+' | head -1)
    [ -z "$pid" ] && continue
    cwd=$(readlink /proc/$pid/cwd 2>/dev/null)
    cmd=$(tr '\0' ' ' < /proc/$pid/cmdline 2>/dev/null | head -c 60)
    port=$(echo "$addr" | rev | cut -d: -f1 | rev)
    echo "  :$port  $cmd  [cwd=$cwd]"
done | sort -t: -k2 -n | head -80

echo
echo "═══ 3. OOB 日志里最近有没有外部回连（有=必须保留对外）═══"
for f in /root/oob/hits.log /root/listen/hits.log /tmp/oob*.log; do
    [ -f "$f" ] || continue
    echo "  $f  最后 3 条："
    tail -3 "$f" 2>/dev/null | sed 's/^/    /'
done

echo
echo "═══ 4. ARTEX 暂存下载端点会不会漏 /tmp ═══"
ls -la /opt/artex/data/staging 2>/dev/null | head -5 || echo "  无 staging 目录"
grep -rn 'staging\|stageDownload' /opt/artex/config.json 2>/dev/null | head -3
