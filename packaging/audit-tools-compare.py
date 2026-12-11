#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""逐包比对：包里的 data/tools 与源目录 D:\\ARTEX\\data\\tools 是否一致。

audit-packages.py 只看「包内工具自身是否合法」（架构、可执行位、catalog），
不回答「源目录有的工具，包里是不是都带了」。这个脚本补上这一段：

  1. 源目录 data/tools 顶层每一项 vs 包内 data/tools 顶层每一项
  2. 逐个工具的**文件数**对比（防止只带了目录壳、里面空着）
  3. 关键可执行文件是否在（按平台后缀判断）
  4. nucle i-templates / skills / redteam 的数量对比

Windows 包的路径前缀是 app/，其余包是根目录。
"""
import io
import json
import os
import struct
import sys
import tarfile
import zipfile

REPO = r"D:\ARTEX"
BASE = r"D:\ARTEX-ergai\发布包-0.3.63"
SRC_TOOLS = os.path.join(REPO, "data", "tools")


def count_src(root):
    """源目录：每个顶层项的 (文件数, 可执行文件列表)。"""
    out = {}
    for name in sorted(os.listdir(root)):
        p = os.path.join(root, name)
        if not os.path.isdir(p):
            continue
        n = 0
        exes = []
        for dp, _, fns in os.walk(p):
            for f in fns:
                n += 1
                fp = os.path.join(dp, f)
                if name in ("wordlists", "nuclei-templates", "skills"):
                    continue
                try:
                    if os.path.getsize(fp) > 100 * 1024:
                        with open(fp, "rb") as fh:
                            head = fh.read(4)
                        if head[:2] == b"MZ" or head[:4] == b"\x7fELF":
                            exes.append(os.path.relpath(fp, p))
                except OSError:
                    pass
        out[name] = {"files": n, "exes": sorted(exes)}
    return out


def count_tar(path, prefix):
    """tar.gz：每个工具的文件数 + 可执行文件（按 ELF/Mach-O 头判断）。"""
    tools = {}
    with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
        for m in t:
            if not m.isfile():
                continue
            rel = m.name
            key = prefix + "/data/tools/"
            if key not in rel:
                continue
            rest = rel.split(key, 1)[1]
            if not rest:
                continue
            tool = rest.split("/", 1)[0]
            d = tools.setdefault(tool, {"files": 0, "exes": []})
            d["files"] += 1
            if tool not in ("wordlists", "nuclei-templates", "skills"):
                try:
                    fh = t.extractfile(m)
                    head = fh.read(4) if fh else b""
                except Exception:
                    head = b""
                if head[:4] == b"\x7fELF" or head[:4] in (
                        b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
                    d["exes"].append(rest.split("/", 1)[1] if "/" in rest else rest)
    return tools


def count_zip(path, prefix):
    """zip（Windows）：同上。"""
    tools = {}
    with zipfile.ZipFile(path) as z:
        for info in z.infolist():
            if info.is_dir():
                continue
            rel = info.filename
            key = prefix + "/data/tools/"
            if key not in rel:
                continue
            rest = rel.split(key, 1)[1]
            if not rest:
                continue
            tool = rest.split("/", 1)[0]
            d = tools.setdefault(tool, {"files": 0, "exes": []})
            d["files"] += 1
            if tool not in ("wordlists", "nuclei-templates", "skills"):
                try:
                    with z.open(info) as fh:
                        head = fh.read(4)
                except Exception:
                    head = b""
                if head[:2] == b"MZ":
                    d["exes"].append(rest.split("/", 1)[1] if "/" in rest else rest)
    return tools


def main():
    src = count_src(SRC_TOOLS)
    print("源目录 data/tools：%d 个顶层项" % len(src))
    for k, v in src.items():
        print("  %-18s %6d 文件  %d 个可执行" % (k, v["files"], len(v["exes"])))
    print()

    problems = 0
    for fn in sorted(os.listdir(BASE)):
        if not fn.endswith((".tar.gz", ".zip")):
            continue
        p = os.path.join(BASE, fn)
        win = fn.endswith(".zip")
        prefix = fn.replace(".zip", "").replace(".tar.gz", "")
        pkg = count_zip(p, prefix) if win else count_tar(p, prefix)

        print("=" * 70)
        print("  %s" % fn)
        print("=" * 70)

        # 平台差异：Windows 包不放 ELF，macOS 不放 Linux ELF —— 只比文件数
        missing = []
        fewer = []
        for name, sv in src.items():
            if name not in pkg:
                missing.append(name)
                continue
            pv = pkg[name]
            if pv["files"] < sv["files"]:
                fewer.append((name, pv["files"], sv["files"]))

        extra = [k for k in pkg if k not in src]

        if missing:
            print("  [!] 缺失的顶层项：%s" % ", ".join(missing))
            problems += len(missing)
        if fewer:
            print("  [!] 文件数偏少：")
            for n, got, want in fewer:
                print("        %-18s 包内 %d / 源 %d" % (n, got, want))
                problems += 1
        if extra:
            print("  [i] 包内多出：%s" % ", ".join(extra))
        if not missing and not fewer:
            print("  [ok] 工具顶层项与文件数全部一致")

        # 关键可执行文件抽查
        key_exes = ["nuclei", "subfinder", "httpx", "ffuf", "naabu", "katana",
                    "gospider", "dnsx", "chisel", "frpc", "frps", "suo5",
                    "ligolo-agent", "ligolo-proxy", "dirsearch"]
        lack = []
        for ex in key_exes:
            if ex not in pkg:
                lack.append(ex + "(整个工具不在)")
                continue
            if not pkg[ex]["exes"]:
                lack.append(ex + "(无可执行)")
        if lack:
            print("  [!] 关键可执行缺失：%s" % ", ".join(lack))
            problems += len(lack)
        else:
            print("  [ok] 15 个关键可执行都在")
        print()

    print("=" * 70)
    print("  合计 %d 个问题" % problems)
    return 0 if problems == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
