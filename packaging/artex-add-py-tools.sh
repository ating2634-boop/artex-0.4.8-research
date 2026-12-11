#!/bin/bash
# 补两个 Python 工具：nxc（NetExec）+ pypykatz
APP=/opt/artex
cd "$APP" || exit 1
PY=$APP/data/tools/python313/bin/python
PIP=$APP/data/tools/python313/bin/pip

export PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
export PIP_TRUSTED_HOST=pypi.tuna.tsinghua.edu.cn

echo "=== 当前 Python ==="
$PY --version

echo
echo "=== 1. 装 netexec（nxc）==="
$PIP install --upgrade --no-warn-script-location netexec 2>&1 | tail -12
echo
echo "  验证:"
if [ -x data/tools/python313/bin/nxc ]; then
  timeout 30 data/tools/python313/bin/nxc --version 2>&1 | head -3
else
  echo "  !! bin/nxc 没生成"
  $PY -c "import netexec; print('netexec module:', netexec.__file__)" 2>&1 | head -3
fi

echo
echo "=== 2. pypykatz：试降级到支持 3.9 的版本 ==="
$PY -c "import pypykatz; print('当前版本:', pypykatz.__version__)" 2>&1 | head -2
# 0.6.x 系列是 3.9 能跑的最后一档；0.8+ 用了 str|Path
for v in "0.6.9" "0.6.8" "0.6.5"; do
  echo "  试 pypykatz==$v"
  $PIP install --no-warn-script-location "pypykatz==$v" 2>&1 | tail -3
  if timeout 25 "$PY" -c "from pypykatz.lsadecryptor.cmdhelper import LSACMDHelper; print('import ok')" 2>&1 | grep -q 'import ok'; then
    echo "  ✓ pypykatz $v 可用"
    break
  else
    echo "  ✗ $v 还是不行"
  fi
done

echo
echo "=== 3. 修 nxc 的 shim ==="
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
    echo "  ✓ $name.py -> bin/$base"
  else
    echo "  - bin/$base 不存在，跳过"
  fi
done

echo
echo "=== 4. 最终验证 ==="
for t in _nxc-cli _nxcdb-cli _pypykatz-cli _sqlmap-cli secretsdump; do
  f="$SC/$t.py"
  [ -f "$f" ] || { echo "  $t.py 缺失"; continue; }
  out=$(timeout 30 "$PY" "$f" --help 2>&1 | grep -vE '^\s*$' | head -1 | tr -d '\r')
  printf "  %-14s %s\n" "$t" "${out:0:66}"
done

echo
echo "=== 5. 重启让 autobind 刷新 ==="
systemctl restart artex
sleep 8
systemctl is-active artex
grep '\[autobind\] 已登记' data/artex-err.log | tail -1
