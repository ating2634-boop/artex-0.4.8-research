#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""包内工具完整性核对（针对 ARTEX 的实际打包结构）。

和 audit-packages.py 的分工：
  audit-packages.py  看「包内每个工具自身是否合法」——架构对不对、有没有可执行位、
                     在不在 autobind catalog、技能 frontmatter、知识库、敏感数据。
  本脚本            看「该带的东西是不是真的都带了」——逐个工具的文件数与关键文件，
                     防止只带空壳（0.3.63 就发现 Linux/macOS 的 dirsearch 只有
                     db/dicc.txt，没有程序本体）。

工具来源有两套，不能只比 data/tools 源目录：
  Windows    redteam/toolkit/*（exe）+ app/data/tools/*
  Linux/mac  linux-tools/<name>-<arch>（单文件二进制）→ 包内 data/tools/<name>
             + data/tools/{dirsearch,oneforall,suo5-payloads,wordlists}
"""
import json
import os
import sys
import tarfile
import zipfile

import sys as _sys
# 支持 --dir 指定，默认取最新的发布包（原来硬编码 0.3.63，每次升版都要改）
BASE = r"D:\ARTEX-ergai\发布包-0.3.65"
for _i, _a in enumerate(_sys.argv):
    if _a == "--dir" and _i + 1 < len(_sys.argv):
        BASE = _sys.argv[_i + 1]

# 每个工具在包里必备的「关键文件」（相对工具目录）；空列表 = 只要求有文件
MUST = {
    "nuclei": [], "subfinder": [], "httpx": [], "naabu": [], "dnsx": [],
    "katana": [], "ffuf": [], "chisel": [], "gospider": [], "frpc": [], "frps": [],
    "suo5": [], "ligolo-agent": [], "ligolo-proxy": [], "penelope.py": [],
    "ksubdomain": [],
    "dirsearch": ["__init__.py", "__main__.py", "config.ini", "db/dicc.txt"],
    "oneforall": ["oneforall.py"],
    "suo5-payloads": [],
    "wordlists": [],
}

# 每种包都必须有的工具（不因平台而缺）
REQUIRED = ["nuclei", "subfinder", "httpx", "naabu", "dnsx", "katana", "ffuf",
            "chisel", "gospider", "frpc", "frps", "suo5", "ligolo-agent",
            "ligolo-proxy", "dirsearch", "oneforall", "suo5-payloads", "wordlists"]


def scan_tar(path):
    """返回 {工具名: set(相对路径)}"""
    out = {}
    with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
        for m in t:
            if not m.isfile():
                continue
            n = m.name
            for key in ("/data/tools/", "/redteam/toolkit/"):
                if key not in n:
                    continue
                rest = n.split(key, 1)[1]
                if not rest:
                    continue
                # Windows 包的工具是单文件 nuclei.exe，没有子目录 ——
                # 用文件名（去掉 .exe）当工具名，否则整包都被判「缺工具」。
                tool = rest.split("/", 1)[0]
                if tool.lower().endswith(".exe"):
                    tool = tool[:-4]
                out.setdefault(tool, set()).add(rest)
    return out


def scan_zip(path):
    out = {}
    with zipfile.ZipFile(path) as z:
        for info in z.infolist():
            if info.is_dir():
                continue
            n = info.filename
            for key in ("/data/tools/", "/redteam/toolkit/"):
                if key not in n:
                    continue
                rest = n.split(key, 1)[1]
                if not rest:
                    continue
                # Windows：nuclei.exe 是单文件，用去后缀的名字当工具名
                tool = rest.split("/", 1)[0]
                if tool.lower().endswith(".exe"):
                    tool = tool[:-4]
                out.setdefault(tool, set()).add(rest)
    return out


def main():
    problems = []
    for fn in sorted(os.listdir(BASE)):
        if not fn.endswith((".tar.gz", ".zip")):
            continue
        p = os.path.join(BASE, fn)
        win = fn.endswith(".zip")
        pkg = scan_zip(p) if win else scan_tar(p)

        print("=" * 72)
        print("  %s" % fn)
        print("=" * 72)

        # 必备工具
        miss = [t for t in REQUIRED if t not in pkg]
        if miss:
            print("  [!] 必备工具缺失: %s" % ", ".join(miss))
            problems.append("%s: 缺 %s" % (fn, ",".join(miss)))

        # 关键文件
        for tool, needs in MUST.items():
            if tool not in pkg or not needs:
                continue
            have = pkg[tool]
            lack = [n for n in needs if not any(h == "%s/%s" % (tool, n) for h in have)]
            if lack:
                print("  [!] %-14s 缺 %s（现有 %d 个文件）"
                      % (tool, ", ".join(lack), len(have)))
                problems.append("%s: %s 缺 %s" % (fn, tool, ",".join(lack)))

        # 工具清单与文件数
        standard = [t for t in sorted(pkg) if t in MUST]
        for t in standard:
            n = len(pkg[t])
            flag = ""
            if t == "dirsearch" and n < 100:
                flag = "  ← 太少，应该是完整源码"
                problems.append("%s: dirsearch 只有 %d 文件" % (fn, n))
            if t == "oneforall" and n < 150:
                flag = "  ← 太少"
                problems.append("%s: oneforall 只有 %d 文件" % (fn, n))
            print("    %-16s %5d 文件%s" % (t, n, flag))

        extra = [t for t in sorted(pkg) if t not in MUST]
        if extra:
            print("    (其他)          %s" % ", ".join(extra))
        print()

    print("=" * 72)
    if problems:
        print("  发现 %d 个问题：" % len(problems))
        for x in problems:
            print("    - %s" % x)
        return 1
    print("  全部包工具完整，0 个问题")
    return 0


if __name__ == "__main__":
    sys.exit(main())
