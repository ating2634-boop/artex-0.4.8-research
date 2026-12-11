#!/bin/bash
# 安全事件隔离：踢会话、封攻击源、保留自身访问
#
# 背景（2026-11-01 02:40）：
#   - SSH 累计 64339 次 Failed password
#   - 存在陌生 root 会话：74.82.199.19（pts/0，已挂 22h43m）
#   - 历史 root 登录来自 23.154.76.203 / 129.227.235.103 / 23.248.176.116 / 188.253.123.159
#   - 自己的来源：39.144.128.131
#
# 本脚本做：踢陌生会话、封已知攻击源、记录现场。
# **不动 sshd 配置** —— 禁密码登录必须等密钥验证通过后再做，否则锁死。
set -uo pipefail

MY_IP="39.144.128.131"          # YG 自己
SUSPECT="74.82.199.19"          # 当前挂着的陌生会话
BAD_IPS="74.82.199.19 23.154.76.203 129.227.235.103 23.248.176.116 188.253.123.159"

echo "═══ 1. 现场快照（先留证再处置）═══"
mkdir -p /root/incident-20261101
SNAP=/root/incident-20261101
{
    echo "=== 时间 ==="; date -u
    echo; echo "=== 在线会话 ==="; w
    echo; echo "=== 最近登录 ==="; last -n 20
    echo; echo "=== 成功登录（最近 30）==="; grep 'Accepted' /var/log/auth.log 2>/dev/null | tail -30
    echo; echo "=== 失败次数 ==="; grep -c 'Failed password' /var/log/auth.log 2>/dev/null
    echo; echo "=== 可疑进程（非标准路径）==="; ps aux | grep -vE '^\S+\s+1\s' | awk '$11 ~ /^\/(tmp|var\/tmp|dev\/shm)/' | head -20
    echo; echo "=== 对外监听 ==="; ss -lntup 2>/dev/null | head -40
    echo; echo "=== crontab ==="; crontab -l 2>/dev/null
    echo; echo "=== authorized_keys ==="; cat /root/.ssh/authorized_keys 2>/dev/null
    echo; echo "=== 最近修改的系统文件 ==="; find /etc /root /usr/local/bin -newermt '2026-10-30' -type f 2>/dev/null | head -30
} > "$SNAP/snapshot.txt" 2>&1
echo "  ✓ 已存 $SNAP/snapshot.txt  ($(wc -l < "$SNAP/snapshot.txt") 行)"

echo
echo "═══ 2. 检查 authorized_keys（有没有被塞后门公钥）═══"
if [ -f /root/.ssh/authorized_keys ]; then
    N=$(grep -c '^ssh-' /root/.ssh/authorized_keys 2>/dev/null || echo 0)
    echo "  /root/.ssh/authorized_keys 里有 $N 个公钥："
    awk '{print "    " $1 " ... " $NF}' /root/.ssh/authorized_keys 2>/dev/null | head -10
else
    echo "  无 authorized_keys（说明一直靠密码登录）"
fi

echo
echo "═══ 3. 踢掉陌生会话 ═══"
for tty in $(who 2>/dev/null | awk -v bad="$SUSPECT" '$5 == bad {print $2}'); do
    echo "  踢 pts/${tty#pts/}（来自 $SUSPECT）"
    pkill -9 -t "$tty" 2>/dev/null
done
# 兜底：按来源 IP 杀该 IP 的所有 sshd 会话
for pid in $(ss -tnp 2>/dev/null | grep "$SUSPECT" | grep -oP 'pid=\K[0-9]+' | sort -u); do
    echo "  kill 与 $SUSPECT 关联的进程 $pid"
    kill -9 "$pid" 2>/dev/null
done
sleep 1
echo "  踢后在线："
who 2>/dev/null | sed 's/^/    /' || echo "    (空)"
[ -z "$(who 2>/dev/null | grep -v "$MY_IP")" ] && echo "  ✓ 已无陌生会话" || echo "  ! 仍有非我的会话，见上"

echo
echo "═══ 4. 封攻击源 ═══"
iptables -N ARTEX_BADIP 2>/dev/null || iptables -F ARTEX_BADIP
for ip in $BAD_IPS; do
    iptables -A ARTEX_BADIP -s "$ip" -j DROP
    echo "  DROP $ip"
done
while iptables -C INPUT -j ARTEX_BADIP 2>/dev/null; do
    iptables -D INPUT -j ARTEX_BADIP
done
iptables -I INPUT 1 -j ARTEX_BADIP
echo "  ✓ 已插入 INPUT 第 1 条"

echo
echo "═══ 5. 限制 SSH 暴破速率（不锁死自己）═══"
if iptables -C INPUT -p tcp --dport 22 -m state --state NEW -m recent --name SSHBRUTE --update --seconds 60 --hitcount 6 -j DROP 2>/dev/null; then
    echo "  规则已存在"
else
    iptables -A INPUT -p tcp --dport 22 -m state --state NEW -m recent --set --name SSHBRUTE 2>/dev/null
    iptables -A INPUT -p tcp --dport 22 -m state --state NEW -m recent --name SSHBRUTE --update --seconds 60 --hitcount 6 -j DROP 2>/dev/null
    echo "  ✓ 同一 IP 60 秒内超过 6 次新连接即丢包"
fi

echo
echo "═══ 6. 持久化 ═══"
iptables-save > /etc/iptables/rules.v4 2>/dev/null && echo "  ✓ /etc/iptables/rules.v4"

echo
echo "═══ 7. 完成后自检 ═══"
echo "  我的会话应仍在（$MY_IP）："
who 2>/dev/null | grep "$MY_IP" | sed 's/^/    /' || echo "    (当前是脚本会话，正常)"
echo "  8443 应通："
timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/8443" 2>/dev/null && echo "    ✓" || echo "    ✗"
