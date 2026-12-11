#!/bin/bash
# 彻底清理旧进程，让 systemd 接管 0.0.0.0:8787
APP=/opt/artex
cd "$APP" || exit 1

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

say "停 systemd + 杀所有 artex 进程"
systemctl stop artex 2>/dev/null
pkill -9 -f '/opt/artex/artex' 2>/dev/null
sleep 2

# 确认端口释放
for i in $(seq 1 15); do
  if ! ss -tln 2>/dev/null | grep -q ':8787 '; then break; fi
  echo "  端口还占着，等 1s（第 $i 次）"
  sleep 1
done

if ss -tln 2>/dev/null | grep -q ':8787 '; then
  echo "!! 8787 仍被占用："
  ss -tlnp 2>/dev/null | grep 8787
  echo "占用进程："
  fuser -v 8787/tcp 2>&1 | head -5
  exit 1
fi
say "8787 已释放"

say "确认 config.json"
grep '"addr"' config.json

say "启动 systemd 服务"
systemctl start artex
sleep 2

for i in $(seq 1 90); do
  if ss -tln 2>/dev/null | grep -q ':8787 '; then break; fi
  sleep 1
done

say "systemd 状态"
systemctl is-active artex
systemctl is-enabled artex
for f in data/artex-err.log; do tail -3 "$f" 2>/dev/null; done

say "监听地址（应该是 0.0.0.0）"
ss -tlnp 2>/dev/null | grep 8787

say "门控入口"
if [ -f data/gate.path ]; then
  echo "  gate.path = $(cat data/gate.path)"
else
  echo "  !! 没有 gate.path"
  grep -i 'gate\|门控' data/artex-err.log 2>/dev/null | tail -5
fi

say "根路径响应（有门控应该看到假 nginx 页）"
BODY=$(curl -sS --max-time 10 http://127.0.0.1:8787/ 2>/dev/null | head -c 200)
echo "$BODY" | head -3
if echo "$BODY" | grep -qi 'nginx'; then
  echo "  ✓ 门控生效（假 nginx 页）"
elif echo "$BODY" | grep -qi 'ARTEX'; then
  echo "  !! 门控没生效，直接暴露了 ARTEX 页面"
else
  echo "  ? 响应不是预期内容"
fi

say "健康检查"
curl -sS --max-time 10 http://127.0.0.1:8787/api/health
echo
