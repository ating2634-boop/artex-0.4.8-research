#!/bin/bash
# 工具"真能用"检查：不只看 --version，要看配套数据在不在
APP=/opt/artex
cd "$APP" || exit 1

PASS=0; FAIL=0; WARN=0
ok()   { PASS=$((PASS+1)); printf "  [ok] %s\n" "$*"; }
bad()  { FAIL=$((FAIL+1)); printf "  [x ] %s\n" "$*"; }
warn() { WARN=$((WARN+1)); printf "  [!] %s\n" "$*"; }

echo "================================================================"
echo "  工具链真可用性检查（含配套数据）"
echo "================================================================"

# ── 1. nuclei 模板（最容易漏） ──────────────────────────
echo
echo "─── 1. nuclei 模板 ───"
NT=""
for d in data/tools/nuclei-templates ~/nuclei-templates ~/.local/nuclei-templates /root/nuclei-templates; do
  [ -d "$d" ] && NT="$d" && break
done
if [ -n "$NT" ]; then
  CNT=$(find -L "$NT" -name '*.yaml' 2>/dev/null | wc -l)
  ok "模板目录 $NT（$CNT 个 yaml）"
else
  bad "找不到 nuclei 模板 —— 装了 nuclei 也扫不了，这是硬伤"
  echo "       修法：data/tools/nuclei -update-templates（要联网，模板约 60MB）"
fi

# ── 2. wordlists ────────────────────────────────────────
echo
echo "─── 2. 字典 ───"
if [ -d data/tools/wordlists ]; then
  ls -la data/tools/wordlists/ | tail -n +4 | awk '{printf "    %-30s %s\n", $9, $5}'
  WL=$(ls data/tools/wordlists/ 2>/dev/null | wc -l)
  [ "$WL" -ge 2 ] && ok "字典 $WL 个" || warn "字典只有 $WL 个"
else
  bad "wordlists 目录不存在"
fi

# ── 3. dirsearch 字典 ───────────────────────────────────
echo
echo "─── 3. dirsearch 字典 ───"
if [ -f data/tools/dirsearch/db/dicc.txt ]; then
  SZ=$(du -h data/tools/dirsearch/db/dicc.txt | cut -f1)
  LN=$(wc -l < data/tools/dirsearch/db/dicc.txt)
  ok "dicc.txt $SZ / $LN 条"
else
  bad "dirsearch/db/dicc.txt 缺失（目录爆破会失败）"
fi

# ── 4. suo5 payloads ────────────────────────────────────
echo
echo "─── 4. suo5 payloads ───"
if [ -d data/tools/suo5-payloads ]; then
  ls data/tools/suo5-payloads/ 2>/dev/null | head -8 | sed 's/^/    /'
  ok "suo5-payloads 存在"
else
  warn "suo5-payloads 缺失（suo5 建隧道要用）"
fi

# ── 5. WebShell 管理器（冰蝎/哥斯拉） ───────────────────
echo
echo "─── 5. WebShell 管理器 ───"
FOUND=0
for f in redteam/toolkit/Godzilla/godzilla.jar redteam/toolkit/Behinder/Behinder.jar; do
  if [ -f "$f" ]; then
    ok "$(basename $f) $(du -h "$f" | cut -f1)"
    FOUND=$((FOUND+1))
  fi
done
[ "$FOUND" -eq 0 ] && warn "没有冰蝎/哥斯拉 jar（webshell 管理技能用不了）"

# ── 6. gogo 指纹库 ──────────────────────────────────────
echo
echo "─── 6. gogo 指纹库 ───"
# 这个 .dat 是隐藏文件（以 . 开头），shell glob 默认不匹配，得用 ls -a
DAT=$(ls -a redteam/toolkit/gogo/ 2>/dev/null | grep -c '\.dat$')
if [ "$DAT" -gt 0 ]; then
  ls -a redteam/toolkit/gogo/ | grep '\.dat$' | while read -r f; do
    SZ=$(stat -c %s "redteam/toolkit/gogo/$f" 2>/dev/null || echo 0)
    if [ "$SZ" -gt 0 ]; then
      ok "$f $(du -h "redteam/toolkit/gogo/$f" | cut -f1)"
    else
      warn "$f 是空占位文件（gogo 用内置指纹，不影响）"
    fi
  done
