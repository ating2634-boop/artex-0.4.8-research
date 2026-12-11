#!/bin/bash
# 紧急：磁盘满了 + PG 连不上
echo "=== 1. 磁盘 ==="
df -h / | sed 's/^/  /'
echo
echo "=== 2. 磁盘 inode ==="
df -i / | sed 's/^/  /'
echo
echo "=== 3. /opt/artex 各目录 ==="
du -sh /opt/artex/* 2>/dev/null | sort -rh | head -12 | sed 's/^/  /'
echo
echo "=== 4. data 下 ==="
du -sh /opt/artex/data/* 2>/dev/null | sort -rh | head -10 | sed 's/^/  /'
echo
echo "=== 5. 大文件（>500MB）==="
find / -xdev -type f -size +500M 2>/dev/null | head -15 | while read -r f; do
  printf "  %-60s %s\n" "$f" "$(du -h "$f" 2>/dev/null | cut -f1)"
done
echo
echo "=== 6. PG 状态 ==="
systemctl is-active postgresql
pg_isready -h 127.0.0.1 2>&1 | sed 's/^/  /'
echo
echo "  PG 数据目录大小："
du -sh /var/lib/postgresql/*/main 2>/dev/null | sed 's/^/    /'
echo
echo "=== 7. PG 最近日志 ==="
tail -20 /var/log/postgresql/postgresql-13-main.log 2>/dev/null | sed 's/^/  /'
echo
echo "=== 8. swap 占用 ==="
swapon --show | sed 's/^/  /'
ls -lh /swapfile 2>/dev/null | sed 's/^/  /'
echo
echo "=== 9. 根分区上最占地方的前 10 个目录 ==="
du -sh /* 2>/dev/null | sort -rh | head -10 | sed 's/^/  /'
