#!/bin/bash
# 查 18085 端口是什么服务
echo "=== 1. 18085 谁在监听 ==="
ss -tlnp 2>/dev/null | grep ':18085'
echo
echo "=== 2. 进程详情 ==="
PID=$(ss -tlnp 2>/dev/null | grep ':18085' | grep -oP 'pid=\K[0-9]+' | head -1)
if [ -n "$PID" ]; then
  echo "  PID=$PID"
  ps -p "$PID" -o pid,ppid,user,etime,rss,cmd 2>/dev/null
  echo
  echo "  完整命令行:"
  tr '\0' ' ' < "/proc/$PID/cmdline" 2>/dev/null
  echo
  echo
  echo "  工作目录:"
  readlink "/proc/$PID/cwd" 2>/dev/null
  echo
  echo "  父进程链:"
  P=$PID
  for i in 1 2 3; do
    PP=$(ps -o ppid= -p "$P" 2>/dev/null | tr -d ' ')
    [ -z "$PP" ] || [ "$PP" = "0" ] && break
    ps -o pid,cmd -p "$PP" --no-headers 2>/dev/null | sed 's/^/    /'
    P=$PP
  done
else
  echo "  拿不到 PID（可能权限或已退出）"
fi

echo
echo "=== 3. 所有非 22/80/443/8443 的对外端口 ==="
ss -tlnp 2>/dev/null | awk 'NR>1 {print $4}' | grep -v '^127\.' | grep -v '^\[::1\]' | sort -u | head -30

echo
echo "=== 4. ARTEX 的端口台账（哪些算"台账内"）==="
cd /opt/artex || exit 0
grep -rhoE '1808[0-9]|1909[0-9]|808[0-9]' data/artex-err.log 2>/dev/null | sort -u | head
echo
echo "  --- 台账相关日志（最近 5 条）---"
grep -iE '台账|ledger|监听' data/artex-err.log 2>/dev/null | tail -5 | sed 's/^/    /'
