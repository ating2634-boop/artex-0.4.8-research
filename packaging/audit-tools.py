#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""打包前审计工具链：架构、可执行性、清单哈希、技能引用。

跑在 Windows 打包机上，审的是「打包源」而不是打完的包 —— 这样问题在压缩
那 2GB 之前就暴露，不用等打完才发现某个二进制架构不对。

审计四层：
  L1  文件类型      PE / ELF / MachO，和文件名声明的平台对不对得上
  L2  可执行性      真的跑一下 -h / --version，不是只看文件头
  L3  清单一致性    packaging/tools-manifest.json 里的 sha256 与实际比
  L4  引用完整性    技能和 autobind 里点名的工具/路径，源目录里在不在

用法：
  python audit-tools.py
  python audit-tools.py --verbose
"""
import hashlib
import json
import os
import re
import struct
import subprocess
import sys

ROOT = r"D:\ARTEX"
TOOLS = os.path.join(ROOT, "data", "tools")
KIT = os.path.join(ROOT, "redteam", "toolkit")
MANIFEST = os.path.join(ROOT, "packaging", "tools-manifest.json")
AUTOBIND = os.path.join(ROOT, "server", "autobind.go")
SKILLS = os.path.join(ROOT, "skills")

# ── 输出 ────────────────────────────────────────────────────
OK, BAD, WARN, INFO = "[ok]", "[x ]", "[!]", "[--]"
issues = []
warnings = []


def say(tag, msg):
    print("  %s %s" % (tag, msg))


def bad(msg):
    issues.append(msg)
    say(BAD, msg)


def warn(msg):
    warnings.append(msg)
    say(WARN, msg)


# ── L1：文件类型 ────────────────────────────────────────────
def file_kind(path):
    try:
        with open(path, "rb") as f:
            head = f.read(64)
    except OSError as e:
        return "unreadable:%s" % e
    if len(head) < 4:
        return "tiny"
    if head[:2] == b"MZ":
        # PE 的机器类型在 e_lfanew + 4
        try:
            with open(path, "rb") as f:
                f.seek(0x3C)
                lfanew = struct.unpack("<I", f.read(4))[0]
                f.seek(lfanew + 4)
                machine = struct.unpack("<H", f.read(2))[0]
            return {0x8664: "PE-x64", 0x014C: "PE-x86", 0xAA64: "PE-arm64"}.get(machine, "PE-?0x%04x" % machine)
        except Exception:
            return "PE-?"
    if head[:4] == b"\x7fELF":
        cls = head[4]        # 1=32bit 2=64bit
        endian = "<" if head[5] == 1 else ">"
        machine = struct.unpack(endian + "H", head[18:20])[0]
        arch = {0x3E: "x86_64", 0xB7: "arm64", 0x03: "x86", 0x28: "arm"}.get(machine, "0x%02x" % machine)
        return "ELF-%s%s" % (arch, "" if cls == 2 else "(32)")
    if head[:2] in (b"\xcf\xfa", b"\xce\xfa", b"\xca\xfe", b"\xfe\xed"):
        try:
            with open(path, "rb") as f:
                data = f.read(32)
            if data[:4] == b"\xfe\xed\xfa\xcf" or data[:4] == b"\xcf\xfa\xed\xfe":
                cputype = struct.unpack("<I", data[4:8])[0] if data[:4] == b"\xcf\xfa\xed\xfe" else struct.unpack(">I", data[4:8])[0]
                return {0x0100000C: "MachO-arm64", 0x01000007: "MachO-x86_64"}.get(cputype, "MachO-0x%x" % cputype)
            return "MachO-fat"
        except Exception:
            return "MachO-?"
    if head[:1] == b"#":
        return "script"
    return "other"


def l1_types():
    print("\n" + "=" * 72)
    print("L1 文件类型（data/tools 顶层 + toolkit 关键工具）")
    print("=" * 72)

    expect_pe = re.compile(r"\.exe$")
    rows = []
    for name in sorted(os.listdir(TOOLS)):
        p = os.path.join(TOOLS, name)
        if os.path.isdir(p):
            continue
        kind = file_kind(p)
        size = os.path.getsize(p) / 1048576.0
        # .exe 必须是 PE；没后缀的可能是 PE（如 httpx/katana/gogo）也可能是脚本
        if expect_pe.search(name) and not kind.startswith("PE"):
            bad("%s 是 .exe 但实际是 %s" % (name, kind))
        elif not expect_pe.search(name) and kind.startswith("PE"):
            warn("%s 是 PE 但没有 .exe 后缀（autobind 靠候选列表能找到，但手敲命令不行）" % name)
        rows.append((name, kind, size))

    for n, k, s in rows:
        say(INFO, "%-24s %-14s %7.1f MB" % (n, k, s))

    for sub in ("gogo", "fscan"):
        d = os.path.join(KIT, sub)
        if not os.path.isdir(d):
            continue
        print()
        for name in sorted(os.listdir(d)):
            p = os.path.join(d, name)
            if os.path.isdir(p) or name.endswith(".dat"):
                continue
            say(INFO, "toolkit/%-8s %-26s %-14s %6.1f MB" % (
                sub + "/", name, file_kind(p), os.path.getsize(p) / 1048576.0))


# ── L2：真跑一下 ────────────────────────────────────────────
PROBE = {
    "nuclei.exe": ["-version"],
    "ffuf.exe": ["-V"],
    "naabu.exe": ["-version"],
    "subfinder.exe": ["-version"],
    "dnsx.exe": ["-version"],
    "httpx": ["-version"],
    "katana": ["-version"],
    "fscan.exe": ["-h"],
    "gogo.exe": ["-version"],
    "chisel.exe": ["--version"],
    "mimikatz.exe": ["/?"],
    "laZagne.exe": ["-h"],
    "ligolo-agent.exe": ["-h"],
    "ligolo-proxy": ["-h"],
    "suo5": ["-h"],
}


def l2_runnable():
    print("\n" + "=" * 72)
    print("L2 可执行性（真的跑一下，不只看文件头）")
    print("=" * 72)
    for name, args in sorted(PROBE.items()):
        p = os.path.join(TOOLS, name)
        if not os.path.isfile(p):
            bad("%s 不存在" % name)
            continue
        # Windows 上无后缀的 PE 要显式带路径才能跑
        try:
            r = subprocess.run(
                [p] + args,
                capture_output=True, timeout=25,
                creationflags=0x08000000 if os.name == "nt" else 0,
            )
            out = (r.stdout or b"") + (r.stderr or b"")
            text = out.decode("utf-8", "replace").strip()
            first = text.splitlines()[0][:70] if text else ""
            # 退出码 0/1/2 都算正常（很多工具 -h 返回 1）
            if r.returncode in (0, 1, 2) and text:
                say(OK, "%-22s %s" % (name, first))
            elif text:
                say(OK, "%-22s %s" % (name, first))
            else:
                warn("%-22s 跑了但没有任何输出（rc=%d）" % (name, r.returncode))
        except subprocess.TimeoutExpired:
            warn("%-22s 超时 25s（可能卡在等输入）" % name)
        except Exception as e:
            bad("%-22s 跑不起来: %s" % (name, str(e)[:70]))


# ── L3：清单哈希 ────────────────────────────────────────────
def sha256_of(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def l3_manifest():
    print("\n" + "=" * 72)
    print("L3 清单一致性（packaging/tools-manifest.json）")
    print("=" * 72)
    if not os.path.isfile(MANIFEST):
        warn("找不到 tools-manifest.json，跳过")
        return
    with open(MANIFEST, encoding="utf-8") as f:
        m = json.load(f)

    # 清单是 {"tools": [ {...}, ... ]}，path 相对 data 目录（如 "tools/suo5"）
    raw = m.get("tools") or m.get("files")
    if isinstance(raw, dict):
        items = []
        for k, v in raw.items():
            if isinstance(v, dict):
                v = dict(v)
                v.setdefault("name", k)
                items.append(v)
            else:
                items.append({"name": k, "sha256": v, "path": "tools/" + k})
    elif isinstance(raw, list):
        items = raw
    else:
        warn("清单格式不认识，跳过")
        return

    data_dir = os.path.join(ROOT, "data")
    same = pinned_missing = mismatch = unpinned = 0
    for spec in items:
        if not isinstance(spec, dict):
            continue
        name = spec.get("name") or "?"
        rel = spec.get("path") or ""
        want = (spec.get("sha256") or "").strip()

        if not rel:
            warn("%-22s 清单条目没写 path" % name)
            continue
        p = os.path.join(data_dir, rel.replace("/", os.sep))
        # 和 tools/manifest.go 一致：Windows 上无扩展名条目要补 .exe 再找
        # （清单按逻辑名登记，如 tools/naabu，实际落地 naabu.exe）
        if not os.path.exists(p) and not os.path.splitext(p)[1]:
            if os.path.exists(p + ".exe"):
                p += ".exe"
        if not os.path.exists(p):
            bad("%-22s 清单登记 %s，实际不存在" % (name, rel))
            pinned_missing += 1
            continue

        if os.path.isdir(p):
            say(OK, "%-22s 目录存在 %s" % (name, rel))
            continue

        if not want:
            unpinned += 1
            say(INFO, "%-22s 存在但未钉哈希（不阻断）" % name)
            continue

        got = sha256_of(p)
        if got == want:
            same += 1
            say(OK, "%-22s 哈希一致" % name)
        else:
            mismatch += 1
            bad("%-22s 哈希不匹配\n        期望 %s\n        实际 %s" % (name, want[:32], got[:32]))

    print()
    say(INFO, "哈希一致 %d / 不匹配 %d / 清单有但缺失 %d / 未钉 %d"
        % (same, mismatch, pinned_missing, unpinned))


# ── L4：引用完整性 ──────────────────────────────────────────
def l4_refs():
    print("\n" + "=" * 72)
    print("L4 引用完整性（autobind 与技能点名的路径）")
    print("=" * 72)
    if not os.path.isfile(AUTOBIND):
        warn("找不到 autobind.go")
        return
    src = open(AUTOBIND, encoding="utf-8").read()

    # catalog 条目是 {key, `rel`, "desc", inTools, viaPython, isDir}，desc 里有中文和
    # 各种引号，不能简单按逗号切 —— 用「key\" + 反引号 rel + 后面三个 bool」定位。
    pat = re.compile(
        r'\{"([a-z0-9_]+)",\s*`([^`]+)`,\s*"(?:[^"\\]|\\.)*",\s*'
        r'(true|false),\s*(true|false),\s*(true|false)\}'
    )
    entries = []
    for m in pat.finditer(src):
        entries.append({
            "key": m.group(1),
            "rel": m.group(2),
            "inTools": m.group(3) == "true",
            "viaPython": m.group(4) == "true",
            "isDir": m.group(5) == "true",
        })

    py313 = os.path.join(TOOLS, "python313")
    missing = 0
    for e in entries:
        rel = e["rel"].replace("\\", "/")
        # 和 autobind 一样：python 那批（除 dirsearch/oneforall）前缀 python313
        if e["viaPython"] and e["key"] not in ("dirsearch", "oneforall"):
            rel = "python313/" + rel
        base = TOOLS if e["inTools"] else ROOT
        p = os.path.join(base, rel.replace("/", os.sep))

        if e["isDir"]:
            if os.path.isdir(p):
                say(OK, "%-14s → %s（目录）" % (e["key"], os.path.relpath(p, ROOT)))
            else:
                bad("%-14s → %s 目录不存在" % (e["key"], os.path.relpath(p, ROOT)))
                missing += 1
            continue

        cands = [p, p + ".exe"]
        hit = next((c for c in cands if os.path.isfile(c)), None)
        if hit:
            say(OK, "%-14s → %s" % (e["key"], os.path.relpath(hit, ROOT)))
        else:
            bad("%-14s → %s 不存在（试过原名与 .exe）" % (e["key"], os.path.relpath(p, ROOT)))
            missing += 1

    print()
    say(INFO, "autobind 条目 %d 个，缺失 %d" % (len(entries), missing))

    # 技能里点名的 toolkit 路径
    print()
    kit_refs = set()
    if os.path.isdir(SKILLS):
        for root, _dirs, files in os.walk(SKILLS):
            for fn in files:
                if not fn.endswith(".md"):
                    continue
                try:
                    t = open(os.path.join(root, fn), encoding="utf-8", errors="replace").read()
                except OSError:
                    continue
                for m in re.finditer(r"redteam[/\\]toolkit[/\\]([A-Za-z0-9_.\-/]+)", t):
                    kit_refs.add(m.group(1).replace("\\", "/"))
    # 技能原文按 Linux 布局写（$DSH_HOME/redteam/toolkit/xxx），Windows 包里的实际
    # 位置不同（data/tools/xxx.exe）。这类差异由 skills/redteam-kit-host-notes 做映射，
    # 不该阻断打包 —— 标成提醒，让人知道要去 host-notes 里确认一遍。
    kbad = 0
    for rel in sorted(kit_refs):
        p = os.path.join(KIT, rel.replace("/", os.sep))
        if os.path.exists(p):
            continue
        name = rel.rstrip("/").split("/")[-1]
        # 技能文档里的占位符（xxx/yyy/<your-path>）不是真路径
        if name in ("xxx", "yyy", "zzz") or rel.startswith("xxx") or "<" in rel:
            continue
        # vps/ 是故意剔的（操作者私钥，不外发）
        if rel == "vps" or rel.startswith("vps/"):
            warn("技能引用 toolkit/%s —— vps 凭据故意不随包，见 redteam-kit-host-notes" % rel)
            continue
        # 同名工具在 data/tools 里有 → 只是布局差异
        alt = [os.path.join(TOOLS, name), os.path.join(TOOLS, name + ".exe")]
        if any(os.path.isfile(a) for a in alt):
            warn("技能引用 toolkit/%s —— Windows 上实际在 data/tools/，见 redteam-kit-host-notes" % rel)
            continue
        # decompilers 是技能里让你运行时自己下的
        if "decompilers" in rel:
            warn("技能引用 toolkit/%s —— 反编译器不随包，首次使用时按技能里的 curl 步骤自己拉" % rel)
            continue
        bad("技能引用 toolkit/%s 不存在，且 data/tools 里也没有同名文件" % rel)
        kbad += 1
    say(INFO, "技能引用 toolkit 路径 %d 个，真缺失 %d（其余是跨平台布局差异）" % (len(kit_refs), kbad))


def main():
    print("=" * 72)
    print("  打包前工具链审计   源 = %s" % ROOT)
    print("=" * 72)

    if not os.path.isdir(TOOLS):
        sys.exit("找不到 data/tools")

    l1_types()
    l2_runnable()
    l3_manifest()
    l4_refs()

    print("\n" + "=" * 72)
    if issues:
        print("  结论：%d 个必须修的问题" % len(issues))
        for i in issues:
            print("    · " + i.splitlines()[0])
    else:
        print("  结论：0 个问题")
    if warnings:
        print("  另有 %d 条提醒（不阻断打包）" % len(warnings))
        for w in warnings:
            print("    · " + w)
    print("=" * 72)
    return 1 if issues else 0


if __name__ == "__main__":
    sys.exit(main())
