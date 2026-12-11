#!/bin/bash
# nxc 装不上（需要 Python 3.11，Debian 11 没有，python-build-standalone 的 CDN 下不到）
# 把它的 shim 删掉，避免 autobind 登记一个跑不了的工具
APP=/opt/artex
cd "$APP" || exit 1
SC=data/tools/python313/Scripts

echo "=== 1. 删 nxc 的 shim ==="
for f in _nxc-cli.py _nxcdb-cli.py; do
  if [ -f "$SC/$f" ]; then
    mv "$SC/$f" "$SC/$f.disabled"
    echo "  $f -> $f.disabled（保留备查，但 autobind 不会登记）"
  fi
done

echo
echo "=== 2. 现有 Python 工具最终状态 ==="
PY=data/tools/python313/bin/python
for t in secretsdump psexec wmiexec atexec smbclient GetNPUsers GetUserSPNs _sqlmap-cli _pypykatz-cli; do
  f="$SC/$t.py"
  if [ -f "$f" ]; then
    out=$(timeout 30 "$PY" "$f" --help 2>&1 | grep -vE '^\s*$' | head -1 | tr -d '\r')
    if echo "$out" | grep -qiE 'traceback|error'; then
      printf "  [x ] %-14s %s\n" "$t" "${out:0:56}"
    else
      printf "  [ok] %-14s %s\n" "$t" "${out:0:56}"
    fi
  else
    printf "  [--] %-14s (不存在)\n" "$t"
  fi
done

echo
echo "=== 3. 重启刷新 autobind ==="
systemctl restart artex
sleep 8
systemctl is-active artex
grep '\[autobind\] 已登记' data/artex-err.log | tail -1

echo
echo "=== 4. 数据库里的 shell 工具 ==="
PGPASS=$(sed -n 's/.*"password": *"\([^"]*\)".*/\1/p' config.json | head -1)
PGPASSWORD="$PGPASS" psql -h 127.0.0.1 -U artex -d artex -tAc \
  "select string_agg(key, ', ' order by key) from tools where kind='shell'" 2>/dev/null
