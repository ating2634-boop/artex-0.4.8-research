#!/bin/bash
# 交接前体检 + 修 sshd 抗压配置
set -uo pipefail

echo "═══ 1. 机器规格 ═══"
echo "  CPU:   $(nproc) 核"
free -m | awk 'NR==2{printf "  内存:  %s/%s MB（可用 %s MB）\n", $3, $2, $7}'
df -h / | awk 'NR==2{printf "  磁盘:  %s / %s（已用 %s）\n", $3, $2, $5}'
echo "  系统:  $(. /etc/os-release && echo "$PRETTY_NAME")"
echo "  内核:  $(uname -r)"
echo "  运行:  $(uptime -p 2>/dev/null || uptime)"

echo
echo "═══ 2. 当前登录方式 ═══"
sshd -T 2>/dev/null | grep -E '^(pubkeyauthentication|passwordauthentication|permitrootlogin|maxstartups|maxsessions|logingracetime) ' | sed 's/^/  /'
echo "  已授权公钥："
if [ -s /root/.ssh/authorized_keys ]; then
    awk '{printf "    %s ... %s\n", $1, $NF}' /root/.ssh/authorized_keys
else
    echo "    （空）"
fi

echo
echo "═══ 3. 可登录的系统用户 ═══"
awk -F: '$7 !~ /nologin|false/ {printf "  %-10s UID=%-4s shell=%s\n", $1, $3, $7}' /etc/passwd

echo
echo "═══ 4. ARTEX 账号 ═══"
cd /opt/artex 2>/dev/null || exit 0
PW=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
if [ -n "${PW:-}" ]; then
    PGPASSWORD="$PW" psql -h 127.0.0.1 -U artex -d artex -t -A -F' | ' \
      -c "select id, username, coalesce(role,'-') from users order by id" 2>/dev/null | sed 's/^/  /'
    echo "  活跃任务："
    PGPASSWORD="$PW" psql -h 127.0.0.1 -U artex -d artex -t -A -F' | ' \
      -c "select id, status, left(coalesce(name,description),30) from tasks where status in ('running','queued','pause') order by id" 2>/dev/null | sed 's/^/    /'
fi

echo
echo "═══ 5. 修 sshd 抗压参数（防止连接多时卡住）═══"
CONF=/etc/ssh/sshd_config
BAK=$CONF.bak.$(date +%Y%m%d-%H%M%S)
cp -a "$CONF" "$BAK"

# MaxStartups 默认 10:30:100 —— 未认证连接一多就开始随机丢弃，
# 表现就是"banner 能出但 KEXINIT 不回"，刚才连续重连就撞上了。
# 放宽到 30:50:200，并缩短 LoginGraceTime 让垃圾连接快点释放。
grep -qE '^MaxStartups' "$CONF" && sed -i 's/^MaxStartups.*/MaxStartups 30:50:200/' "$CONF" || echo 'MaxStartups 30:50:200' >> "$CONF"
grep -qE '^LoginGraceTime' "$CONF" && sed -i 's/^LoginGraceTime.*/LoginGraceTime 30/' "$CONF" || echo 'LoginGraceTime 30' >> "$CONF"
grep -qE '^MaxSessions' "$CONF" && sed -i 's/^MaxSessions.*/MaxSessions 20/' "$CONF" || echo 'MaxSessions 20' >> "$CONF"

if sshd -t 2>&1; then
    systemctl reload sshd && echo "  ✓ 已生效"
    sshd -T 2>/dev/null | grep -E '^(maxstartups|logingracetime|maxsessions) ' | sed 's/^/    /'
else
    echo "  ✗ 语法失败，回滚"
    cp -a "$BAK" "$CONF"
fi

echo
echo "═══ 6. 防火墙白名单现状 ═══"
echo "  SSH 白名单："
iptables -L ARTEX_SSHWL -n 2>/dev/null | tail -n +3 | awk '{print "    ACCEPT " $4}' || echo "    无"
echo "  封禁 IP 数：$(iptables -L ARTEX_BADIP -n 2>/dev/null | grep -c DROP)"
echo "  封禁端口数：$(iptables -L ARTEX_DENY -n 2>/dev/null | grep -c DROP)"
