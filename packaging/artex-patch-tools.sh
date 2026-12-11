#!/bin/bash
# 同步服务器上两处小修补：
#   1. 删掉 ksubdomain（glibc 2.34 要求，Debian 11 只有 2.31，跑不了）
#   2. 补上 penelope.py（反向 shell 处理器，纯 Python）
set -uo pipefail
APP=/opt/artex
cd "$APP" || exit 1

echo "=== 1. 删 ksubdomain ==="
if [ -f data/tools/ksubdomain ]; then
  rm -f data/tools/ksubdomain
  echo "  已删除（GLIBC_2.34 要求，本机 2.31，跑不起来）"
else
  echo "  本来就没有"
fi

echo
echo "=== 2. 补 penelope.py ==="
if [ -f data/tools/penelope.py ]; then
  echo "  已存在: $(du -h data/tools/penelope.py | cut -f1)"
else
  if [ -f /opt/artex-deploy/penelope.py ]; then
    cp /opt/artex-deploy/penelope.py data/tools/penelope.py
    chmod +x data/tools/penelope.py
    echo "  从 deploy 目录拷入: $(du -h data/tools/penelope.py | cut -f1)"
  else
    echo "  !! 上传目录里也没有 penelope.py"
  fi
fi

echo
echo "=== 3. 验证 penelope 能跑 ==="
if [ -f data/tools/penelope.py ]; then
  PY=data/tools/python313/bin/python
  out=$(timeout 20 "$PY" data/tools/penelope.py --help 2>&1 | head -3 | tr '\n' ' ')
  echo "  $out"
fi

echo
echo "=== 4. 当前 data/tools 清单 ==="
ls -1 data/tools/ | tr '\n' ' '
echo

echo
echo "=== 5. 重启服务让 autobind 刷新 ==="
systemctl restart artex
sleep 8
systemctl is-active artex
grep '\[autobind\] 已登记' data/artex-err.log | tail -1
