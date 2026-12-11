#!/bin/bash
# ARTEX 部署前环境探测
echo "===== 基本信息 ====="
echo "hostname : $(hostname)"
echo "kernel   : $(uname -r)"
echo "arch     : $(uname -m)"
if [ -f /etc/os-release ]; then
  . /etc/os-release
  echo "os       : $PRETTY_NAME"
fi
echo "cpu      : $(nproc) 核"
echo "mem      : $(free -m | awk 'NR==2{print $2}') MB"
echo "swap     : $(free -m | awk 'NR==3{print $2}') MB"
echo "disk /   : $(df -h / | tail -1 | awk '{print $2" 总 / "$4" 可用"}')"
echo "disk /opt: $(df -h /opt 2>/dev/null | tail -1 | awk '{print $2" 总 / "$4" 可用"}')"

echo
echo "===== 已装的服务 ====="
for c in psql postgres pg_ctl redis-server nginx docker go python3 curl wget tar unzip; do
  p=$(command -v $c 2>/dev/null)
  if [ -n "$p" ]; then echo "  $c -> $p"; fi
done

echo
echo "===== PostgreSQL 状态 ====="
if command -v psql >/dev/null 2>&1; then
  psql --version
else
  echo "  未安装 psql"
fi
if systemctl is-active postgresql >/dev/null 2>&1; then
  echo "  postgresql 服务: 运行中"
elif command -v pg_isready >/dev/null 2>&1; then
  pg_isready -h 127.0.0.1 -p 5432 2>&1 | head -1
else
  echo "  postgresql 服务: 未运行"
fi

echo
echo "===== 端口占用 ====="
if command -v ss >/dev/null 2>&1; then
  ss -tlnp 2>/dev/null | head -20
else
  netstat -tlnp 2>/dev/null | head -20
fi

echo
echo "===== 关键端口检查 ====="
for port in 8787 5432 15433; do
  if ss -tln 2>/dev/null | grep -q ":$port "; then
    echo "  $port: 已占用"
  else
    echo "  $port: 空闲"
  fi
done

echo
echo "===== 现有 /opt 与 /root 内容 ====="
ls -la /opt 2>/dev/null | head -10
echo "---"
ls -la /root 2>/dev/null | head -10

echo
echo "===== 出网测试 ====="
for u in https://api.github.com https://mirrors.aliyun.com; do
  if curl -sS --max-time 8 -o /dev/null -w "%{http_code}" "$u" 2>/dev/null | grep -qE '^(2|3)'; then
    echo "  $u 可达"
  else
    echo "  $u 不可达"
  fi
done

echo
echo "===== 防火墙 ====="
if command -v ufw >/dev/null 2>&1; then ufw status 2>/dev/null | head -5; fi
if command -v firewall-cmd >/dev/null 2>&1; then firewall-cmd --state 2>/dev/null; fi
iptables -L INPUT -n 2>/dev/null | head -5

echo
echo "探测完成"
