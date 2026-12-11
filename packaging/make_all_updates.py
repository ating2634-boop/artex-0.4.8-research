#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""make_all_updates.py —— 一次生成所有平台的增量更新包

用法:
  python packaging/make_all_updates.py --base-dir D:\\ARTEX-ergai --new-dir D:\\ARTEX-ergai\\_new

  --base-dir  基线包所在目录（你现在发包的那 5 个）
  --new-dir   新版包所在目录（重新打包后的 5 个）
  --out-dir   输出目录（默认 <base-dir>\\_updates\\<日期>）

规则:
  · 两个目录里各找发布包，按平台标识配对：
      win / linux-amd64 / linux-arm64 / macos-amd64 / macos-arm64
  · 输出格式跟随**新版包**（新版是 zip 就出 zip，tar.gz 就出 tar.gz）
  · 自动跳过：Source源码、toolkit、update*、.novps、.unified
  · 逐对调用 make_update.py，最后汇总体积并列出待发文件

产出（每个平台一套四件）:
  update-<平台>.zip/.tar.gz + .sha256 + .changes.txt + .deleted.txt + .meta.json
"""
import argparse
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
MAKE_UPDATE = os.path.join(HERE, "make_update.py")

SKIP_WORDS = ("source", "toolkit", "update", "novps", "unified", "源码")
PLATFORMS = ("win", "linux-amd64", "linux-arm64", "macos-amd64", "macos-arm64")


def platform_of(name):
    n = name.lower()
    if any(w in n for w in SKIP_WORDS):
        return None
    if "win" in n or "friend" in n:
        return "win"
    # 包名里 x86_64 和 amd64 是同一个架构，两种写法都要认
    # （Windows 上生成的 mac 包习惯叫 x86_64，Linux 包叫 amd64）。
    for os_ in ("linux", "macos"):
        for arch, aliases in (("amd64", ("amd64", "x86_64", "x64")), ("arm64", ("arm64", "aarch64"))):
            key = f"{os_}-{arch}"
            if key in n or key.replace("-", "") in n.replace("-", ""):
                return key
            for a in aliases:
                if f"{os_}-{a}" in n or f"{os_}_{a}" in n or f"{os_}{a}" in n.replace("-", ""):
                    return key
    return None


def collect(d):
    out = {}
    if not os.path.isdir(d):
        return out
    for f in sorted(os.listdir(d)):
        if not f.endswith((".zip", ".tar.gz")):
            continue
        p = platform_of(f)
        if p and p not in out:
            out[p] = os.path.join(d, f)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base-dir", required=True)
    ap.add_argument("--new-dir", default="")
    ap.add_argument("--out-dir", default="")
    a = ap.parse_args()

    base_dir = a.base_dir
    new_dir = a.new_dir or os.path.join(base_dir, "_new")
    out_dir = a.out_dir or os.path.join(base_dir, "_updates", time.strftime("%Y%m%d"))

    b = collect(base_dir)
    n = collect(new_dir)
    print(f"基线目录 {base_dir}")
    for k in PLATFORMS:
        print(f"   {k:<14} {'✓ ' + os.path.basename(b[k]) if k in b else '（缺）'}")
    print(f"新版目录 {new_dir}")
    for k in PLATFORMS:
        print(f"   {k:<14} {'✓ ' + os.path.basename(n[k]) if k in n else '（缺）'}")

    pairs = [(k, b[k], n[k]) for k in PLATFORMS if k in b and k in n]
    if not pairs:
        print("\n没有可配对的包。把新版包放进 --new-dir 再跑。")
        return 1

    os.makedirs(out_dir, exist_ok=True)
    print(f"\n输出 {out_dir}\n")

    made = []
    for plat, bp, np_ in pairs:
        ext = ".zip" if np_.lower().endswith(".zip") else ".tar.gz"
        out = os.path.join(out_dir, f"update-{plat}{ext}")
        print("=" * 70)
        print(f"[{plat}] {os.path.basename(bp)}  →  {os.path.basename(np_)}")
        r = subprocess.run([sys.executable, MAKE_UPDATE, "--base", bp, "--new", np_, "--out", out])
        if r.returncode != 0:
            print(f"  ✗ 失败（退出码 {r.returncode}）")
            continue
        made.append((plat, out, os.path.getsize(out)))

    print("\n" + "=" * 70)
    print("汇总")
    print(f"{'平台':<16}{'更新包':<34}{'体积':>10}")
    print("-" * 62)
    total = 0
    for plat, out, size in made:
        total += size
        print(f"{plat:<16}{os.path.basename(out):<34}{size/1048576:>9.2f} MB")
    print("-" * 62)
    print(f"{'合计':<16}{len(made)} 个包{'':<26}{total/1048576:>9.2f} MB")

    if made:
        print("\n每个平台要发的是四件套（都在 " + os.path.basename(out_dir) + "）：")
        print("  update-<平台>.zip|.tar.gz   .sha256   .changes.txt   .deleted.txt   (+ .meta.json)")
        print("\n发之前建议跑一道门禁：")
        print(f"  python \"{os.path.join(os.path.dirname(base_dir), 'ARTEX-ergai', '_verify', 'leakscan.py')}\" <更新包>")
    return 0


if __name__ == "__main__":
    sys.exit(main())
