#!/bin/bash
# 查 px5d 的鉴权配置：service 说是 authenticated，但握手回了 05 FF（无认证可用）
set -uo pipefail

echo "═══ 1. px5d.service 定义 ═══"
cat /etc/systemd/system/px5d.service 2>/dev/null

echo
echo "═══ 2. /etc/px5d.conf ═══"
cat /etc/px5d.conf 2>/dev/null

echo
echo "═══ 3. 再次验证鉴权（两种方式都试）═══"
echo "  a) 不带用户名密码，请求 NO AUTH："
RES=$(timeout 5 python3 -c "
import socket
s=socket.create_connection(('127.0.0.1',1080),timeout=4)
s.sendall(b'\x05\x01\x00')          # VER=5, NMETHODS=1, METHOD=0 (no auth)
r=s.recv(2)
print('    回复:', r.hex(), '(05ff=拒绝免认证 ✓, 0500=接受免认证 ✗)')
s.close()
" 2>&1)
echo "$RES"

echo "  b) 带用户名密码（USERPASS=0x02）："
timeout 5 python3 -c "
import socket
s=socket.create_connection(('127.0.0.1',1080),timeout=4)
s.sendall(b'\x05\x01\x02')          # 只报 USERPASS
r=s.recv(2)
print('    回复:', r.hex(), '(0502=要求认证 ✓)')
s.close()
" 2>&1 | sed 's/^/  /'

echo
echo "═══ 4. tor 的暴露面 ═══"
grep -vE '^\s*#|^\s*$' /etc/tor/torrc 2>/dev/null | grep -iE 'SocksPort|ControlPort|ORPort|DirPort|ExitRelay|ExitPolicy' | head -10

echo
echo "═══ 5. tor 的 SOCKS 是否对外 ═══"
ss -lntp 2>/dev/null | grep 9050 || echo "  9050 无监听"
