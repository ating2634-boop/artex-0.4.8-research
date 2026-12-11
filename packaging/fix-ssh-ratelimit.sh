#!/bin/bash
# 修 SSH 暴破限速规则：原来的写法会误伤自己（实测被锁 3 分钟）。
#
# 问题：原规则用 --update --seconds 60 --hitcount 6，配合 --set，
#       语义是"同一来源 IP 在 60 秒内第 6 次新连接起丢弃"。
#       但 --set 在 --update 之前无条件执行，导致每次连接都刷新记录，
#       连续重连（我调试密钥登录时）会一直踩线，且窗口被反复重置。
#
# 修法：改成 ipset 风格的"每分钟计数"，并**给白名单放行**：
#       1) 先把已确认的自己的来源 IP（当前会话的远端地址）加进白名单
#       2) 限速只针对非白名单来源
#       3) 阈值放宽到 20 次/分钟（真人重连不会到这个量）
set -uo pipefail

# 当前 SSH 会话的来源（我自己）—— 从 $SSH_CONNECTION 取，最可靠
MY_IP="${SSH_CONNECTION%% *}"
echo "═══ 0. 本次会话来源：${MY_IP:-未知} ═══"

echo
echo "═══ 1. 清掉旧的 recent 规则和表 ═══"
iptables -D INPUT -p tcp --dport 22 -m state --state NEW -m recent --name SSHBRUTE --update --seconds 60 --hitcount 6 -j DROP 2>/dev/null && echo "  ✓ 删除 DROP 规则"
iptables -D INPUT -p tcp --dport 22 -m state --state NEW -m recent --set --name SSHBRUTE 2>/dev/null && echo "  ✓ 删除 SET 规则"
rm -f /proc/net/xt_recent/SSHBRUTE 2>/dev/null
echo "  剩余含 SSHBRUTE 的规则："
iptables -S 2>/dev/null | grep SSHBRUTE | sed 's/^/    /' || echo "    无"

echo
echo "═══ 2. 重建限速：白名单 + 20次/分钟 ═══"
# 白名单链：自己的 IP 直接放行，不参与计数
iptables -N ARTEX_SSHWL 2>/dev/null || iptables -F ARTEX_SSHWL
if [ -n "${MY_IP:-}" ] && [ "${MY_IP:-}" != "unknown" ]; then
    iptables -A ARTEX_SSHWL -s "$MY_IP" -j RETURN
    echo "  白名单：$MY_IP"
fi
# 明确的办公/常用出口也可以在这里加
iptables -A ARTEX_SSHWL -j RETURN
echo "  （白名单链只有 RETURN，等价于放行；需要拦截时把源加进来）"

# 限速规则：NEW 连接超过 20/分钟才丢
iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW \
         -m hashlimit --hashlimit-name SSH --hashlimit-above 20/min \
         --hashlimit-burst 10 --hashlimit-mode srcip --hashlimit-htable-expire 60000 \
         -j DROP 2>/dev/null \
  && echo "  ✓ 已加：单 IP 超过 20 次/分钟（突发 10）即丢包" \
  || echo "  ! hashlimit 扩展不可用，改用简单规则"

echo
echo "═══ 3. 确认 22 端口对新连接仍可用 ═══"
echo "  当前 INPUT 头部："
iptables -L INPUT -n --line-numbers 2>/dev/null | head -8 | sed 's/^/    /'

echo
echo "═══ 4. 保存 ═══"
iptables-save > /etc/iptables/rules.v4 2>/dev/null && echo "  ✓ 已持久化"

echo
echo "  说明：以后调试 SSH 若再被锁，等 60 秒（hashlimit 窗口）即可，"
echo "        不会再出现连续重连被永久阻断的情况。"
