#!/bin/bash
# 清理部署过程产生的垃圾
APP=/opt/artex
cd "$APP" || exit 1

echo "=== 清理前 ==="
df -h / | tail -1
echo

echo "=== 1. apt 缓存 ==="
BEFORE=$(du -sh /var/cache/apt 2>/dev/null | cut -f1)
apt-get clean 2>/dev/null
apt-get autoclean -qq 2>/dev/null
AFTER=$(du -sh /var/cache/apt 2>/dev/null | cut -f1)
echo "  $BEFORE -> $AFTER"

echo
echo "=== 2. 部署临时文件 ==="
for p in /opt/artex-deploy/artex.tar.gz /opt/artex-deploy/fill.tar.gz \
         /tmp/node.tar.xz /tmp/py311.tar.gz /tmp/artexfill /tmp/gospider-src \
         /tmp/nxc-src /tmp/*.jar /tmp/artex*.sh /tmp/cp.sh /tmp/pw-help.sh; do
  if [ -e "$p" ]; then
    SZ=$(du -sh "$p" 2>/dev/null | cut -f1)
    rm -rf "$p"
    echo "  删 $p ($SZ)"
  fi
done

echo
echo "=== 3. npm 缓存（npx 拉过 playwright/cowsay）==="
B2=$(du -sh /root/.npm 2>/dev/null | cut -f1)
npm cache clean --force 2>/dev/null || true
rm -rf /root/.npm/_cacache 2>/dev/null
A2=$(du -sh /root/.npm 2>/dev/null | cut -f1)
echo "  $B2 -> $A2"

echo
echo "=== 4. 包内不需要的 ==="
# nuclei-templates 里有 .git 吗
if [ -d nuclei-templates/.git ]; then
  rm -rf nuclei-templates/.git
  echo "  删 nuclei-templates/.git"
fi
# python 的 __pycache__（venv 里的别动，那是必需的）
find . -maxdepth 2 -name '__pycache__' -not -path './data/tools/python313/*' -exec rm -rf {} + 2>/dev/null || true
echo "  清顶层 __pycache__"

echo
echo "=== 5. 清理后 ==="
df -h / | tail -1
du -sh /opt/artex | sed 's/^/  /'

echo
echo "=== 6. 服务还在跑吗 ==="
systemctl is-active artex
systemctl is-active nginx
curl -sS --max-time 8 -k -o /dev/null -w "  HTTPS 8443: %{http_code}\n" https://127.0.0.1:8443/ 2>/dev/null
