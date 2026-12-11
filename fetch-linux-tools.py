#!/usr/bin/env python3
"""下载 Linux 版红队工具（arm64 + x86_64），供 pack-mac.py 打进发布包。

只走公开发布的 GitHub Release 资产，不做任何构建。每个工具解开后只取
那一个可执行文件，其余（README/LICENSE）丢弃。

为什么用 curl 而不是 requests/urllib：本机 PowerShell 的 HTTP 栈在拿
Content-Length 和重定向时行为不一致，curl.exe 是 Windows 10+ 自带的，
行为可预测，还能直接用系统代理。
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import tarfile
import zipfile

CURL = "curl.exe"
# 本机 clash 监听 7892；不走代理时 github.com 直连会超时
PROXY = "http://127.0.0.1:7892"

# key -> (repo, 资产名模板 {ver}/{arch}, 解压后要取的文件名)
#   {ver}  去掉前导 v 的版本号
#   {arch} arm64 / x86_64
TOOLS = {
    "nuclei":    ("projectdiscovery/nuclei",    "nuclei_{ver}_linux_{arch}.zip",       "nuclei"),
    "httpx":     ("projectdiscovery/httpx",     "httpx_{ver}_linux_{arch}.zip",        "httpx"),
    "subfinder": ("projectdiscovery/subfinder", "subfinder_{ver}_linux_{arch}.zip",    "subfinder"),
    "naabu":     ("projectdiscovery/naabu",     "naabu_{ver}_linux_{arch}.zip",        "naabu"),
    "dnsx":      ("projectdiscovery/dnsx",      "dnsx_{ver}_linux_{arch}.zip",         "dnsx"),
    "katana":    ("projectdiscovery/katana",    "katana_{ver}_linux_{arch}.zip",       "katana"),
    "ffuf":      ("ffuf/ffuf",                  "ffuf_{ver}_linux_{arch}.tar.gz",      "ffuf"),
    "chisel":    ("jpillora/chisel",            "chisel_{ver}_linux_{arch}.gz",       "chisel"),
}


def run(cmd, **kw):
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def latest_tag(repo):
    """用重定向拿最新 tag，避免 GitHub API 限流。"""
    r = run([CURL, "-sS", "-x", PROXY, "-o", os.devnull, "-w", "%{redirect_url}",
             "--max-time", "20", f"https://github.com/{repo}/releases/latest"])
    url = (r.stdout or "").strip()
    m = re.search(r"/tag/(v[0-9][^/\s]*)$", url)
    if not m:
        return None, url or r.stderr.strip()
    return m.group(1), url


def _looks_like_archive(path):
    """检查文件头，排除 HTML 错误页 / 被截断的下载。"""
    try:
        with open(path, "rb") as f:
            head = f.read(4)
    except OSError:
        return False
    return head[:2] == b"PK" or head[:2] == b"\x1f\x8b"


def download(url, dest, tries=3):
    """带重试的下载；每次都校验文件头，防止拿到 GitHub 的错误页。"""
    last = ""
    for attempt in range(1, tries + 1):
        if os.path.exists(dest):
            os.remove(dest)
        r = run([CURL, "-sS", "-x", PROXY, "-L",
                 "--retry", "3", "--retry-delay", "2", "--retry-all-errors",
                 "--connect-timeout", "20", "--max-time", "900",
                 "-o", dest, url])
        if r.returncode != 0:
            last = (r.stderr or "curl exit %d" % r.returncode).strip()
            continue
        if not os.path.isfile(dest) or os.path.getsize(dest) == 0:
            last = "empty file"
            continue
        if not _looks_like_archive(dest):
            # 常见于被墙/限流时 GitHub 返回的 HTML 页面
            with open(dest, "rb") as f:
                head = f.read(200)
            last = "not an archive (head=%r)" % head[:60]
            continue
        return True, os.path.getsize(dest)
    return False, last


def extract_one(archive, want, out_path):
    """从 zip / tar.gz / .gz 里取出 want 这个文件，写到 out_path。"""
    if archive.endswith(".zip"):
        with zipfile.ZipFile(archive) as z:
            for name in z.namelist():
                if os.path.basename(name) == want:
                    with z.open(name) as src, open(out_path, "wb") as dst:
                        shutil.copyfileobj(src, dst)
                    return True
        return False
    if archive.endswith(".tar.gz"):
        with tarfile.open(archive, "r:gz") as t:
            for m in t.getmembers():
                if os.path.basename(m.name) == want and m.isfile():
                    with t.extractfile(m) as src, open(out_path, "wb") as dst:
                        shutil.copyfileobj(src, dst)
                    return True
        return False
    if archive.endswith(".gz"):
        # 单文件 gz，解开就是那个二进制
        import gzip
        with gzip.open(archive, "rb") as src, open(out_path, "wb") as dst:
            shutil.copyfileobj(src, dst)
        return True
    return False


def norm_arch(a):
    """把 amd64 / x86_64 / x64 统一成 amd64；arm64 / aarch64 统一成 arm64。"""
    if a in ("amd64", "x86_64", "x64"):
        return "amd64"
    if a in ("arm64", "aarch64"):
        return "arm64"
    return a


def macho_arch(path):
    """读可执行文件头，返回 'arm64' / 'x86_64' / None。

    同时支持 Mach-O（macOS）与 ELF（Linux）——两个平台的工具都用这个
    函数校验架构，免得为每个平台各写一份。
    """
    try:
        with open(path, "rb") as f:
            hdr = f.read(20)
    except OSError:
        return None
    if len(hdr) < 20:
        return None

    # Mach-O 64（小端）：CF FA ED FE
    if hdr[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
        cputype = int.from_bytes(hdr[4:8], "little")
        return {16777228: "arm64", 16777223: "x86_64"}.get(cputype)

    # ELF：7F 45 4C 46，e_machine 在 offset 18（2 字节小端）
    if hdr[:4] == b"\x7fELF":
        em = int.from_bytes(hdr[18:20], "little")
        return {0x3E: "x86_64", 0xB7: "arm64"}.get(em)

    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=r"D:\ARTEX\linux-tools", help="输出目录")
    ap.add_argument("--arch", nargs="+", default=["arm64", "x86_64"], help="要下的架构")
    ap.add_argument("--only", nargs="+", help="只下这几个工具")
    args = ap.parse_args()

    out = os.path.abspath(args.out)
    tmp = os.path.join(out, "_dl")
    os.makedirs(tmp, exist_ok=True)

    names = args.only or list(TOOLS)
    ok, fail = [], []

    for name in names:
        repo, tpl, want = TOOLS[name]
        tag, info = latest_tag(repo)
        if not tag:
            fail.append((name, "拿不到版本号: " + str(info)[:80]))
            print("  %-10s ✗ 版本号" % name)
            continue
        ver = tag.lstrip("v")
        for arch in args.arch:
            # GitHub 资产名里 64 位 Intel 版叫 amd64，不叫 x86_64；
            # 本地文件名仍用 x86_64，跟 mac 上 uname -m 的输出对齐。
            arch_in_name = "amd64" if arch == "x86_64" else arch
            asset = tpl.format(ver=ver, arch=arch_in_name)
            url = f"https://github.com/{repo}/releases/download/{tag}/{asset}"
            arc = os.path.join(tmp, asset)
            good, info = download(url, arc)
            if not good:
                fail.append((f"{name}/{arch}", str(info)[:80]))
                print("  %-10s %-7s ✗ 下载失败" % (name, arch))
                continue
            dest = os.path.join(out, f"{name}-{arch}")
            # 已经下过且架构正确的，跳过（重复跑时省时间）
            if os.path.isfile(dest) and norm_arch(macho_arch(dest)) == norm_arch(arch):
                size = os.path.getsize(dest) / 1048576
                print("  %-10s %-7s = 已有  %.1f MB" % (name, arch, size))
                ok.append((name, arch, size))
                os.remove(arc)
                continue
            if not extract_one(arc, want, dest):
                fail.append((f"{name}/{arch}", "解压后找不到 " + want))
                print("  %-10s %-7s ✗ 解压失败" % (name, arch))
                os.remove(arc)
                continue
            arch_got = macho_arch(dest)
            if norm_arch(arch_got) != norm_arch(arch):
                fail.append((f"{name}/{arch}", f"架构不符: 实际 {arch_got}"))
                print("  %-10s %-7s ✗ 架构不符（%s）" % (name, arch, arch_got))
                os.remove(arc)
                os.remove(dest)
                continue
            os.chmod(dest, 0o755)
            size = os.path.getsize(dest) / 1048576
            print("  %-10s %-7s ✓ %s  %.1f MB" % (name, arch, tag, size))
            ok.append((name, arch, size))
            os.remove(arc)

    shutil.rmtree(tmp, ignore_errors=True)

    total = sum(s for _, _, s in ok)
    print("\n  成功 %d 个，共 %.1f MB" % (len(ok), total))
    if fail:
        print("  失败 %d 个：" % len(fail))
        for n, why in fail:
            print("    %-16s %s" % (n, why))
        sys.exit(1)
    print("  输出: " + out)


if __name__ == "__main__":
    main()

