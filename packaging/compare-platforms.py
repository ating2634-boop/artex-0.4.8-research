#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""对比三平台包里的工具链与知识库，找出 mac/Linux 相对 Windows 缺了什么。"""
import io
import os
import tarfile
import zipfile

BASE = r"D:\ARTEX-ergai\发布包-0.3.58"
PKGS = {
    "windows": (os.path.join(BASE, "ARTEX-0.3.58-Windows-x64-full.zip"), True),
    "macos-arm64": (os.path.join(BASE, "ARTEX-0.3.58-macOS-arm64.tar.gz"), False),
    "linux-amd64": (os.path.join(BASE, "ARTEX-0.3.58-Linux-amd64.tar.gz"), False),
}


def list_files(path, is_zip):
    """返回 {相对路径: 大小}，去掉顶层目录。"""
    out = {}
    if is_zip:
        with zipfile.ZipFile(path) as z:
            for i in z.infolist():
                if i.is_dir():
                    continue
                rel = i.filename.split("/", 1)[1] if "/" in i.filename else i.filename
                out[rel] = i.file_size
    else:
        with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
            for m in t:
                if not m.isfile():
                    continue
                rel = m.name.split("/", 1)[1] if "/" in m.name else m.name
                out[rel] = m.size
    return out


data = {}
for name, (p, isz) in PKGS.items():
    data[name] = list_files(p, isz)
    print("  %-14s %d 个文件" % (name, len(data[name])))

win = set(data["windows"])
mac = set(data["macos-arm64"])
lin = set(data["linux-amd64"])


def section(title):
    print()
    print("=" * 70)
    print("  " + title)
    print("=" * 70)


# ── 知识库 ─────────────────────────────────────────────────
section("知识库")

for plat, files in (("windows", win), ("macos-arm64", mac), ("linux-amd64", lin)):
    kb = [f for f in files if f.endswith("redteam/knowledge.db")]
    pocs = [f for f in files if "redteam/pocs/" in f]
    print("  %-14s knowledge.db=%s  pocs=%d 个" % (
        plat, "✓" if kb else "✗", len(pocs)))

# ── data/tools ─────────────────────────────────────────────
section("data/tools（autobind 登记的可执行工具）")


def tools_of(files, prefix):
    out = {}
    for f in files:
        if not f.startswith(prefix):
            continue
        rest = f[len(prefix):]
        if "/" in rest:
            top = rest.split("/")[0]
            out[top] = out.get(top, 0) + 1  # 目录：记文件数
        elif rest:
            out[rest] = 0
    return out


wt = tools_of(win, "app/data/tools/")
mt = tools_of(mac, "data/tools/")
lt = tools_of(lin, "data/tools/")

print("  windows     %d 项: %s" % (len(wt), ", ".join(sorted(wt))))
print("  macos-arm64 %d 项: %s" % (len(mt), ", ".join(sorted(mt))))
print("  linux-amd64 %d 项: %s" % (len(lt), ", ".join(sorted(lt))))

# mac 缺的（去掉 .exe / .cmd 后缀比）
def norm(n):
    for s in (".exe", ".cmd", ".bat"):
        if n.lower().endswith(s):
            return n[: -len(s)].lower()
    return n.lower()


wtn = {norm(x) for x in wt}
mtn = {norm(x) for x in mt}
ltn = {norm(x) for x in lt}

missing_mac = sorted(wtn - mtn)
missing_lin = sorted(wtn - ltn)
print()
print("  Windows 有、mac 没有 (%d): %s" % (len(missing_mac), ", ".join(missing_mac)))
print("  Windows 有、linux 没有 (%d): %s" % (len(missing_lin), ", ".join(missing_lin)))
extra_mac = sorted(mtn - wtn)
if extra_mac:
    print("  mac 有、Windows 没有: %s" % ", ".join(extra_mac))

# ── redteam/toolkit ───────────────────────────────────────
section("redteam/toolkit")


def kit_of(files, prefix):
    out = set()
    for f in files:
        if not f.startswith(prefix):
            continue
        rest = f[len(prefix):]
        if not rest:
            continue
        out.add(rest.split("/")[0])
    return out


wk = kit_of(win, "redteam/toolkit/")
mk = kit_of(mac, "redteam/toolkit/")
lk = kit_of(lin, "redteam/toolkit/")

print("  windows     %d 项: %s" % (len(wk), ", ".join(sorted(wk))))
print("  macos-arm64 %d 项: %s" % (len(mk), ", ".join(sorted(mk))))
print("  linux-amd64 %d 项: %s" % (len(lk), ", ".join(sorted(lk))))
print()
print("  Windows 有、mac 没有: %s" % ", ".join(sorted(wk - mk)))
print("  Windows 有、linux 没有: %s" % ", ".join(sorted(wk - lk)))
print("  mac/linux 有、Windows 没有: %s" % ", ".join(sorted((mk | lk) - wk)))
