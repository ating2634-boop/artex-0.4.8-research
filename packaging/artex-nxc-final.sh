#!/bin/bash
# 装 git + 从 GitHub 源码装 NetExec
APP=/opt/artex
cd "$APP" || exit 1
PY=$APP/data/tools/python313/bin/python
PIP=$APP/data/tools/python313/bin/pip

echo "=== 1. 装 git ==="
if command -v git >/dev/null 2>&1; then
  echo "  已有: $(git --version)"
else
  apt-get install -y -qq git 2>&1 | tail -3
  command -v git >/dev/null && echo "  ✓ $(git --version)" || echo "  ✗ 装不上"
fi

echo
echo "=== 2. 检查 NetExec 的 Python 版本要求 ==="
cd /tmp
rm -rf nxc-src
for u in https://ghfast.top/https://github.com/Pennyw0rth/NetExec.git \
         https://github.moeyy.xyz/https://github.com/Pennyw0rth/NetExec.git \
         https://github.com/Pennyw0rth/NetExec.git; do
  echo "  试 $u"
  timeout 180 git clone --depth 1 "$u" nxc-src 2>&1 | tail -2
  [ -d nxc-src/.git ] && echo "  ✓ clone 成功" && break
done

if [ ! -d nxc-src ]; then
  echo "  ✗ 所有源都 clone 失败，放弃"
  exit 1
fi

cd nxc-src
echo
echo "  pyproject 里的 Python 要求："
grep -iE 'requires-python|python_requires' pyproject.toml setup.py 2>/dev/null | head -3

echo
echo "=== 3. pip install ==="
timeout 600 "$PIP" install --no-warn-script-location . 2>&1 | tail -15

echo
echo "=== 4. 验证 ==="
cd "$APP"
if [ -x data/tools/python313/bin/nxc ]; then
  echo "  ✓ bin/nxc 生成"
  timeout 40 data/tools/python313/bin/nxc --version 2>&1 | head -5
  # 修 shim
  SC=data/tools/python313/Scripts
  BIN=data/tools/python313/bin
  for pair in "_nxc-cli:nxc" "_nxcdb-cli:nxcdb"; do
    name="${pair%%:*}"; base="${pair##*:}"
    if [ -e "$BIN/$base" ]; then
      cat > "$SC/$name.py" <<PYEOF
#!/usr/bin/env python3
"""转发到 venv 里的 bin/$base"""
import os, subprocess, sys
_here = os.path.dirname(os.path.abspath(__file__))
_venv = os.path.dirname(_here)
_target = os.path.join(_venv, "bin", "$base")
_py = os.path.join(_venv, "bin", "python")
if not os.path.exists(_target):
    sys.stderr.write("找不到 %s\n" % _target); sys.exit(127)
sys.exit(subprocess.call([_py, _target] + sys.argv[1:]))
PYEOF
      chmod +x "$SC/$name.py"
      echo "  ✓ $name.py 已修"
    fi
  done
  echo
  echo "  shim 测试:"
  timeout 40 "$PY" "$SC/_nxc-cli.py" --help 2>&1 | head -3
else
  echo "  ✗ 仍不可用"
  "$PY" -c "import netexec" 2>&1 | tail -3
fi
