#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""修 Linux/macOS 打包缺 dirsearch 程序本体的问题。

审计发现（0.3.63）：
  Linux/macOS 包里 data/tools/dirsearch/ 和 redteam/toolkit/dirsearch/ 都只有
  一个 db/dicc.txt，没有 __init__.py / dirsearch.py / config.ini —— dirsearch
  根本跑不起来。Windows 包是完整的（459 条目），因为 pack-share.ps1 用的是
  Copy-Item -Recurse 整目录复制。

根因：
  pack-linux.py / pack-mac.py 的 EXTRA_DATA 里目录项写的是
    ("data/tools/dirsearch/db/dicc.txt", "data/tools/dirsearch/db/dicc.txt")
  只点名了字典文件。redteam/toolkit 那边（pack-mac.py 的 copy_items）同样只写了
  ("dirsearch/db/dicc.txt", "dirsearch/db/dicc.txt")。

修法：
  两处都改成整目录复制：
    ("data/tools/dirsearch", "data/tools/dirsearch")        # autobind 用这份
    ("dirsearch", "dirsearch")                              # toolkit 用这份
  源目录 data/tools/dirsearch 有 242 个文件（完整），redteam/toolkit/dirsearch
  也是完整的一份，直接 copytree 即可。
"""
import sys

TARGETS = [
    (r"D:\ARTEX\pack-linux.py",
     '        ("data/tools/dirsearch/db/dicc.txt", "data/tools/dirsearch/db/dicc.txt"),',
     '        # 整目录：只带 db/dicc.txt 会缺 __init__.py / dirsearch.py / config.ini,\n'
     '        # dirsearch 根本跑不起来（0.3.63 审计发现；Windows 包一直是完整的）。\n'
     '        ("data/tools/dirsearch", "data/tools/dirsearch"),',
     "pack-linux.py EXTRA_DATA"),

    (r"D:\ARTEX\pack-mac.py",
     '        ("data/tools/dirsearch/db/dicc.txt", "data/tools/dirsearch/db/dicc.txt"),',
     '        # 整目录：只带 db/dicc.txt 会缺程序本体（0.3.63 审计发现）。\n'
     '        ("data/tools/dirsearch", "data/tools/dirsearch"),',
     "pack-mac.py EXTRA_DATA"),

    (r"D:\ARTEX\pack-mac.py",
     '        ("dirsearch/db/dicc.txt", "dirsearch/db/dicc.txt"),',
     '        # 整目录：toolkit 里这份 dirsearch 也要带全，否则技能调用会缺模块。\n'
     '        ("dirsearch", "dirsearch"),',
     "pack-mac.py toolkit copy_items"),
]

ok = 0
for path, old, new, label in TARGETS:
    s = open(path, encoding="utf-8").read()
    if old not in s:
        print("  ! 未命中: %s" % label)
        continue
    if new in s:
        print("  - 已改过: %s" % label)
        continue
    s = s.replace(old, new, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(s)
    print("  ✓ %s" % label)
    ok += 1

print()
print("  改了 %d 处" % ok)

# 语法自检
import py_compile
for p in (r"D:\ARTEX\pack-linux.py", r"D:\ARTEX\pack-mac.py"):
    try:
        py_compile.compile(p, doraise=True)
        print("  ✓ 语法通过: %s" % p.rsplit("\\", 1)[-1])
    except py_compile.PyCompileError as e:
        print("  ✗ 语法错误 %s: %s" % (p, e))
        sys.exit(1)
