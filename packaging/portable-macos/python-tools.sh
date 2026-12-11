#!/usr/bin/env bash
# 注意：本文件在 packing/portable-macos/ 和 portable-linux/ 各有一份（打包脚本
# 从各自平台目录取），改动要两边同步。源头是 packaging/python-tools.sh。
# ARTEX Python 工具安装（macOS / Linux 共用片段，由 install-deps.sh source）
#
# 为什么要长成 Windows 那个样子：
#   autobind（server/autobind.go）登记工具时不看平台，路径全是写死的
#   「data/tools/python313/python.exe」+「data/tools/python313/Scripts/<name>.py」。
#   而 Unix 的 venv 是「bin/python」+「bin/<name>」（无后缀的 console script）。
#   直接在 venv 里装，autobind 一个都认不出来 —— 表现就是 mac/Linux 上
#   impacket / netexec / sqlmap / pypykatz 全部「工具不存在」，agent 只能干瞪眼。
#
# 做法：venv 仍然建在 data/tools/python313/，但额外造出 Windows 那套布局：
#   python313/python.exe      → 软链到 bin/python
#   python313/Scripts/*.py    → 转发脚本，内部 exec venv 里真正的命令
#
# 转发脚本而不是软链：autobind 拼的用法是 `python.exe <abs>.py`，
# 用 Python 解释器去跑一个自带 shebang 的 shell 脚本会直接语法错误。
# 必须是真正的 .py，里面再做进程转发。

ARTEX_PY_DIR="data/tools/python313"
ARTEX_SCRIPTS="$ARTEX_PY_DIR/Scripts"

say "安装 Python 工具（impacket / netexec / pypykatz / sqlmap / dirsearch）"

PY="$(command -v python3.13 || command -v python3 || true)"
[ -n "$PY" ] || die "找不到 python3，先装 Python 3"

# venv 落在 data/tools 下：autobind 只扫那里
"$PY" -m venv "$ARTEX_PY_DIR"
"$ARTEX_PY_DIR/bin/python" -m pip install --upgrade pip >/dev/null 2>&1 || true

# requirements.txt 里的都能从 PyPI 装
"$ARTEX_PY_DIR/bin/pip" install -r requirements.txt >/dev/null
# netexec 不在 PyPI（官方只发 GitHub），单独补，装不上只告警
"$ARTEX_PY_DIR/bin/pip" install 'git+https://github.com/Pennyw0rth/NetExec.git@v1.5.1' >/dev/null 2>&1 \
  || printf "    !! netexec 未装上（GitHub 不通？稍后手动补）\n"
# dirsearch 也在 PyPI
"$ARTEX_PY_DIR/bin/pip" install dirsearch >/dev/null 2>&1 \
  || printf "    !! dirsearch 未装上\n"

# ── 造 Windows 布局 ────────────────────────────────────────
mkdir -p "$ARTEX_SCRIPTS"
# autobind 用 python.exe 这个名字找解释器，Unix 上是软链
ln -sf "../bin/python" "$ARTEX_PY_DIR/python.exe"

# make_shim <shim 文件名> <venv 里的真实命令>
make_shim() {
  local shim="$ARTEX_SCRIPTS/$1" target="$2"
  cat > "$shim" <<PYEOF
#!/usr/bin/env python3
"""转发到 venv 里的 $target。

装成 .py 是为了匹配 Windows 的目录布局，让 server/autobind.go 的固定路径
（data/tools/python313/Scripts/*.py）在 macOS / Linux 上也能原样命中。
"""
import os
import subprocess
import sys

_here = os.path.dirname(os.path.abspath(__file__))
_target = os.path.join(os.path.dirname(_here), "bin", "$target")
if not os.path.exists(_target):
    sys.stderr.write("找不到 $target（venv 不完整，重跑 install-deps.sh）\n")
    sys.exit(127)
sys.exit(subprocess.call([_target] + sys.argv[1:]))
PYEOF
  chmod +x "$shim"
}

