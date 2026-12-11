#!/bin/bash
# 收窄 ARTEX 服务器的公网暴露面（只动防火墙，不杀进程、不断任务）。
#
# 背景（2026-11-01 排查）：
#   iptables INPUT 策略是 ACCEPT 且无任何规则，导致渗透测试期间起的 70+ 个
#   靶场 / OOB 监听全部直接对公网可达，大多几行 python 代码、无鉴权。
#
# 处置（YG 决定：只关公网暴露、保留服务、不改口令）：
#   采用**黑名单**而不是白名单 —— 因为很多端口是 OOB 回连用的，白名单一旦漏项
#   就会让正在跑的渗透任务收不到回连，代价比"少关几个"大得多。
#   只 DROP 明确没有对外价值的那一批（本地解析/代理/转发/已被取代的）。
#
# 保留对外（不动）：
#   22 SSH         8443 nginx→ARTEX        8787 artex 本体
#   7000 frps      全部 OOB 回连端口（srv.py/oob.py/lg.py/socat 等）
#   53 DNS（被 OOB 占用）  80
set -uo pipefail

BACKUP=/root/fw-backup-$(date +%Y%m%d-%H%M%S).rules
echo "═══ 0. 备份当前规则 ═══"
iptables-save > "$BACKUP" 2>/dev/null && echo "  ✓ $BACKUP" || echo "  ! 备份失败"

echo
echo "═══ 1. 建 ARTEX_DENY 链：只放明确该关的端口 ═══"
iptables -N ARTEX_DENY 2>/dev/null || iptables -F ARTEX_DENY

# px5d SOCKS5（有认证，但没必要对公网）+ tor 的本地代理类 + socat 转发类
# 这些都是"本机内部用"的，从公网进来只有被滥用的份。
DENY="1080 9050 19446 19499 24501 24502 24503 8899 11389 11390 11391 44791 44741 44742"

for p in $DENY; do
    iptables -A ARTEX_DENY -p tcp --dport "$p" -j DROP
done
echo "  已设 DROP：$DENY"

echo
echo "═══ 2. 挂到 INPUT 最前 ═══"
while iptables -C INPUT -j ARTEX_DENY 2>/dev/null; do
    iptables -D INPUT -j ARTEX_DENY
done
iptables -I INPUT 1 -j ARTEX_DENY
echo "  ✓ 已插入 INPUT 第 1 条"

echo
echo "═══ 3. 验证：被关的应不通，保留的应通 ═══"
echo "  应已封堵（期望 ✗）："
for p in 1080 19446 8899; do
    timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null \
        && echo "    :$p ✗ 仍通（规则未生效）" || echo "    :$p ✓ 已封"
done
echo "  应保留（期望 ✓）："
for p in 22 8443 8787 7000; do
    timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null \
        && echo "    :$p ✓ 通" || echo "    :$p ✗ 意外不通"
done
echo "  OOB 抽查（应保留）："
for p in 9000 4444 1389 8888 19090; do
    timeout 2 bash -c "exec 3<>/dev/tcp/127.0.0.1/$p" 2>/dev/null \
        && echo "    :$p ✓ 通" || echo "    :$p ✗ 不通"
done

echo
echo "═══ 4. 持久化 ═══"
mkdir -p /etc/iptables
iptables-save > /etc/iptables/rules.v4 && echo "  ✓ /etc/iptables/rules.v4"
# 确保重启后自动恢复
if [ -x /etc/init.d/netfilter-persistent ]; then
    update-rc.d netfilter-persistent defaults >/dev/null 2>&1
fi
if ! dpkg -l iptables-persistent 2>/dev/null | grep -q '^ii'; then
    echo "  ! 未装 iptables-persistent，重启后规则可能丢失"
    echo "    需要持久化就装：DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent"
fi

echo
echo "  回滚：iptables-restore < $BACKUP"
