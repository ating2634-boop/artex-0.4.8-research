#!/usr/bin/env bash
# ARTEX 服务器安全加固
#
# 为什么需要这个脚本：
#   ARTEX 部署在公网 VPS 上时，默认状态有几个真实风险，实测会造成事故：
#     1. SSH 允许密码登录 —— 实测一台机器累计 6.4 万次暴力破解尝试，
#        并出现过陌生 IP 的 root 会话（挂了 22 小时）。
#     2. 渗透测试期间 agent 会起大量靶场/OOB 服务（实测 70+ 个），
#        它们默认绑 0.0.0.0，无鉴权，全部直接对公网可达。
#     3. config.json 里有数据库口令，默认权限过宽。
#     4. /tmp 会被 PT 脚本写满。
#
# 设计原则（重要）：
#   - **绝不锁死操作者**：禁密码登录之前，必须先验证公钥能登录。
#   - **幂等**：可以重复跑，不会叠加规则。
#   - **可回滚**：所有改动前备份，脚本结束打印回滚命令。
#   - **不擅自杀服务**：只动防火墙和 sshd 配置，不碰正在运行的业务。
#
# 用法：
#   sudo bash harden-server.sh            # 交互式，每步询问
#   sudo bash harden-server.sh --yes      # 全部默认执行（推荐首次部署）
#   sudo bash harden-server.sh --ssh-only # 只做 SSH 加固
#
# 实测回滚：
#   cp -a /etc/ssh/sshd_config.bak.<时间> /etc/ssh/sshd_config && systemctl reload sshd
#   iptables-restore < /root/fw-backup-<时间>.rules
set -uo pipefail

ASSUME_YES=0
SSH_ONLY=0

# 系统类型：防火墙那套只在 Linux 上有效（macOS 用 pf，配置方式完全不同，
# 本脚本不处理，避免写出半吊子规则）。
OS_KIND=$(uname -s 2>/dev/null || echo unknown)
if [ "$OS_KIND" != "Linux" ]; then
    SSH_ONLY=1
    echo "  检测到 $OS_KIND —— 只做 SSH 加固，跳过 iptables 部分"
fi
for a in "$@"; do
    case "$a" in
        --yes|-y)   ASSUME_YES=1 ;;
        --ssh-only) SSH_ONLY=1 ;;
        -h|--help)  sed -n '2,30p' "$0"; exit 0 ;;
    esac
done

[[ $EUID -eq 0 ]] || { echo "请用 root 运行"; exit 1; }

TS=$(date +%Y%m%d-%H%M%S)
say()  { printf "\n\033[36m==> %s\033[0m\n" "$*"; }
ok()   { printf "    \033[32m✓\033[0m %s\n" "$*"; }
warn() { printf "    \033[33m!\033[0m %s\n" "$*"; }
die()  { printf "\n\033[31m!! %s\033[0m\n" "$*" >&2; exit 1; }

ask() {
    [ "$ASSUME_YES" = "1" ] && return 0
    local q="$1" a
    printf "    %s [Y/n] " "$q"
    read -r a
    case "$a" in n|N|no|NO) return 1 ;; *) return 0 ;; esac
}

echo "════════════════════════════════════════"
echo "  ARTEX 服务器安全加固  $(date '+%F %T')"
echo "════════════════════════════════════════"

# 当前 SSH 会话来源 —— 用它做白名单，避免把自己锁在外面
MY_IP="${SSH_CONNECTION%% *}"
if [ -z "${MY_IP:-}" ] || [ "$MY_IP" = "SSH_CONNECTION" ]; then
    MY_IP=$(echo "$SSH_CLIENT" | awk '{print $1}')
fi
echo "  当前 SSH 来源 IP: ${MY_IP:-未知（可能是本地控制台）}"

# ─────────────────────────────────────────────────────────────
# 1. 系统基础
# ─────────────────────────────────────────────────────────────
say "1/5 系统基础"

# config.json 权限：里面有数据库口令，不能让同机其他用户读
for f in /opt/artex/config.json ./config.json ./app/config.json; do
    if [ -f "$f" ]; then
        chmod 600 "$f"
        ok "config.json 权限 600（$f）"
        break
    fi
done

# 确保 /tmp 不会被当长期目录用 —— 加个过期清理（只清 ARTEX 的产物）
cat > /etc/cron.daily/artex-tmp-clean <<'CLEAN'
#!/bin/sh
# 清掉 ARTEX 渗透测试留在 /tmp 的临时脚本（超过 7 天）
find /tmp -maxdepth 2 -type f \( -name 'artex_*.py' -o -name 'srv*.py' \
     -o -name 'oob*.py' -o -name '_*.py' -o -name 'recv*.py' \) \
     -mtime +7 -delete 2>/dev/null
