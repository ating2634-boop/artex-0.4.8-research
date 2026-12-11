#!/bin/bash
# 安装 SSH 公钥（只装不收密码登录 —— 禁密码必须等密钥验证通过后再做）
set -uo pipefail

PUB_KEY="$1"
[ -z "$PUB_KEY" ] && { echo "用法: $0 '<公钥>'"; exit 1; }

echo "═══ 1. 准备 .ssh 目录 ═══"
mkdir -p /root/.ssh
chmod 700 /root/.ssh
chmod 600 /root/.ssh/authorized_keys 2>/dev/null || touch /root/.ssh/authorized_keys

echo "═══ 2. 备份现有 authorized_keys ═══"
if [ -s /root/.ssh/authorized_keys ]; then
    cp /root/.ssh/authorized_keys /root/.ssh/authorized_keys.bak.$(date +%s)
    echo "  ✓ 已备份"
else
    echo "  （原本为空/不存在）"
fi

echo "═══ 3. 追加公钥（去重）═══"
if grep -qF "$PUB_KEY" /root/.ssh/authorized_keys 2>/dev/null; then
    echo "  - 公钥已存在，跳过"
else
    printf '%s\n' "$PUB_KEY" >> /root/.ssh/authorized_keys
    echo "  ✓ 已追加"
fi
chmod 600 /root/.ssh/authorized_keys
chown -R root:root /root/.ssh

echo
echo "═══ 4. 当前 authorized_keys ═══"
awk '{print "  " $1 " ... " $NF}' /root/.ssh/authorized_keys

echo
echo "═══ 5. sshd 配置检查（先不禁用密码）═══"
for k in PubkeyAuthentication PasswordAuthentication PermitRootLogin; do
    V=$(sshd -T 2>/dev/null | grep -i "^$k " | awk '{print $2}')
    echo "  $k = ${V:-未显式设置}"
done

echo
echo "═══ 6. 目录权限 ═══"
stat -c '  %a %U:%G %n' /root/.ssh /root/.ssh/authorized_keys
