#!/bin/bash
# 启动 / 重启 ARTEX，等端口起来后打印健康检查
APP=/opt/artex
cd "$APP" || exit 1

pkill -f '/opt/artex/artex' 2>/dev/null
sleep 1

rm -f data/artex-err.log
nohup ./artex > data/artex-out.log 2> data/artex-err.log &
PID=$!
echo "启动 PID=$PID"

for i in $(seq 1 90); do
  if ss -tln 2>/dev/null | grep -q ':8787 '; then
    echo "8787 已监听（${i}s）"
    break
  fi
  sleep 1
done

if ! ss -tln 2>/dev/null | grep -q ':8787 '; then
  echo "!! 8787 没起来，日志："
  tail -40 data/artex-err.log
  exit 1
fi

sleep 4
echo
echo "=== 健康检查 ==="
curl -sS --max-time 10 http://127.0.0.1:8787/api/health
echo
echo
echo "=== 启动日志关键行 ==="
grep -E '\[kb\]|\[cve\]|\[autobind\]|listening|初始|admin' data/artex-err.log 2>/dev/null | tail -15
echo
echo "=== 日志末尾 ==="
tail -12 data/artex-err.log
