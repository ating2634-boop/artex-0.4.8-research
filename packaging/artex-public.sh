#!/bin/bash
# ARTEX 公网部署：systemd 自启 + 监听 0.0.0.0 + 反测绘门控
set -uo pipefail
APP=/opt/artex
cd "$APP" || exit 1

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

# ── 1. config.json 改监听地址 ───────────────────────────
say "改 config.json 监听 0.0.0.0:8787"
if grep -q '"addr"' config.json; then
  sed -i 's/"addr": *"[^"]*"/"addr": "0.0.0.0:8787"/' config.json
else
  sed -i 's/^{/{\n  "addr": "0.0.0.0:8787",/' config.json
fi
grep '"addr"' config.json

# ── 2. systemd unit ─────────────────────────────────────
say "写 systemd 服务"
cat > /etc/systemd/system/artex.service <<'UNIT'
[Unit]
Description=ARTEX redteam platform
After=postgresql.service network-online.target
Wants=network-online.target
Requires=postgresql.service

[Service]
Type=simple
User=root
WorkingDirectory=/opt/artex
ExecStart=/opt/artex/artex
Restart=always
RestartSec=5
# 让它能写自己的数据目录
ReadWritePaths=/opt/artex
# 日志走 journald，同时也保留自己的文件
StandardOutput=append:/opt/artex/data/artex-out.log
StandardError=append:/opt/artex/data/artex-err.log
# 打开文件数（工具并发 + PG 连接）
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable artex 2>&1 | tail -2

# ── 3. 停掉手动起的进程，交给 systemd ───────────────────
say "停手动进程，交给 systemd 接管"
pkill -f '/opt/artex/artex' 2>/dev/null
sleep 2
systemctl start artex
sleep 3

for i in $(seq 1 90); do
  if ss -tln 2>/dev/null | grep -q ':8787 '; then break; fi
  sleep 1
done

say "systemd 状态"
systemctl is-active artex
systemctl is-enabled artex

say "监听地址"
ss -tlnp 2>/dev/null | grep 8787

# ── 4. 门控入口路径 ─────────────────────────────────────
say "反测绘门控"
if [ -f data/gate.path ]; then
  GATE=$(cat data/gate.path)
  echo "  入口路径: $GATE"
else
  echo "  !! 没生成 gate.path，看日志："
  grep -i gate data/artex-err.log 2>/dev/null | tail -5
fi

if [ -f gate.key ]; then
  echo "  gate.key 存在（$(stat -c %s gate.key) 字节，权限 $(stat -c %a gate.key)）"
fi

# ── 5. 外网可达性 ───────────────────────────────────────
say "健康检查（本机）"
curl -sS --max-time 10 http://127.0.0.1:8787/api/health
echo
say "通过公网 IP 访问根路径（应该看到假 nginx 页）"
curl -sS --max-time 10 -o /dev/null -w "  HTTP %{http_code}  大小 %{size_download} 字节\n" http://127.0.0.1:8787/
curl -sS --max-time 10 http://127.0.0.1:8787/ 2>/dev/null | head -3

# ── 6. 防火墙 ───────────────────────────────────────────
say "防火墙状态"
if command -v ufw >/dev/null 2>&1; then ufw status | head -3; fi
iptables -L INPUT -n 2>/dev/null | head -3

say "完成"
