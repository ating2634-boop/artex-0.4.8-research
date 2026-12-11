#!/bin/bash
# 验证 nuclei 模板是否真到位，并把"卡住"的问题解决掉
APP=/opt/artex
cd "$APP" || exit 1

echo "=== 1. 模板到底在不在（直接查实体目录，不走软链）==="
CNT=$(find "$APP/nuclei-templates" -name '*.yaml' 2>/dev/null | wc -l)
echo "  /opt/artex/nuclei-templates: $CNT 个 yaml"
du -sh "$APP/nuclei-templates" 2>/dev/null | sed 's/^/  /'
echo "  http/ 下: $(find "$APP/nuclei-templates/http" -name '*.yaml' 2>/dev/null | wc -l) 个"
echo "  cves/ 下: $(find "$APP/nuclei-templates/http/cves" -name '*.yaml' 2>/dev/null | wc -l) 个"

echo
echo "=== 2. 软链（nuclei 默认找 ~/nuclei-templates）==="
ls -la /root/nuclei-templates 2>/dev/null | sed 's/^/  /'
echo "  通过软链查（find 不跟软链，用 -L）：$(find -L /root/nuclei-templates -name '*.yaml' 2>/dev/null | wc -l) 个"

echo
echo "=== 3. nuclei 为什么卡住：是不是在联网 ==="
echo "  --- 带 -duc（禁用更新检查）试 ---"
timeout 45 data/tools/nuclei -tl -duc -t "$APP/nuclei-templates" -silent 2>&1 | head -3
echo "     数量: $(timeout 60 data/tools/nuclei -tl -duc -t "$APP/nuclei-templates" -silent 2>/dev/null | grep -c yaml)"

echo
echo "=== 4. 写 nuclei 配置，固定模板路径 + 关掉更新检查 ==="
mkdir -p /root/.config/nuclei
cat > /root/.config/nuclei/config.yaml <<YAML
# ARTEX 部署：固定本地模板，不联网更新
templates:
  - /opt/artex/nuclei-templates
update-check: false
disable-update-check: true
YAML
echo "  已写 /root/.config/nuclei/config.yaml"
cat /root/.config/nuclei/config.yaml | sed 's/^/    /'

echo
echo "=== 5. 用配置文件再试（不带任何参数）==="
timeout 60 data/tools/nuclei -tl -silent 2>&1 | head -3
echo "     数量: $(timeout 60 data/tools/nuclei -tl -silent 2>/dev/null | grep -c yaml)"

echo
echo "=== 6. 真扫一发（自建最小模板，验证引擎跑得通）==="
mkdir -p /tmp/ntest
cat > /tmp/ntest/smoke.yaml <<'YAML'
id: artex-local-smoke
info:
  name: ARTEX Local Smoke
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
timeout 60 data/tools/nuclei -u http://127.0.0.1:8787 -t /tmp/ntest/smoke.yaml -duc -nc -silent 2>&1 | head -6

echo
echo "=== 7. 用真实模板扫一发（technologies 分类，本地无害）==="
timeout 120 data/tools/nuclei -u http://127.0.0.1:8787 -t "$APP/nuclei-templates/http/technologies/" -duc -nc -silent 2>&1 | head -6
echo "  （门控返回假 nginx 页，识别成 nginx 是正确行为）"
