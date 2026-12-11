#!/bin/bash
# 装一份独立的 Python 3.11（python-build-standalone，预编译，不污染系统）
# 然后用它建单独 venv 装 NetExec
set -uo pipefail
APP=/opt/artex
cd "$APP" || exit 1
PY311_DIR=$APP/data/tools/python311

echo "=== 1. 找 python-build-standalone 的最新发行 ==="
REL=""
for proxy in "https://ghfast.top/https://github.com" "https://github.moeyy.xyz/https://github.com" "https://github.com"; do
  echo "  查 $proxy"
  REL=$(curl -sSL --max-time 40 "$proxy/astral-sh/python-build-standalone/releases/latest" 2>/dev/null \
        | grep -oE 'releases/tag/[0-9]{8}' | head -1 | cut -d/ -f3)
  [ -n "$REL" ] && echo "  最新 tag: $REL" && break
done
[ -z "$REL" ] && REL="20250106" && echo "  查不到，用兜底 tag: $REL"

echo
echo "=== 2. 下载 cpython 3.11 (install_only) ==="
TAR="cpython-3.11.11+${REL}-x86_64-unknown-linux-gnu-install_only.tar.gz"
OK=0
for proxy in "https://ghfast.top/https://github.com" "https://github.moeyy.xyz/https://github.com"; do
  for v in "3.11.11" "3.11.9" "3.11.8"; do
    T="cpython-${v}+${REL}-x86_64-unknown-linux-gnu-install_only.tar.gz"
    echo "  试 $T"
    timeout 300 curl -sSL --max-time 280 -o /tmp/py311.tar.gz \
      "$proxy/astral-sh/python-build-standalone/releases/download/$REL/$T" 2>/dev/null
    SZ=$(stat -c %s /tmp/py311.tar.gz 2>/dev/null || echo 0)
    if [ "$SZ" -gt 10000000 ]; then
      echo "  ✓ 下载成功 $((SZ/1024/1024)) MB"
      OK=1
      break 2
    fi
  done
done

if [ "$OK" -eq 0 ]; then
  echo "  ✗ 所有源都下不到，放弃"
  exit 1
fi

echo
echo "=== 3. 解压 ==="
rm -rf "$PY311_DIR"
mkdir -p "$PY311_DIR"
tar -xzf /tmp/py311.tar.gz -C "$PY311_DIR" --strip-components=1
ls "$PY311_DIR/bin/" | head -5
"$PY311_DIR/bin/python3" --version

echo
echo "=== 4. 用 3.11 建 venv 装 NetExec ==="
rm -rf "$PY311_DIR/venv"
"$PY311_DIR/bin/python3" -m venv "$PY311_DIR/venv" 2>&1 | tail -3
VPIP=$PY311_DIR/venv/bin/pip
VPY=$PY311_DIR/venv/bin/python

export PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
export PIP_TRUSTED_HOST=pypi.tuna.tsinghua.edu.cn

echo "  升级 pip…"
timeout 180 "$VPY" -m pip install -q --upgrade pip 2>&1 | tail -2

echo "  从源码装 NetExec…"
cd /tmp/nxc-src 2>/dev/null || cd /tmp && rm -rf nxc-src && \
  git clone --depth 1 https://ghfast.top/https://github.com/Pennyw0rth/NetExec.git nxc-src && cd nxc-src
timeout 900 "$VPIP" install --no-warn-script-location . 2>&1 | tail -12

echo
echo "=== 5. 验证 ==="
cd "$APP"
if [ -x "$PY311_DIR/venv/bin/nxc" ]; then
  echo "  ✓ nxc 生成"
  timeout 60 "$PY311_DIR/venv/bin/nxc" --version 2>&1 | head -5
else
  echo "  ✗ bin/nxc 没生成"
  ls "$PY311_DIR/venv/bin/" | grep -iE 'nxc|netexec' || echo "  (venv/bin 里没有 nxc)"
fi
