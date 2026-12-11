#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""补审：二进制架构、sh 脚本语法、包内默认配置的 agent 数、已删技能的残留。"""
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import zipfile

# 自动定位最新发布包（原来硬编码 0.3.62，旧目录清掉后就跑不了了）
def _latest_release_dir():
    root = r"D:\ARTEX-ergai"
    if not os.path.isdir(root):
        sys.exit("找不到 " + root)
    cands = [d for d in os.listdir(root)
             if d.startswith("发布包-") and os.path.isdir(os.path.join(root, d))]
    if not cands:
        sys.exit("没有找到任何 发布包-* 目录")
    # 按版本号数字排序，取最大
    def ver(d):
        m = re.search(r"(\d+)\.(\d+)\.(\d+)", d)
        return tuple(int(x) for x in m.groups()) if m else (0, 0, 0)
    return os.path.join(root, max(cands, key=ver))

BASE = _latest_release_dir()
VERSION = os.path.basename(BASE).replace("发布包-", "")
ROOT = r"D:\ARTEX"

PKGS = [
    ("windows", "ARTEX-" + VERSION + "-Windows-x64-full.zip", True),
    ("macos-arm64", "ARTEX-" + VERSION + "-macOS-arm64.tar.gz", False),
    ("macos-x86_64", "ARTEX-" + VERSION + "-macOS-x86_64.tar.gz", False),
    ("linux-amd64", "ARTEX-" + VERSION + "-Linux-amd64.tar.gz", False),
    ("linux-arm64", "ARTEX-" + VERSION + "-Linux-arm64.tar.gz", False),
]


