#!/bin/bash
# ARTEX 前面挂 nginx + HTTPS（8443，自签证书）
#
# 为什么用 8443：443 被别的 python 服务占着，80 被 socat 占着，不能抢。
# 为什么自签：服务器没有域名，Let's Encrypt 签不了。
#            自签的代价是浏览器第一次会警告，点"继续"就行 —— 但传输是真加密的。
set -uo pipefail
APP=/opt/artex
IP=192.238.245.52
PORT=8443

say() { printf "\n[%s] %s\n" "$(date +%H:%M:%S)" "$*"; }

# ── 1. 装 nginx ─────────────────────────────────────────
say "装 nginx"
if command -v nginx >/dev/null 2>&1; then
  echo "  已有 $(nginx -v 2>&1)"
else
  apt-get install -y -qq nginx 2>&1 | tail -3
  command -v nginx >/dev/null && echo "  ✓ $(nginx -v 2>&1)" || { echo "  ✗ 装不上"; exit 1; }
fi

# nginx 默认会占 80，先停掉避免和 socat 冲突
systemctl stop nginx 2>/dev/null

# ── 2. 自签证书 ─────────────────────────────────────────
say "生成自签证书（10 年，CN=$IP）"
mkdir -p /etc/ssl/artex
if [ -f /etc/ssl/artex/artex.crt ]; then
  echo "  已有证书，跳过"
else
  openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
    -keyout /etc/ssl/artex/artex.key \
    -out /etc/ssl/artex/artex.crt \
    -subj "/C=CN/O=ARTEX/CN=$IP" \
    -addext "subjectAltName=IP:$IP,DNS:localhost,IP:127.0.0.1" 2>&1 | tail -2
  chmod 600 /etc/ssl/artex/artex.key
  chmod 644 /etc/ssl/artex/artex.crt
  echo "  ✓ 生成完成"
fi
echo "  有效期至: $(openssl x509 -in /etc/ssl/artex/artex.crt -noout -enddate | cut -d= -f2)"

# ── 3. nginx 配置 ───────────────────────────────────────
say "写 nginx 配置（监听 $PORT）"
cat > /etc/nginx/sites-available/artex <<'NGINX'
# ARTEX 反向代理
#
# 上游是 127.0.0.1:8787（ARTEX 本体，带反测绘门控）。
# 门控看的是 -addr 参数而不是来源 IP，所以走 nginx 反代之后门控照样生效。
server {
    listen 8443 ssl;
    listen [::]:8443 ssl;
    http2 on;
    server_name _;

    ssl_certificate     /etc/ssl/artex/artex.crt;
    ssl_certificate_key /etc/ssl/artex/artex.key;
    ssl_protocols       TLSv1.2 TLSv1.3;
    ssl_ciphers         HIGH:!aNULL:!MD5;
    ssl_session_cache   shared:SSL:10m;
    ssl_session_timeout 1h;

    # 证据包 / 任务产物可能几百 MB
    client_max_body_size 500m;
    client_body_timeout  600s;

    # 不加这些头，后端看到的是 127.0.0.1，日志里全是本地 IP
    proxy_set_header Host              $host;
    proxy_set_header X-Real-IP         $remote_addr;
    proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_set_header X-Forwarded-Host  $host;

    # ARTEX 有 SSE 流式输出（agent 的实时思考），必须关缓冲
    proxy_buffering    off;
    proxy_cache        off;
    proxy_http_version 1.1;
    proxy_set_header   Connection "";

    # WebSocket / 长连接隧道
    proxy_set_header Upgrade    $http_upgrade;
    proxy_read_timeout  3600s;
    proxy_send_timeout  3600s;

    location / {
        proxy_pass http://127.0.0.1:8787;
    }
}

# 80 上的 HTTP 已经被别的服务占了，这里不配跳转。
NGINX

ln -sf /etc/nginx/sites-available/artex /etc/nginx/sites-enabled/artex
# 默认站点占 80，会和 socat 冲突，禁掉
rm -f /etc/nginx/sites-enabled/default

say "测试配置"
nginx -t 2>&1 | tail -3

say "启动 nginx"
systemctl enable nginx 2>&1 | tail -1
systemctl restart nginx
sleep 2
systemctl is-active nginx

say "监听"
ss -tlnp 2>/dev/null | grep -E ':(8443|80|443) '

# ── 4. 验证 ─────────────────────────────────────────────
say "验证 HTTPS"
echo "  --- 根路径（应看到假 nginx 页）---"
curl -sk --max-time 10 "https://127.0.0.1:$PORT/" | grep -o '<title>[^<]*</title>' || echo "  (无标题)"
echo "  --- 门控入口 ---"
GATE=$(cat "$APP/data/gate.path" 2>/dev/null)
curl -sk --max-time 10 "https://127.0.0.1:$PORT$GATE" | grep -o '<title>[^<]*</title>' || echo "  (无标题)"
echo
echo "  --- 证书信息 ---"
echo | openssl s_client -connect 127.0.0.1:$PORT -servername $IP 2>/dev/null \
  | openssl x509 -noout -subject -dates 2>/dev/null | sed 's/^/    /'
echo
echo "  --- TLS 版本 ---"
echo | openssl s_client -connect 127.0.0.1:$PORT 2>/dev/null | grep -E 'Protocol|Cipher' | head -2 | sed 's/^/    /'

say "完成"
echo
echo "  访问地址： https://$IP:$PORT$GATE"
echo "  （浏览器会提示证书不受信任，点「高级」→「继续前往」即可）"