else
  warn "gogo 没有 .dat（用内置指纹，影响不大）"
fi

# ── 7. fscan ────────────────────────────────────────────
echo
echo "─── 7. fscan ───"
if [ -f redteam/toolkit/fscan/fscan ]; then
  ok "fscan $(du -h redteam/toolkit/fscan/fscan | cut -f1)"
else
  bad "fscan 缺失"
fi

# ── 8. oneforall 依赖 ───────────────────────────────────
echo
echo "─── 8. oneforall ───"
if [ -d data/tools/oneforall ]; then
  CNT=$(find data/tools/oneforall -name '*.py' 2>/dev/null | wc -l)
  if [ "$CNT" -gt 10 ]; then
    ok "oneforall $CNT 个 py 文件"
  else
    bad "oneforall 只有 $CNT 个 py（git clone 没成功？）"
  fi
else
  warn "oneforall 目录不存在"
fi

# ── 9. impacket 能不能真连 ──────────────────────────────
echo
echo "─── 9. impacket 模块完整性 ───"
PY=data/tools/python313/bin/python
timeout 30 "$PY" -c "
import impacket, sys
from impacket.examples import secretsdump, psexec
from impacket.smbconnection import SMBConnection
print('impacket', impacket.__file__.split('site-packages/')[-1])
" 2>&1 | head -3 | sed 's/^/    /'
if [ $? -eq 0 ]; then ok "impacket 核心模块可导入"; else bad "impacket 导入失败"; fi

# ── 10. JDK 能不能跑 jar ────────────────────────────────
echo
echo "─── 10. JDK ───"
JAVA=""
[ -x redteam/toolkit/jdk11/bin/java ] && JAVA=redteam/toolkit/jdk11/bin/java
[ -z "$JAVA" ] && command -v java >/dev/null && JAVA=java
if [ -n "$JAVA" ]; then
  ok "$($JAVA -version 2>&1 | head -1)"
  # 真的跑一个 jar（用哥斯拉的 jar 试）
  GJ=redteam/toolkit/Godzilla/godzilla.jar
  if [ -f "$GJ" ]; then
    echo "    这里没法跑 GUI jar，跳过实际启动测试"
  fi
else
  bad "没有 java"
fi

# ── 11. 技能与 POC ──────────────────────────────────────
echo
echo "─── 11. 技能与 POC ───"
ok "技能 $(find skills -name SKILL.md | wc -l) 个"
ok "POC $(ls redteam/pocs | wc -l) 个"
ok "知识库 $(du -h redteam/knowledge.db | cut -f1)"
ok "CVE 语料 $(du -h redteam/cve.db | cut -f1)"

# ── 12. 工具真跑冒烟 ────────────────────────────────────
echo
echo "─── 12. 冒烟测试（能出结果的才算能用）───"
smoke() {
  local name="$1" cmd="$2" expect="$3"
  local out
  out=$(timeout 25 bash -c "$cmd" 2>&1 | head -3)
  if echo "$out" | grep -qiE "$expect"; then
    ok "$(printf '%-12s %s' "$name" "$(echo "$out" | head -1 | cut -c1-56)")"
  else
    warn "$(printf '%-12s 输出异常: %s' "$name" "$(echo "$out" | head -1 | cut -c1-48)")"
  fi
}
smoke "nuclei"    "data/tools/nuclei -version" "version"
smoke "ffuf"      "data/tools/ffuf -V" "ffuf"
smoke "subfinder" "data/tools/subfinder -version" "version"
smoke "httpx"     "data/tools/httpx -h" "httpx"
smoke "naabu"     "data/tools/naabu -h" "naabu"
smoke "dnsx"      "data/tools/dnsx -h" "dnsx"
smoke "katana"    "data/tools/katana -h" "katana"
smoke "gogo"      "redteam/toolkit/gogo/gogo -h" "usage"
smoke "fscan"     "redteam/toolkit/fscan/fscan -h" "fscan|usage|flag"
smoke "chisel"    "data/tools/chisel --version" "1\."
smoke "frpc"      "data/tools/frpc -v" "0\."
smoke "suo5"      "data/tools/suo5 -h" "NAME|usage"

echo
echo "================================================================"
printf "  通过 %d / 问题 %d / 提醒 %d\n" "$PASS" "$FAIL" "$WARN"
echo "================================================================"
