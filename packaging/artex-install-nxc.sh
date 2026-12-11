#!/bin/bash
# 装 NetExec（nxc）：试多个源 + GitHub 源码
APP=/opt/artex
cd "$APP" || exit 1
PY=$APP/data/tools/python313/bin/python
PIP=$APP/data/tools/python313/bin/pip

echo "=== 1. 查 PyPI 包名 ==="
for pkg in netexec nxc netexec-cli; do
  echo "  --- $pkg ---"
  timeout 60 "$PIP" download --no-deps -d /tmp/pipchk "$pkg" \
    --index-url https://pypi.org/simple 2>&1 | tail -3
done

echo
echo "=== 2. 直接装 netexec（官方源）==="
timeout 240 "$PIP" install --index-url https://pypi.org/simple \
  --no-warn-script-location netexec 2>&1 | tail -10

echo
echo "=== 3. 看结果 ==="
if [ -x data/tools/python313/bin/nxc ]; then
  echo "  ✓ bin/nxc 生成了"
  timeout 30 data/tools/python313/bin/nxc --version 2>&1 | head -3
else
  echo "  ✗ 还是没有 bin/nxc"
  "$PY" -c "import netexec" 2>&1 | head -3
fi

echo
echo "=== 4. 如果 PyPI 没有，试 GitHub 源码 ==="
if [ ! -x data/tools/python313/bin/nxc ]; then
  cd /tmp
  rm -rf nxc-src
  for u in https://ghfast.top/https://github.com/Pennyw0rth/NetExec.git \
           https://github.com/Pennyw0rth/NetExec.git; do
    echo "  clone $u"
    timeout 180 git clone --depth 1 "$u" nxc-src 2>&1 | tail -2
    [ -d nxc-src ] && break
  done
  if [ -d nxc-src ]; then
    cd nxc-src
    timeout 300 "$PIP" install --no-warn-script-location . 2>&1 | tail -10
    cd "$APP"
  fi
fi

echo
echo "=== 5. 最终检查 ==="
if [ -x data/tools/python313/bin/nxc ]; then
  echo "  ✓ nxc 可用"
  timeout 30 data/tools/python313/bin/nxc --version 2>&1 | head -2
else
  echo "  ✗ nxc 仍不可用（GitHub 和 PyPI 都拿不到，跳过）"
fi
