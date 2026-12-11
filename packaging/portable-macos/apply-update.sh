#!/usr/bin/env bash
# 应用增量更新包（macOS / Linux）
#
# 做的事：
#   1) 校验 update 包的 sha256（同目录有 .sha256 才校验）
#   2) 把将被覆盖的旧文件备份到 _backup_<时间戳>/
#   3) 解压覆盖
#   4) 按 .deleted.txt 删掉新版已经没有的文件
#   5) 提示重启
#
# 用法：
#   ./apply-update.sh                      # 自动找同目录最新的 update*.tar.gz
#   ./apply-update.sh path/to/update.tar.gz
#
# 更新包里的路径形如 <包名>/xxx，所以解压目标 = 本脚本所在目录（包根）的上一级。

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
TARGET="$(dirname "$HERE")"

say() { printf '   %s\n' "$*"; }
die() { printf '   [x] %s\n' "$*" >&2; exit 1; }

# ── 定位更新包 ──────────────────────────────────────────────
UPDATE="${1:-}"
if [ -z "$UPDATE" ]; then
  UPDATE="$(ls -t "$HERE"/update*.tar.gz 2>/dev/null | head -1 || true)"
  [ -n "$UPDATE" ] || die "没找到 update*.tar.gz —— 把它放到 $HERE 再运行"
fi
[ -f "$UPDATE" ] || die "更新包不存在: $UPDATE"

# 路径归一成绝对 POSIX 形式：Git Bash 下 tar 会把 "D:\x" 里的盘符当成远程主机
# （"Cannot connect to D: resolve failed"）。macOS/Linux 上这段是恒等变换。
UPDATE="$(cd "$(dirname "$UPDATE")" && pwd)/$(basename "$UPDATE")"

echo
say "更新包: $UPDATE"
say "目标  : $TARGET"
echo

# ── 1) 校验 sha256 ─────────────────────────────────────────
SHA="$UPDATE.sha256"
if [ -f "$SHA" ]; then
  # 只取 64 位十六进制串：GNU coreutils 在文件名含特殊字符时会往行首塞一个反斜杠，
  # 直接 awk '{print $1}' 会把那个反斜杠带进比较，出现「期望 x / 实际 \\x」的假失败。
  want="$(grep -oE '[0-9a-fA-F]{64}' "$SHA" | head -1 | tr 'A-Z' 'a-z')"
  got="$({ shasum -a 256 "$UPDATE" 2>/dev/null || sha256sum "$UPDATE"; } | grep -oE '[0-9a-fA-F]{64}' | head -1 | tr 'A-Z' 'a-z')"
  if [ "$want" != "$got" ]; then
    die "sha256 不匹配
    期望 $want
    实际 $got
    → 更新包可能没下载完整，重新拿一份"
  fi
  say "校验通过 ✓"
else
  say "（没找到 .sha256，跳过校验）"
fi

# ── 2) 备份将被覆盖的文件 ──────────────────────────────────
STAMP="$(date +%Y%m%d_%H%M%S)"
BACKUP="$TARGET/_backup_$STAMP"

# 先列出更新包里所有文件的相对路径（去掉顶层目录名）
LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT
tar -tzf "$UPDATE" > "$LIST"

to_backup=0
mkdir -p "$BACKUP"
while IFS= read -r entry; do
  case "$entry" in */) continue ;; esac          # 目录跳过
  rel="${entry#*/}"                              # 去掉 <包名>/
  src="$TARGET/$entry"
  if [ -f "$src" ]; then
    mkdir -p "$BACKUP/$(dirname "$entry")"
    cp -p "$src" "$BACKUP/$entry"
    to_backup=$((to_backup + 1))
  fi
done < "$LIST"
if [ "$to_backup" -gt 0 ]; then
  say "已备份 $to_backup 个将被覆盖的文件 -> $BACKUP"
else
  rmdir "$BACKUP" 2>/dev/null || true
fi

# ── 3) 解压覆盖 ────────────────────────────────────────────
tar -xzf "$UPDATE" -C "$TARGET"
say "覆盖完成"

# ── 4) 按 .deleted.txt 删旧文件 ────────────────────────────
DEL="$UPDATE.deleted.txt"
del_count=0
if [ -f "$DEL" ]; then
  while IFS= read -r line; do
    rel="$(printf '%s' "$line" | tr -d '\r')"
    [ -n "$rel" ] || continue
    p="$TARGET/$rel"
    if [ -e "$p" ]; then
      rm -f "$p"
      del_count=$((del_count + 1))
    fi
  done < "$DEL"
  [ "$del_count" -gt 0 ] && say "按清单删除 $del_count 个旧文件"
fi

# ── 5) 收尾 ────────────────────────────────────────────────
echo
say "[ok] 更新完成。"
echo
say "接下来："
say "  1. Ctrl-C 停掉 start-artex.sh（如果还开着）"
say "  2. 重新 ./start-artex.sh"
say ""
if [ "$to_backup" -gt 0 ]; then
  say "如需回退，把 $BACKUP 里的内容覆盖回去即可。"
  echo
fi
