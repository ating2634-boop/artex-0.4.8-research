#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""对 compare-all 发现的差异逐项核实：是平台专属，还是真缺。"""
import os
import re
import tarfile
import zipfile

BASE = r"D:\ARTEX-ergai\发布包-0.3.62"
PKGS = [
    ("Windows",    "ARTEX-0.3.62-Windows-x64-full.zip", True,  "app/"),
    ("mac-arm64",  "ARTEX-0.3.62-macOS-arm64.tar.gz",   False, ""),
    ("lin-amd64",  "ARTEX-0.3.62-Linux-amd64.tar.gz",   False, ""),
]


def listing(path, is_zip, strip):
    if is_zip:
        with zipfile.ZipFile(path) as z:
            names = [i.filename for i in z.infolist() if not i.is_dir()]
    else:
        with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
            names = [m.name for m in t if m.isfile()]
    out = []
    for n in names:
        n = n.split("/", 1)[1] if "/" in n else n
        if strip and n.startswith(strip):
            n = n[len(strip):]
        out.append(n)
    return out


data = {}
for name, fn, isz, strip in PKGS:
    data[name] = listing(os.path.join(BASE, fn), isz, strip)

print("=" * 80)
print("  1. python313 结构（三平台）")
print("=" * 80)
for n in data:
    py = [x for x in data[n] if re.search(r"python313/(python\.exe|bin/python)$", x)]
    scripts = [x for x in data[n] if "python313/Scripts/" in x]
    site = [x for x in data[n] if "python313/lib" in x or "python313/Lib" in x]
    print("  %-12s python=%d  Scripts=%d  site-packages 文件=%d" % (n, len(py), len(scripts), len(site)))
    if py:
        print("               入口: %s" % py[0])
    if scripts:
        names = sorted(os.path.basename(s) for s in scripts)[:12]
        print("               Scripts: %s" % ", ".join(names))

print()
print("=" * 80)
print("  2. oneforall 文件数差异")
print("=" * 80)
for n in data:
    o = [x for x in data[n] if "oneforall/" in x]
    pyc = [x for x in o if x.endswith(".py")]
    other = [x for x in o if not x.endswith(".py")]
    print("  %-12s 总 %-4d  py %-4d  其他 %-4d" % (n, len(o), len(pyc), len(other)))
    if o:
        # 看是不是路径层级不同
        depths = {}
        for x in o:
            d = x.count("/")
            depths[d] = depths.get(d, 0) + 1
        print("               层级分布: %s" % depths)
        sample = sorted(o)[:3]
        print("               样本: %s" % ", ".join(sample))

print()
print("=" * 80)
print("  3. dirsearch 字典位置")
print("=" * 80)
for n in data:
    d = [x for x in data[n] if x.endswith("dirsearch/db/dicc.txt")]
    print("  %-12s %d 处: %s" % (n, len(d), " | ".join(d) if d else "无"))

print()
print("=" * 80)
print("  4. gospider / penelope 在哪些包")
print("=" * 80)
for tool, pat in [("gospider", r"^data/tools/gospider"), ("penelope", r"^data/tools/penelope")]:
    print("  --- %s ---" % tool)
    for n in data:
        hits = [x for x in data[n] if re.search(pat, x)]
        print("    %-12s %s" % (n, hits if hits else "✗ 无"))

print()
print("=" * 80)
print("  5. impacket / sqlmap / pypykatz 在 mac/linux 的落点")
print("=" * 80)
for n in data:
    imp = [x for x in data[n] if "impacket" in x.lower()]
    print("  %-12s impacket 相关 %d 个" % (n, len(imp)))
    if imp:
        print("               %s" % ", ".join(sorted(imp)[:6]))

print()
print("=" * 80)
print("  6. ksubdomain（glibc 问题）")
print("=" * 80)
for n in data:
    k = [x for x in data[n] if "ksubdomain" in x]
    print("  %-12s %d 处: %s" % (n, len(k), ", ".join(k[:3]) if k else "无"))