def arch_of(head):
    """从文件头判架构。返回 'PE-x64' / 'ELF-x86_64' / 'ELF-arm64' / 'MachO-arm64' / '?'。"""
    if head[:2] == b"MZ":
        return "PE-x64"
    if head[:4] == b"\x7fELF":
        order = "<" if head[5] == 1 else ">"
        machine = struct.unpack(order + "H", head[18:20])[0]
        return {0x3E: "ELF-x86_64", 0xB7: "ELF-arm64"}.get(machine, "ELF-0x%x" % machine)
    if head[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
        cputype = struct.unpack("<I", head[4:8])[0]
        return {0x0100000C: "MachO-arm64", 0x00000007: "MachO-x86_64",
                0x01000007: "MachO-x86_64"}.get(cputype, "MachO-%x" % cputype)
    return "?"


def expect(plat, name):
    """该平台该文件应是什么架构。"""
    if plat == "windows":
        return "PE-x64"
    if plat.startswith("macos"):
        return "MachO-arm64" if plat.endswith("arm64") else "MachO-x86_64"
    return "ELF-arm64" if plat.endswith("arm64") else "ELF-x86_64"


def read_members(path, is_zip, want):
    """返回 {相对路径: bytes}，只取 want 里的（相对路径，无顶层目录）。"""
    out = {}
    if is_zip:
        with zipfile.ZipFile(path) as z:
            for i in z.infolist():
                if i.is_dir():
                    continue
                rel = i.filename.split("/", 1)[1] if "/" in i.filename else i.filename
                if rel in want:
                    out[rel] = z.read(i)
    else:
        with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
            for m in t:
                if not m.isfile():
                    continue
                rel = m.name.split("/", 1)[1] if "/" in m.name else m.name
                if rel in want:
                    out[rel] = t.extractfile(m).read()
    return out


print("=" * 72)
print("  补审 1：主程序与 ligolo 的架构")
print("=" * 72)

BIN_NAMES = {
    "windows": ["app/artex.exe", "app/data/tools/ligolo-agent.exe", "app/data/tools/ligolo-proxy"],
    "macos-arm64": ["artex-arm64", "data/tools/ligolo-agent", "data/tools/ligolo-proxy"],
    "macos-x86_64": ["artex-amd64", "data/tools/ligolo-agent", "data/tools/ligolo-proxy"],
    "linux-amd64": ["artex", "data/tools/ligolo-agent", "data/tools/ligolo-proxy"],
    "linux-arm64": ["artex", "data/tools/ligolo-agent", "data/tools/ligolo-proxy"],
}

bad = 0
for plat, fn, isz in PKGS:
    path = os.path.join(BASE, fn)
    want = set(BIN_NAMES[plat])
    got = read_members(path, isz, want)
    for rel in BIN_NAMES[plat]:
        data = got.get(rel)
        if data is None:
            print("  [x] %-14s %-32s 包内没有" % (plat, rel))
            bad += 1
            continue
        a = arch_of(data[:32])
        exp = expect(plat, rel)
        okmark = "✓" if a == exp else "✗"
        if a != exp:
            bad += 1
        print("  [%s] %-14s %-32s %s（期望 %s）" % (okmark, plat, rel, a, exp))

print()
print("=" * 72)
print("  补审 2：sh 脚本语法（bash -n）")
print("=" * 72)
def find_bash():
    b = shutil.which("bash")
    if b:
        return b
    # Windows 上 Git for Windows 的 bash 默认不在 PATH
    for c in (r"C:\Program Files\Git\bin\bash.exe",
              r"C:\Program Files\Git\usr\bin\bash.exe",
              r"C:\Program Files (x86)\Git\bin\bash.exe",
              os.path.expandvars(r"%LOCALAPPDATA%\Programs\Git\bin\bash.exe"),
              r"C:\msys64\usr\bin\bash.exe",
              r"C:\cygwin64\bin\bash.exe",
              "/bin/bash", "/usr/bin/bash"):
        if c and os.path.isfile(c):
            return c
    return None


bash = find_bash()
if not bash:
    print("  ! 本机没有 bash，跳过（mac/Linux 上首次运行 install-deps.sh 也会暴露语法错）")
else:
    for plat, fn, isz in PKGS:
        if plat == "windows":
            continue
        want = {"install-deps.sh", "start-artex.sh", "python-tools.sh",
                "reset-password.sh", "apply-update.sh"}
        got = read_members(os.path.join(BASE, fn), isz, want)
        for rel in sorted(want):
            data = got.get(rel)
            if data is None:
                print("  [x] %-14s %-20s 包内没有" % (plat, rel))
                bad += 1
                continue
            tmp = os.path.join(os.environ.get("TEMP", "/tmp"), "_syn_" + rel)
            io.open(tmp, "wb").write(data)
            p = subprocess.run([bash, "-n", tmp], capture_output=True, text=True)
            os.remove(tmp)
            if p.returncode != 0:
                print("  [x] %-14s %-20s %s" % (plat, rel, (p.stderr or "").strip()[:100]))
                bad += 1
            else:
                print("  [✓] %-14s %-20s 语法通过" % (plat, rel))

print()
print("=" * 72)
print("  补审 3：包内 deploy-defaults.json 的 agent 数")
print("=" * 72)
for plat, fn, isz in PKGS:
    rel = "app/data/deploy-defaults.json" if plat == "windows" else "data/deploy-defaults.json"
    got = read_members(os.path.join(BASE, fn), isz, {rel})
    data = got.get(rel)
    if data is None:
        print("  [x] %-14s 没有 %s" % (plat, rel))
        bad += 1
        continue
    try:
        j = json.loads(data.decode("utf-8-sig"))
    except Exception as e:
        print("  [x] %-14s 解析失败: %s" % (plat, e))
        bad += 1
        continue
    keys = []
    if isinstance(j, dict):
        for k in ("agents", "agent_keys", "enabled_agents"):
            v = j.get(k)
            if isinstance(v, list):
                keys = [x if isinstance(x, str) else x.get("key", "?") for x in v]
                break
            if isinstance(v, dict):
                # 实际结构：{"agents": {"worker": {...}, "pentest": {...}}}
                keys = list(v.keys())
                break
    n_ok = "" if not keys else ("，含 reverser" if "reverser" in keys else "，无 reverser")
    print("  %-14s %d 个 agent%s" % (plat, len(keys) if keys else -1, n_ok))
    if keys and ("reverser" in keys or "code_auditor" in keys):
        bad += 1
        print("       [x] 仍含已下线的 agent")

print()
print("=" * 72)
print("  补审 4：已删的 chains-pwn 是否还有残留")
print("=" * 72)
for plat, fn, isz in PKGS:
    path = os.path.join(BASE, fn)
    hits = []
    if isz:
        with zipfile.ZipFile(path) as z:
            hits = [n for n in z.namelist() if "chains-pwn" in n]
    else:
        with tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape") as t:
            hits = [m.name for m in t if "chains-pwn" in m.name]
    if hits:
        print("  [x] %-14s %d 处残留: %s" % (plat, len(hits), hits[0]))
        bad += 1
    else:
        print("  [✓] %-14s 无残留" % plat)

print()
print("=" * 72)
print("  补审结论：%d 个问题" % bad)
print("=" * 72)
sys.exit(0 if bad == 0 else 1)