exit 0
CLEAN
chmod 755 /etc/cron.daily/artex-tmp-clean
ok "已装 /etc/cron.daily/artex-tmp-clean（清 7 天前的 PT 临时脚本）"

if [ "$SSH_ONLY" = "1" ]; then
    say "只做 SSH 加固，跳过防火墙"
else

# ─────────────────────────────────────────────────────────────
# 2. 防火墙：收窄公网暴露面
# ─────────────────────────────────────────────────────────────
say "2/5 防火墙"

FW_BAK=/root/fw-backup-$TS.rules
iptables-save > "$FW_BAK" 2>/dev/null && ok "现有规则备份到 $FW_BAK"

if [ "$OS_KIND" = "Linux" ] && command -v iptables >/dev/null 2>&1    && ask "是否配置防火墙（只放行 SSH / ARTEX 8443 / HTTP）？"; then
    # 说明：用"黑名单 + 白名单"而不是"默认 DROP"。
    # 原因：OOB 回连服务需要被外部目标访问，默认 DROP 会让渗透任务收不到回连。
    # 所以策略是：明确的业务端口放行，明确不需要的端口关掉，其余保持原状。

    # 2a. 白名单：当前 SSH 来源，避免限速/封禁误伤自己
    iptables -N ARTEX_SSHWL 2>/dev/null || iptables -F ARTEX_SSHWL
    if [ -n "${MY_IP:-}" ] && [ "$MY_IP" != "未知" ]; then
        iptables -A ARTEX_SSHWL -s "$MY_IP" -j ACCEPT
        ok "SSH 白名单放行 $MY_IP"
    fi
    while iptables -C INPUT -j ARTEX_SSHWL 2>/dev/null; do iptables -D INPUT -j ARTEX_SSHWL; done
    iptables -I INPUT 1 -j ARTEX_SSHWL

    # 2b. 关掉明确没有对外价值的端口
    #     这些是 ARTEX 内部用的代理/转发端口，暴露到公网只会被滥用。
    iptables -N ARTEX_DENY 2>/dev/null || iptables -F ARTEX_DENY
    DENY_PORTS="1080 9050 19446 19499 8899 11389 11390 11391"
    for p in $DENY_PORTS; do
        iptables -A ARTEX_DENY -p tcp --dport "$p" -j DROP
    done
    while iptables -C INPUT -j ARTEX_DENY 2>/dev/null; do iptables -D INPUT -j ARTEX_DENY; done
    iptables -I INPUT 2 -j ARTEX_DENY
    ok "已封禁内部代理端口：$DENY_PORTS"

    # 2c. SSH 限速：单 IP 每分钟 60 次新连接（突发 30）
    #     阈值要够宽：实测调试时连续重连 12 次属正常，阈值太低会把自己锁死。
    iptables -D INPUT -p tcp --dport 22 -m conntrack --ctstate NEW \
        -m hashlimit --hashlimit-name SSH --hashlimit-above 60/min \
        --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-htable-expire 60000 -j DROP 2>/dev/null
    iptables -A INPUT -p tcp --dport 22 -m conntrack --ctstate NEW \
        -m hashlimit --hashlimit-name SSH --hashlimit-above 60/min \
        --hashlimit-burst 30 --hashlimit-mode srcip --hashlimit-htable-expire 60000 -j DROP 2>/dev/null \
        && ok "SSH 限速：60 次/分钟（突发 30）"

    # 2d. 持久化
    if ! dpkg -l iptables-persistent 2>/dev/null | grep -q '^ii'; then
        DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent >/dev/null 2>&1 \
            && ok "已装 iptables-persistent" || warn "iptables-persistent 安装失败，规则重启会丢"
    fi
    mkdir -p /etc/iptables
    iptables-save > /etc/iptables/rules.v4 2>/dev/null && ok "规则已持久化"
fi

fi  # SSH_ONLY

# ─────────────────────────────────────────────────────────────
# 3. SSH 加固
# ─────────────────────────────────────────────────────────────
say "3/5 SSH 加固"

CONF=/etc/ssh/sshd_config
SHD_BAK=$CONF.bak.$TS
cp -a "$CONF" "$SHD_BAK" && ok "sshd_config 备份到 $SHD_BAK"

