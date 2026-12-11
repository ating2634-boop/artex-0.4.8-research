#!/bin/bash
# 深查 nuclei 模板与 gogo 指纹库是否真生效
APP=/opt/artex
cd "$APP" || exit 1

echo "=== 1. nuclei 模板目录 ==="
ls -la /root/nuclei-templates 2>/dev/null | head -3
echo "  软链指向: $(readlink -f /root/nuclei-templates)"
echo "  yaml 数: $(find /root/nuclei-templates -name '*.yaml' 2>/dev/null | wc -l)"
echo "  顶层目录:"
ls /root/nuclei-templates 2>/dev/null | head -10 | sed 's/^/    /'

echo
echo "=== 2. nuclei 版本与模板统计（正确参数）==="
echo "  --- -version ---"
data/tools/nuclei -version 2>&1 | head -3
echo "  --- 统计（-stats 用 -tl 列模板）---"
data/tools/nuclei -tl -silent 2>&1 | head -3
echo "  --- 显式指定模板目录 ---"
data/tools/nuclei -tl -t /root/nuclei-templates -silent 2>&1 | head -3
CNT=$(data/tools/nuclei -tl -t /root/nuclei-templates -silent 2>/dev/null | grep -c 'yaml')
echo "     模板数: $CNT"

echo
echo "=== 3. nuclei 真扫一个模板（本地环境，无外网依赖）==="
echo "  写一个最小模板测引擎"
mkdir -p /tmp/ntest
cat > /tmp/ntest/t.yaml <<'YAML'
id: local-smoke-test
info:
  name: Local Smoke Test
  author: artex
  severity: info
http:
  - method: GET
    path:
      - "{{BaseURL}}/"
    matchers:
      - type: word
        words:
          - "nginx"
YAML
echo "  --- 对 127.0.0.1:8787 跑（门控返回假 nginx 页，应该命中）---"
timeout 60 data/tools/nuclei -u http://127.0.0.1:8787 -t /tmp/ntest/t.yaml -nc -silent 2>&1 | head -5

echo
echo "=== 4. nuclei 自带模板能不能加载（抽一个真实模板）==="
T=$(find /root/nuclei-templates/http -name '*.yaml' 2>/dev/null | head -1)
echo "  样本: $T"
if [ -n "$T" ]; then
  echo "  --- 干跑（-validate 只校验不扫）---"
  timeout 60 data/tools/nuclei -validate -t "$T" 2>&1 | tail -3
fi

echo
echo "=== 5. gogo 指纹库 ==="
ls -la redteam/toolkit/gogo/ | grep -E '\.dat|gogo$' | sed 's/^/  /'
DAT=$(ls redteam/toolkit/gogo/*.dat 2>/dev/null | wc -l)
echo "  .dat 文件数: $DAT"
if [ "$DAT" -gt 0 ]; then
  echo "  ✓ 指纹库到位"
else
  echo "  ✗ 没有 .dat"
fi
echo "  二进制: $(file -b redteam/toolkit/gogo/gogo | cut -c1-50)"

echo
echo "=== 6. gogo 加载指纹库验证 ==="
timeout 30 redteam/toolkit/gogo/gogo -hh 2>&1 | grep -iE 'finger|dat|指纹' | head -3
