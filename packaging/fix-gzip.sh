#!/bin/bash
# 开 nginx gzip（JS/CSS/JSON 全压）
set -uo pipefail
CONF=/etc/nginx/nginx.conf

echo "=== 改前 ==="
grep -nE '^\s*(gzip|#\s*gzip)' "$CONF" | sed 's/^/  /'

cp "$CONF" "$CONF.bak.$(date +%s)"

python3 - "$CONF" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()

# 去掉注释掉的 gzip 配置，整块替换成一份完整可用的
block = """	gzip on;
	gzip_vary on;
	gzip_proxied any;
	gzip_comp_level 5;
	gzip_min_length 1024;
	gzip_http_version 1.1;
	gzip_types
		text/plain
		text/css
		text/xml
		text/javascript
		application/javascript
		application/json
		application/xml
		application/rss+xml
		application/wasm
		image/svg+xml
		font/woff
		font/woff2;
"""

# 找现有的 gzip on; 及其后面的注释块
pat = re.compile(r"\n[ \t]*gzip on;\n(?:[ \t]*#[ \t]*gzip_[^\n]*\n)*", re.M)
if pat.search(s):
    s2 = pat.sub("\n" + block, s, count=1)
else:
    # 没有就插到 http { 里面
    s2 = s.replace("http {", "http {\n" + block, 1)

open(p, "w", encoding="utf-8").write(s2)
print("  已写入完整 gzip 配置")
PY

echo
echo "=== 改后 ==="
grep -nE '^\s*gzip' "$CONF" | sed 's/^/  /'

echo
echo "=== 测试 ==="
nginx -t 2>&1 | sed 's/^/  /'

echo
echo "=== 重载 ==="
systemctl reload nginx && echo "  ✓ 已重载"

sleep 2

echo
echo "=== 验证实际压缩效果 ==="
GATE=$(cat /opt/artex/data/gate.path)
TOKEN="${GATE#/g-}"
JAR=/tmp/gz.jar
rm -f "$JAR"
curl -sk --max-time 10 -c "$JAR" -o /dev/null -X POST "https://127.0.0.1:8443$GATE" \
  --data-urlencode "password=$TOKEN" 2>/dev/null

# 从 index.html 里挑三个真实 chunk 测
IDX=$(curl -sk --max-time 10 -b "$JAR" "https://127.0.0.1:8443/")
CHUNKS=$(echo "$IDX" | grep -o '/_next/static/[^"]*\.\(js\|css\)' | head -4)

for c in $CHUNKS; do
  RAW=$(curl -sk --max-time 20 -b "$JAR" -o /dev/null -w '%{size_download}' "https://127.0.0.1:8443$c")
  GZ=$(curl -sk --max-time 20 -b "$JAR" -H 'Accept-Encoding: gzip' -o /dev/null -w '%{size_download}' "https://127.0.0.1:8443$c")
  if [ "$RAW" -gt 0 ] 2>/dev/null; then
    printf "  %-46s 原 %6d B → 压后 %6d B  (%.0f%%)\n" "$(basename "$c")" "$RAW" "$GZ" "$(awk "BEGIN{print 100-($GZ*100/$RAW)}")"
  fi
done

echo
echo "=== 首屏总传输量对比 ==="
TOT_RAW=0; TOT_GZ=0
for c in $CHUNKS; do
  R=$(curl -sk --max-time 20 -b "$JAR" -o /dev/null -w '%{size_download}' "https://127.0.0.1:8443$c")
  G=$(curl -sk --max-time 20 -b "$JAR" -H 'Accept-Encoding: gzip' -o /dev/null -w '%{size_download}' "https://127.0.0.1:8443$c")
  TOT_RAW=$((TOT_RAW + R)); TOT_GZ=$((TOT_GZ + G))
done
echo "  这 ${#CHUNKS} 个 chunk: $((TOT_RAW/1024)) KB → $((TOT_GZ/1024)) KB"

rm -f "$JAR"
