#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""核实 ksubdomain / nxc 在各平台包里到底是什么、能不能跑。

audit-062.py 把它们报成「残留」，但那可能是我判错了：
  glibc 2.34 的问题只影响 Linux 二进制，Windows PE 和 macOS MachO 不受影响。
需要按文件头判断真实架构，再决定该不该留。
"""
import os
import re
import struct
import tarfile
import zipfile

BASE = r"D:\ARTEX-ergai\发布包-0.3.62"

TARGETS = [
    ("Windows",   "ARTEX-0.3.62-Windows-x64-full.zip", True,  "app/"),
    ("mac-arm64", "ARTEX-0.3.62-macOS-arm64.tar.gz",   False, ""),
    ("mac-x64",   "ARTEX-0.3.62-macOS-x86_64.tar.gz",  False, ""),
    ("lin-amd64", "ARTEX-0.3.62-Linux-amd64.tar.gz",   False, ""),
    ("lin-arm64", "ARTEX-0.3.62-Linux-arm64.tar.gz",   False, ""),
]

WANT = ("ksubdomain", "nxc")


def identify(data):
    """按文件头判断格式与架构。"""
    if not data or len(data) < 8:
        return "空/太短"
    if data[:2] == b"MZ":
        # PE：读 e_lfanew 处的 PE 头拿 Machine
        try:
            lfanew = struct.unpack("<I", data[0x3C:0x40])[0]
            machine = struct.unpack("<H", data[lfanew + 4: lfanew + 6])[0]
            return {0x8664: "Windows PE x64", 0x14C: "Windows PE x86", 0xAA64: "Windows PE arm64"}.get(
                machine, "Windows PE 0x%x" % machine)
        except Exception:
            return "Windows PE"
    if data[:4] == b"\xcf\xfa\xed\xfe":
        ct = struct.unpack("<I", data[4:8])[0]
        return {0x0100000C: "MachO arm64", 0x01000007: "MachO x86_64"}.get(ct, "MachO 0x%x" % ct)
    if data[:4] == b"\x7fELF":
        cls = "ELF64" if data[4:5] == b"\x02" else "ELF32"
        mach = struct.unpack("<H", data[18:20])[0]
        return "%s %s" % (cls, {0x3E: "x86_64", 0xB7: "aarch64"}.get(mach, "0x%x" % mach))
    if data[:3] == b"\xef\xbb\xbf" or data[:1] == b"#":
        return "脚本"
    return "未知 %s" % data[:4].hex()


def scan(label, fn, is_zip, strip):
    p = os.path.join(BASE, fn)
    if not os.path.exists(p):
        print("  %-10s 包不存在" % label)
        return

    hits = []
    if is_zip:
        with zipfile.ZipFile(p) as z:
            for i in z.infolist():
                if i.is_dir():
                    continue
                n = i.filename
                base = os.path.basename(n)
                for w in WANT:
                    if base == w or base == w + ".exe" or base.startswith(w + "-") or re.match(r"^%s(\.exe)?$" % w, base):
                        hits.append((n, z.read(n)))
    else:
        with tarfile.open(p, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
            for m in t:
                if not m.isfile():
                    continue
                base = os.path.basename(m.name)
                for w in WANT:
                    if base == w or base.startswith(w + "-") or re.match(r"^%s(\.exe)?$" % w, base):
                        hits.append((m.name, t.extractfile(m).read()))

    print("  %s（%d 个匹配）" % (label, len(hits)))
    if not hits:
        print("    无")
        return
    for n, data in hits:
        short = n.split("/", 1)[1] if "/" in n else n
        if is_zip and short.startswith(strip):
            short = short[len(strip):]
        print("    %-46s %-16s %8.1f KB" % (short[:46], identify(data), len(data) / 1024))


if __name__ == "__main__":
    for label, fn, is_zip, strip in TARGETS:
        scan(label, fn, is_zip, strip)
        print()
