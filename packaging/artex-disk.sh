#!/bin/bash
APP=/opt/artex
cd "$APP" || exit 1
echo "=== /opt/artex 各目录大小 ==="
du -sh * .[!.]* 2>/dev/null | sort -rh | head -20
echo
echo "=== data 下 ==="
du -sh data/* 2>/dev/null | sort -rh | head -10
echo
echo "=== data/tools 下 ==="
du -sh data/tools/* 2>/dev/null | sort -rh | head -12
echo
echo "=== 大文件（>100MB）==="
find . -type f -size +100M 2>/dev/null | head -15 | while read -r f; do
  printf "  %-60s %s\n" "$f" "$(du -h "$f" | cut -f1)"
done
echo
echo "=== /opt 下其他 ==="
du -sh /opt/* 2>/dev/null | sort -rh | head -8
echo
echo "=== 全盘前 10 大目录 ==="
du -sh /root /var /tmp /usr /opt 2>/dev/null | sort -rh