make_shim "secretsdump.py"  "impacket-secretsdump"
make_shim "psexec.py"       "impacket-psexec"
make_shim "wmiexec.py"      "impacket-wmiexec"
make_shim "atexec.py"       "impacket-atexec"
make_shim "smbclient.py"    "impacket-smbclient"
make_shim "GetNPUsers.py"   "impacket-GetNPUsers"
make_shim "GetUserSPNs.py"  "impacket-GetUserSPNs"
make_shim "_nxc-cli.py"     "nxc"
make_shim "_nxcdb-cli.py"   "nxcdb"
make_shim "_sqlmap-cli.py"  "sqlmap"
make_shim "_pypykatz-cli.py" "pypykatz"

# ── dirsearch / oneforall：autobind 期望独立目录 ────────────
# 它们的 catalog 条目是 data/tools/dirsearch/dirsearch.py，不带 python313 前缀。
mkdir -p data/tools/dirsearch
if [ -x "$ARTEX_PY_DIR/bin/dirsearch" ]; then
  cat > data/tools/dirsearch/dirsearch.py <<'PYEOF'
#!/usr/bin/env python3
"""转发到 venv 里的 dirsearch。catalog 期望这个文件名与位置。"""
import os
import subprocess
import sys

_here = os.path.dirname(os.path.abspath(__file__))
_target = os.path.join(_here, "..", "python313", "bin", "dirsearch")
if not os.path.exists(_target):
    sys.stderr.write("找不到 dirsearch（venv 不完整，重跑 install-deps.sh）\n")
    sys.exit(127)
sys.exit(subprocess.call([_target] + sys.argv[1:]))
PYEOF
  chmod +x data/tools/dirsearch/dirsearch.py
else
  printf "    !! dirsearch 没装上，data/tools/dirsearch 留空（工具列表里不会出现）\n"
fi

# oneforall 不在 PyPI，要 git clone；装不上不影响主体功能（子域有 subfinder / ksubdomain）
mkdir -p data/tools/oneforall
if [ ! -f data/tools/oneforall/oneforall.py ]; then
  if command -v git >/dev/null 2>&1; then
    git clone --depth 1 https://github.com/shmilylty/OneForAll.git data/tools/oneforall.tmp >/dev/null 2>&1 \
      && mv data/tools/oneforall.tmp/* data/tools/oneforall/ 2>/dev/null \
      && rm -rf data/tools/oneforall.tmp || printf "    !! oneforall 拉取失败（不影响主体功能）\n"
  else
    printf "    !! 没有 git，跳过 oneforall\n"
  fi
fi

# ── JDK：冰蝎 / 哥斯拉是 Java jar ──────────────────────────
# autobind 里 jdk11 那条期望 redteam/toolkit/jdk11/bin/java。
# brew / apt 装的 openjdk 不在这个位置，做个软链让 agent 找得到。
mkdir -p redteam/toolkit/jdk11/bin
JAVA_BIN=""
for c in "$(command -v java 2>/dev/null || true)" \
         /opt/homebrew/opt/openjdk/bin/java \
         /usr/local/opt/openjdk/bin/java \
         /usr/lib/jvm/*/bin/java; do
  if [ -n "$c" ] && [ -x "$c" ]; then JAVA_BIN="$c"; break; fi
done
if [ -n "$JAVA_BIN" ]; then
  ln -sf "$JAVA_BIN" redteam/toolkit/jdk11/bin/java
  # 同目录的 keytool / javac 一起链上（一些脱壳脚本要用）
  for t in javac keytool jar; do
    src="$(dirname "$JAVA_BIN")/$t"
    [ -x "$src" ] && ln -sf "$src" "redteam/toolkit/jdk11/bin/$t"
  done
  printf "    JDK 已链到 redteam/toolkit/jdk11/bin（冰蝎/哥斯拉可直跑）\n"
else
  printf "    !! 没找到 java，冰蝎/哥斯拉跑不起来（装 openjdk 后重跑本脚本）\n"
fi

printf "    Python 工具就绪：%s\n" "$(ls -1 "$ARTEX_SCRIPTS" | tr '\n' ' ')"
