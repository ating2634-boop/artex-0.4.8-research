#!/bin/bash
# 补齐 ARTEX 的配套数据：nuclei 模板 / dirsearch 字典 / oneforall / suo5-payloads / gogo 指纹库
set -uo pipefail
APP=/opt/artex
cd "$APP" || exit 1

FILL=/opt/artex-deploy/fill.tar.gz
WORK=/tmp/artexfill

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

say "解压补充包"
rm -rf "$WORK"
mkdir -p "$WORK"
tar -xzf "$FILL" -C "$WORK" || { echo "解压失败"; exit 1; }
ls "$WORK"

# ── 1. nuclei 模板 ─────────────────────────────────────
say "装 nuclei 模板"
if [ -d "$WORK/nuclei-templates" ]; then
  CNT=$(find "$WORK/nuclei-templates" -name '*.yaml' | wc -l)
  echo "  源: $CNT 个 yaml"
  rm -rf "$APP/nuclei-templates"
  cp -r "$WORK/nuclei-templates" "$APP/nuclei-templates"
  # nuclei 默认找 ~/nuclei-templates 或 -t 指定；软链到 home 最省事
  rm -rf /root/nuclei-templates
  ln -sfn "$APP/nuclei-templates" /root/nuclei-templates
  NEW=$(find "$APP/nuclei-templates" -name '*.yaml' | wc -l)
  echo "  ✓ 装好 $NEW 个，已软链到 /root/nuclei-templates"
else
  echo "  ! 补充包里没有 nuclei-templates"
fi

# ── 2. dirsearch 字典 ──────────────────────────────────
say "装 dirsearch 字典"
if [ -f "$WORK/dirsearch/db/dicc.txt" ]; then
  mkdir -p data/tools/dirsearch/db
  cp "$WORK/dirsearch/db/dicc.txt" data/tools/dirsearch/db/dicc.txt
  echo "  ✓ dicc.txt $(wc -l < data/tools/dirsearch/db/dicc.txt) 条"
else
  echo "  ! 没有 dicc.txt"
fi

# ── 3. oneforall ───────────────────────────────────────
say "装 oneforall"
if [ -d "$WORK/oneforall" ]; then
  rm -rf data/tools/oneforall
  cp -r "$WORK/oneforall" data/tools/oneforall
  CNT=$(find data/tools/oneforall -name '*.py' | wc -l)
  echo "  ✓ $CNT 个 py 文件"
  if [ -f data/tools/oneforall/requirements.txt ]; then
    echo "  装依赖…"
    timeout 300 data/tools/python313/bin/pip install -q -r data/tools/oneforall/requirements.txt 2>&1 | tail -5
  fi
else
  echo "  ! 没有 oneforall"
fi

# ── 4. suo5-payloads ───────────────────────────────────
say "装 suo5-payloads"
if [ -d "$WORK/suo5-payloads" ]; then
  rm -rf data/tools/suo5-payloads
  cp -r "$WORK/suo5-payloads" data/tools/suo5-payloads
  ls data/tools/suo5-payloads | sed 's/^/    /'
  echo "  ✓"
else
  echo "  ! 没有 suo5-payloads"
fi

# ── 5. gogo 指纹库 ─────────────────────────────────────
say "装 gogo 指纹库"
if [ -d "$WORK/gogo" ]; then
  for f in "$WORK/gogo"/*.dat; do
    [ -f "$f" ] || continue
    cp "$f" redteam/toolkit/gogo/
    echo "  ✓ $(basename "$f") $(du -h "$f" | cut -f1)"
  done
  # 用 linux 版覆盖那个 Windows PE（包里放错了）
  if [ -f "$WORK/gogo/gogo_linux_amd64" ]; then
    cp "$WORK/gogo/gogo_linux_amd64" redteam/toolkit/gogo/gogo
    chmod +x redteam/toolkit/gogo/gogo
    echo "  ✓ gogo 二进制换成 Linux 版（原来那个是 PE）"
    file redteam/toolkit/gogo/gogo | cut -c1-70 | sed 's/^/    /'
  fi
else
  echo "  ! 没有 gogo 资源"
fi

# ── 6. 验证 ────────────────────────────────────────────
say "验证"
echo "  --- nuclei 能用模板吗 ---"
timeout 60 data/tools/nuclei -tl 2>&1 | head -3
TL=$(timeout 90 data/tools/nuclei -tl 2>/dev/null | wc -l)
echo "     模板数: $TL"

echo
echo "  --- nuclei 真扫一下（本地 8787，无危害）---"
timeout 120 data/tools/nuclei -u http://127.0.0.1:8787 -t http/technologies/ -silent -nc 2>&1 | head -5
echo "     （门控会返回假 nginx 页，扫不出东西是正常的）"

echo
echo "  --- gogo 带指纹库 ---"
timeout 20 redteam/toolkit/gogo/gogo -h 2>&1 | head -2

echo
say "重启服务"
systemctl restart artex
sleep 8
systemctl is-active artex
grep '\[autobind\] 已登记' data/artex-err.log | tail -1