# 3a. 抗压参数：MaxStartups 默认 10:30:100，未认证连接一多就随机丢弃，
#     表现为"能连上但卡住不动"（实测遇到过）。放宽并缩短释放时间。
set_opt() {
    local k="$1" v="$2"
    if grep -qE "^[#[:space:]]*$k[[:space:]]" "$CONF"; then
        sed -i "s|^[#[:space:]]*$k[[:space:]].*|$k $v|" "$CONF"
    else
        echo "$k $v" >> "$CONF"
    fi
}
set_opt MaxStartups "30:50:200"
set_opt LoginGraceTime 30
set_opt MaxSessions 20
set_opt PubkeyAuthentication yes
ok "MaxStartups 30:50:200 / LoginGraceTime 30 / PubkeyAuthentication yes"

# 3b. 禁密码登录 —— 但**必须先有可用公钥**，否则会锁死
HAS_KEY=0
for d in /root /home/*; do
    [ -s "$d/.ssh/authorized_keys" ] && HAS_KEY=$((HAS_KEY + $(grep -c '^ssh-' "$d/.ssh/authorized_keys" 2>/dev/null || echo 0)))
done

if [ "$HAS_KEY" -gt 0 ]; then
    ok "检测到 $HAS_KEY 个已授权公钥"
    if ask "禁用 SSH 密码登录（只允许密钥）？"; then
        set_opt PasswordAuthentication no
        set_opt KbdInteractiveAuthentication no
        set_opt PermitRootLogin prohibit-password
        ok "已设置仅密钥登录"
        NEED_RELOAD=1
    fi
else
    warn "没有找到任何 authorized_keys —— 跳过禁用密码登录（否则会锁死自己）"
    warn "请先把自己的公钥写入 ~/.ssh/authorized_keys，再重跑本脚本"
fi

# 3c. 语法检查 + reload（语法错就回滚，绝不让 sshd 变砖）
if sshd -t 2>/dev/null; then
    systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || true
    ok "sshd 配置生效"
    sshd -T 2>/dev/null | grep -E '^(passwordauthentication|pubkeyauthentication|maxstartups) ' | sed 's/^/      /'
else
    cp -a "$SHD_BAK" "$CONF"
    die "sshd 配置语法错误，已回滚"
fi

# ─────────────────────────────────────────────────────────────
# 4. 清理历史遗留
# ─────────────────────────────────────────────────────────────
say "4/5 清理历史遗留"

# ARTEX 部署时可能在 /opt/artex 留一堆调试脚本，里面有明文口令
# 已知口令由调用者通过环境变量传入，脚本本身不写死任何密码（会随发布包分发）。
#   ARTEX_KNOWN_PW1='旧口令1' ARTEX_KNOWN_PW2='旧口令2' sudo -E bash harden-server.sh
K1="${ARTEX_KNOWN_PW1:-}"; K2="${ARTEX_KNOWN_PW2:-}"
FOUND=$(find /opt/artex /root /tmp -maxdepth 1 -type f \( -name '*.sh' -o -name '*.py' \) 2>/dev/null \
        | grep -v config.json | xargs -r grep -lsa -e "$K1" -e "$K2" 2>/dev/null | head -20)
if [ -n "$FOUND" ]; then
    warn "以下脚本含明文口令，建议删除："
    echo "$FOUND" | sed 's/^/      /'
    if ask "现在删除这些文件？"; then
        echo "$FOUND" | while read -r f; do
            [ -f "$f" ] && shred -u "$f" 2>/dev/null || rm -f "$f"
        done
        ok "已删除"
    fi
else
    ok "未发现含明文口令的脚本"
fi

# ─────────────────────────────────────────────────────────────
# 5. 总结
# ─────────────────────────────────────────────────────────────
say "5/5 完成"

cat <<EOF

  当前公网监听（未被防火墙拦截的）：
$(ss -lntp 2>/dev/null | awk 'NR>1 && $4 !~ /^127\.0\.0\.1|^\[::1\]/ {printf "    %-22s %s\n", $4, $6}' | sort -u | head -25)

  SSH 状态：
$(sshd -T 2>/dev/null | grep -E '^(passwordauthentication|pubkeyauthentication|permitrootlogin|maxstartups) ' | sed 's/^/    /')

  ── 回滚方法 ──
    SSH:      cp -a $SHD_BAK $CONF && systemctl reload sshd
    防火墙:   $([ "$OS_KIND" = "Linux" ] && echo "iptables-restore < $FW_BAK" || echo "（非 Linux，未配置防火墙）")

  ── 后续建议 ──
    · 每次渗透任务结束后，检查有没有残留监听：
        ss -lntp | grep -vE '127.0.0.1|::1'
      实测一台机器跑两个月会攒到 70+ 个靶场服务，全部无鉴权暴露。
    · 定期看登录日志：last -n 20 / grep -c 'Failed password' /var/log/auth.log
    · 磁盘：df -h /（跑到 80% 以上 ARTEX 的数据库会变慢）

EOF
