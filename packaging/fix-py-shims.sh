#!/bin/bash
# 修 Scripts/*.py 的转发目标
#
# 问题：python-tools.sh 生成的 shim 去 bin/ 找 "impacket-secretsdump"，
# 但 venv 里实际落地的是 "bin/secretsdump.py"（impacket 用 .py 后缀装脚本）。
# 结果 10 个 Python 工具全部报"venv 不完整"。
APP=/opt/artex
cd "$APP" || exit 1
SC=data/tools/python313/Scripts
BIN=data/tools/python313/bin
PYBIN=$APP/$BIN/python

echo "=== 1. bin/ 里实际有什么（和 shim 想要的对比）==="
for s in secretsdump psexec wmiexec atexec smbclient GetNPUsers GetUserSPNs nxc nxcdb sqlmap pypykatz; do
  found=""
  for cand in "$BIN/$s" "$BIN/$s.py" "$BIN/impacket-$s" "$BIN/_${s}-cli.py" "$BIN/${s}-cli.py"; do
    [ -e "$cand" ] && found="$cand" && break
  done
  if [ -n "$found" ]; then
    printf "  %-12s -> %s\n" "$s" "${found#$APP/}"
  else
    printf "  %-12s -> (无)\n" "$s"
  fi
done

echo
echo "=== 2. 重写 shim（直接 exec venv 里的真脚本）==="
write_shim() {
  local name="$1"      # 输出文件名（不带 .py）
  local target="$2"    # venv 里的真脚本相对路径
  local tgt_abs="$APP/$target"
  if [ ! -e "$tgt_abs" ]; then
    echo "  跳过 $name（$target 不存在）"
    return
  fi
  cat > "$SC/$name.py" <<PYEOF
#!/usr/bin/env python3
"""转发到 venv 里的真脚本: $target

装成 .py 是为了匹配 Windows 的目录布局，让 server/autobind.go 的固定路径
(data/tools/python313/Scripts/*.py) 在 macOS / Linux 上也能原样命中。
"""
import os
import subprocess
import sys

_here = os.path.dirname(os.path.abspath(__file__))
_venv = os.path.dirname(_here)
_target = os.path.join(_venv, "${target#$BIN/}")
_py = os.path.join(_venv, "bin", "python")

if not os.path.exists(_target):
    sys.stderr.write("找不到 ${target}（venv 不完整，重跑 python-tools.sh）\n")
    sys.exit(127)

# 用 venv 的解释器跑，不依赖 shebang 和 PATH
sys.exit(subprocess.call([_py, _target] + sys.argv[1:]))
PYEOF
  chmod +x "$SC/$name.py"
  printf "  ✓ %-14s -> %s\n" "$name.py" "$target"
}

write_shim secretsdump     "$BIN/secretsdump.py"
write_shim psexec          "$BIN/psexec.py"
write_shim wmiexec         "$BIN/wmiexec.py"
write_shim atexec          "$BIN/atexec.py"
write_shim smbclient       "$BIN/smbclient.py"
write_shim GetNPUsers      "$BIN/GetNPUsers.py"
write_shim GetUserSPNs     "$BIN/GetUserSPNs.py"
write_shim _nxc-cli        "$BIN/nxc"
write_shim _nxcdb-cli      "$BIN/nxcdb"
write_shim _sqlmap-cli     "$BIN/sqlmap"
write_shim _pypykatz-cli   "$BIN/pypykatz"

echo
echo "=== 3. 修复后测试 ==="
for s in secretsdump psexec wmiexec smbclient GetNPUsers GetUserSPNs _sqlmap-cli _pypykatz-cli _nxc-cli; do
  f="$SC/$s.py"
  [ -f "$f" ] || { echo "  $s.py 不存在"; continue; }
  out=$(timeout 20 "$PYBIN" "$f" --help 2>&1 | head -2 | tr '\n' ' ' | cut -c1-70)
  if echo "$out" | grep -qiE 'usage|error|missing|option'; then
    printf "  [ok] %-14s %s\n" "$s" "$out"
  else
    printf "  [??] %-14s %s\n" "$s" "$out"
  fi
done

echo
echo "=== 4. atexec 有没有 ==="
ls "$BIN"/atexec* 2>/dev/null || echo "  venv 里没有 atexec（impacket 版本的 atexec.py 在 examples 里，可跳过）"
