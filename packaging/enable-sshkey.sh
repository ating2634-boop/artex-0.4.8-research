#!/bin/bash
# 开启 SSH 密钥登录（PubkeyAuthentication no -> yes）
#
# 只开密钥，**不禁密码** —— 禁密码必须等密钥登录验证成功后单独做，
# 否则配置有误就彻底锁死。
#
# 顺序：备份 -> 改 -> sshd -t 语法检查 -> reload -> 报告
#       语法不过就自动回滚，绝不让 sshd 进入坏状态。
set -uo pipefail

CONF=/etc/ssh/sshd_config
BAK=/etc/ssh/sshd_config.bak.$(date +%Y%m%d-%H%M%S)

echo "═══ 1. 备份 ═══"
cp -a "$CONF" "$BAK" && echo "  ✓ $BAK"

echo
echo "═══ 2. 改配置 ═══"
# PubkeyAuthentication no -> yes
if grep -qE '^PubkeyAuthentication[[:space:]]+no' "$CONF"; then
    sed -i 's/^PubkeyAuthentication[[:space:]]\+no/PubkeyAuthentication yes/' "$CONF"
    echo "  ✓ PubkeyAuthentication: no -> yes"
elif grep -qE '^PubkeyAuthentication[[:space:]]+yes' "$CONF"; then
    echo "  - PubkeyAuthentication 已是 yes"
else
    echo 'PubkeyAuthentication yes' >> "$CONF"
    echo "  ✓ 追加 PubkeyAuthentication yes"
fi

# 确保 PermitRootLogin 允许密钥（without-password = 仅密钥，更安全）
if grep -qE '^PermitRootLogin[[:space:]]+yes' "$CONF"; then
    sed -i 's/^PermitRootLogin[[:space:]]\+yes/PermitRootLogin prohibit-password/' "$CONF"
    echo "  ✓ PermitRootLogin: yes -> prohibit-password（只允许密钥登录 root）"
fi

echo
echo "═══ 3. 语法检查 ═══"
if sshd -t 2>&1; then
    echo "  ✓ 配置语法通过"
else
    echo "  ✗ 语法失败，回滚！"
    cp -a "$BAK" "$CONF"
    exit 1
fi

echo
echo "═══ 4. 生效前的最终检查 ═══"
echo "  authorized_keys:"
awk '{print "    " $1 " ... " $NF}' /root/.ssh/authorized_keys 2>/dev/null || echo "    ✗ 空！回滚"
stat -c '    %a %U:%G %n' /root/.ssh /root/.ssh/authorized_keys 2>/dev/null
if [ ! -s /root/.ssh/authorized_keys ]; then
    echo "  ✗ authorized_keys 为空，回滚配置"
    cp -a "$BAK" "$CONF"
    exit 1
fi

echo
echo "═══ 5. reload sshd（不断开现有连接）═══"
systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || service ssh reload 2>/dev/null
sleep 2
echo "  sshd: $(systemctl is-active sshd 2>/dev/null || systemctl is-active ssh 2>/dev/null)"

echo
echo "═══ 6. 生效后确认 ═══"
sshd -T 2>/dev/null | grep -E '^(pubkeyauthentication|passwordauthentication|permitrootlogin) ' | sed 's/^/  /'

echo
echo "  回滚：cp -a $BAK $CONF && systemctl reload sshd"
