#!/bin/bash
# 验证 ARTEX 内置静态服务（直连 8787）的 gzip 真的生效
set -uo pipefail
APP=/opt/artex
cd "$APP" || exit 1

if [ -f artex.new ]; then
  STAMP=$(date +%s)
  [ -f artex ] && cp -a artex "artex.bak.$STAMP"
  chmod +x artex.new && mv artex.new artex && chmod +x artex
  echo "  ✓ 已替换（备份 artex.bak.$STAMP）"
fi

systemctl restart artex
sleep 8
echo "  artex: $(systemctl is-active artex)"

GATE=$(cat data/gate.path)
TOKEN="${GATE#/g-}"
JAR=/tmp/z.jar
rm -f "$JAR"
curl -sS --max-time 10 -c "$JAR" -o /dev/null -X POST "http://127.0.0.1:8787$GATE" \
  --data-urlencode "password=$TOKEN" 2>/dev/null

echo
echo "=== 直连 8787（不走 nginx，全靠 ARTEX 自己压）==="
IDX=$(curl -sS --max-time 10 -b "$JAR" "http://127.0.0.1:8787/")
CHUNKS=$(echo "$IDX" | grep -o '/_next/static/[^"]*\.\(js\|css\)' | head -5)

printf "  %-46s %10s %10s\n" "文件" "原样" "gzip"
echo "  ------------------------------------------------------------------"
TOT_R=0; TOT_G=0
for c in $CHUNKS; do
  R=$(curl -sS --max-time 20 -b "$JAR" -o /dev/null -w '%{size_download}' "http://127.0.0.1:8787$c")
  G=$(curl -sS --max-time 20 -b "$JAR" -H 'Accept-Encoding: gzip' -o /dev/null -w '%{size_download}' "http://127.0.0.1:8787$c")
  TOT_R=$((TOT_R + R)); TOT_G=$((TOT_G + G))
  printf "  %-46s %9d B %9d B\n" "$(basename "$c")" "$R" "$G"
done
echo "  ------------------------------------------------------------------"
printf "  %-46s %9d B %9d B\n" "合计" "$TOT_R" "$TOT_G"
if [ "$TOT_R" -gt 0 ]; then
  echo "  压缩率: $(awk "BEGIN{printf \"%.0f%%\", 100-($TOT_G*100/$TOT_R)}")"
fi

echo
echo "=== 从 index.html 估首屏总量 ==="
ALL=$(echo "$IDX" | grep -o '/_next/static/[^"]*\.\(js\|css\)')
R2=0; G2=0
for c in $ALL; do
  R=$(curl -sS --max-time 20 -b "$JAR" -o /dev/null -w '%{size_download}' "http://127.0.0.1:8787$c" 2>/dev/null)
  G=$(curl -sS --max-time 20 -b "$JAR" -H 'Accept-Encoding: gzip' -o /dev/null -w '%{size_download}' "http://127.0.0.1:8787$c" 2>/dev/null)
  R2=$((R2 + R)); G2=$((G2 + G))
done
echo "  首屏 $(echo "$ALL" | wc -l) 个 chunk: $((R2/1024)) KB → $((G2/1024)) KB"

echo
echo "=== 头部检查（Vary / Content-Encoding）==="
C=$(echo "$ALL" | head -1)
curl -sS --max-time 10 -b "$JAR" -H 'Accept-Encoding: gzip' -I "http://127.0.0.1:8787$C" 2>/dev/null | grep -iE 'content-encoding|vary|content-type|content-length' | sed 's/^/  /'

echo
echo "=== 内存（预压缓存占用）==="
PID=$(pgrep -f '/opt/artex/artex -addr' | head -1)
ps -p "$PID" -o rss= 2>/dev/null | awk '{printf "  artex RSS %.0f MB\n", $1/1024}'

rm -f "$JAR"
