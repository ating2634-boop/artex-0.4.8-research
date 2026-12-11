#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""五个平台的工具与配套数据全量对比。

目的：找出「某个平台少了另一个平台有的东西」，再人工判断那是平台专属还是真缺。
不是简单数数——按工具名对齐，列出差异矩阵。

用法：python compare-all.py
"""
import os
import re
import tarfile
import zipfile

BASE = r"D:\ARTEX-ergai\发布包-0.3.62"
PKGS = [
    ("Windows",     "ARTEX-0.3.62-Windows-x64-full.zip",   True,  "app/"),
    ("mac-arm64",   "ARTEX-0.3.62-macOS-arm64.tar.gz",     False, ""),
    ("mac-x86_64",  "ARTEX-0.3.62-macOS-x86_64.tar.gz",    False, ""),
    ("lin-amd64",   "ARTEX-0.3.62-Linux-amd64.tar.gz",     False, ""),
    ("lin-arm64",   "ARTEX-0.3.62-Linux-arm64.tar.gz",     False, ""),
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
        # 去掉顶层包目录（Windows 还多一层 app/）
        n = n.split("/", 1)[1] if "/" in n else n
        if strip and n.startswith(strip):
            n = n[len(strip):]
        out.append(n)
    return out


def tool_keys(names):
    """从 data/tools 顶层提取逻辑名（去掉 .exe）。"""
    keys = set()
    for n in names:
        m = re.match(r"^data/tools/([^/]+)$", n)
        if not m:
            continue
        base = m.group(1)
        if "." in base and not base.endswith(".py"):
            base = base.rsplit(".", 1)[0]
        elif base.endswith(".py"):
            base = base[:-3]
        keys.add(base)
    return keys


def toolkit_keys(names):
    """提取 redteam/toolkit 下的子目录（技能引用的那层）。"""
    keys = set()
    for n in names:
        m = re.match(r"^redteam/toolkit/([^/]+)/", n)
        if m:
            keys.add(m.group(1))
    return keys


def count(names, pat):
    return sum(1 for n in names if re.search(pat, n))


def main():
    data = {}
    for name, fn, isz, strip in PKGS:
        p = os.path.join(BASE, fn)
        if not os.path.exists(p):
            print("  ! 缺包: " + fn)
            continue
        print("  读 %s ..." % name, flush=True)
        data[name] = listing(p, isz, strip)

    order = [n for n, *_ in PKGS if n in data]

    # ── 1. data/tools 工具矩阵 ──────────────────────────
    print("\n" + "=" * 88)
    print("  1. data/tools 工具矩阵")
    print("=" * 88)
    tk = {n: tool_keys(data[n]) for n in order}
    alltk = sorted(set().union(*tk.values()))
    hdr = "  %-16s" % "工具" + "".join("%-11s" % n for n in order)
    print(hdr)
    print("  " + "-" * (len(hdr) - 2))
    missing_some = []
    for k in alltk:
        row = "  %-16s" % k
        cnt = 0
        for n in order:
            if k in tk[n]:
                row += "%-11s" % "✓"
                cnt += 1
            else:
                row += "%-11s" % "-"
        if 0 < cnt < len(order):
            row += "  ←"
            missing_some.append(k)
        print(row)
    print("\n  只在部分平台有的：%s" % ("、".join(missing_some) if missing_some else "无"))

    # ── 2. redteam/toolkit 矩阵 ────────────────────────
    print("\n" + "=" * 88)
    print("  2. redteam/toolkit 子目录矩阵")
    print("=" * 88)
    kt = {n: toolkit_keys(data[n]) for n in order}
    allkt = sorted(set().union(*kt.values()))
    print(hdr)
    print("  " + "-" * (len(hdr) - 2))
    kt_missing = []
    for k in allkt:
        row = "  %-16s" % k
        cnt = 0
        for n in order:
            if k in kt[n]:
                row += "%-11s" % "✓"
                cnt += 1
            else:
                row += "%-11s" % "-"
        if 0 < cnt < len(order):
            row += "  ←"
            kt_missing.append(k)
        print(row)
    print("\n  只在部分平台有的：%s" % ("、".join(kt_missing) if kt_missing else "无"))

    # ── 3. 配套数据矩阵 ────────────────────────────────
    print("\n" + "=" * 88)
    print("  3. 配套数据矩阵")
    print("=" * 88)
    checks = [
        ("nuclei 模板 yaml",   r"^nuclei-templates/.+\.yaml$"),
        ("dirsearch 字典",     r"dirsearch/db/dicc\.txt$"),
        ("oneforall",          r"oneforall/.+\.py$"),
        ("suo5-payloads",      r"suo5-payloads/.+\.(jsp|php|aspx)$"),
        ("wordlists",          r"data/tools/wordlists/.+\.txt$"),
        ("knowledge.db",       r"^redteam/knowledge\.db$"),
        ("cve.db",             r"^redteam/cve\.db$"),
        ("POC 目录",           r"^redteam/pocs/.+"),
        ("技能 SKILL.md",      r"skills/[^/]+/SKILL\.md$"),
        ("deploy-defaults",    r"deploy-defaults\.json$"),
        ("冰蝎 jar",           r"Behinder\.jar$"),
        ("哥斯拉 jar",         r"godzilla\.jar$"),
        ("python313 venv",     r"data/tools/python313/bin/python$"),
        ("impacket 脚本",      r"Scripts/(secretsdump|psexec|wmiexec)\.py$"),
    ]
    print(hdr)
    print("  " + "-" * (len(hdr) - 2))
    data_missing = []
    for label, pat in checks:
        row = "  %-16s" % label
        cnt = 0
        for n in order:
            c = count(data[n], pat)
            row += "%-11s" % (str(c) if c else "-")
            if c:
                cnt += 1
        if 0 < cnt < len(order):
            row += "  ←"
            data_missing.append(label)
        print(row)
    print("\n  只在部分平台有的：%s" % ("、".join(data_missing) if data_missing else "无"))

    # ── 4. 文件总数与体积 ──────────────────────────────
    print("\n" + "=" * 88)
    print("  4. 文件数")
    print("=" * 88)
    for n in order:
        print("  %-14s %6d 个文件" % (n, len(data[n])))


if __name__ == "__main__":
    main()
