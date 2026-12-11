#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""用 Python 的 tarfile/zipfile 压缩发布包。

为什么不用 tar 命令：
  Git Bash 自带的 tar 在这个仓库的目录结构上会静默失败（-tzf 返回 0 条目、
  -czf 不出文件），而 Windows 自带 tar 是 bsdtar，对 UTF-8 长路径也会出岔子。
  Python 的 tarfile 行为确定，且能精确控制归档内的路径（不带盘符、用 /）。
"""
import io
import os
import sys
import tarfile
import zipfile


def _looks_executable(path):
    """按魔数判断是不是可执行文件（ELF / Mach-O / PE）。

    Windows 上所有文件 mode 都是 666，没法靠 os.access 判断。
    """
    try:
        with open(path, "rb") as f:
            h = f.read(4)
    except OSError:
        return False
    if h[:4] == b"ELF":
        return True
    if h[:4] in (bytes([0xcf,0xfa,0xed,0xfe]), bytes([0xce,0xfa,0xed,0xfe])):
        return True
    if h[:2] == b"MZ":
        return True
    return False


def tar_dir(src_parent, name, dst_tgz):
    """把 src_parent/name 整个目录打进 dst_tgz，归档内顶层就是 name/。"""
    src = os.path.join(src_parent, name)
    if not os.path.isdir(src):
        print("  ✗ 源目录不存在: %s" % src)
        return None
    if os.path.exists(dst_tgz):
        os.remove(dst_tgz)
    n = 0
    with tarfile.open(dst_tgz, "w:gz", compresslevel=6) as t:
        for dp, dns, fns in os.walk(src):
            dns.sort()
            for d in dns:
                full = os.path.join(dp, d)
                arc = os.path.join(name, os.path.relpath(full, src)).replace("\\", "/")
                ti = t.gettarinfo(full, arcname=arc)
                t.addfile(ti)
            for f in sorted(fns):
                full = os.path.join(dp, f)
                arc = os.path.join(name, os.path.relpath(full, src)).replace("\\", "/")
                try:
                    ti = t.gettarinfo(full, arcname=arc)
                except OSError:
                    continue
                # Windows 上文件系统没有 exec 位，gettarinfo 出来的 mode 是 666。
                # 脚本/二进制打进 tar 后到 Linux 上就不可执行了 —— 必须在这里补。
                # 判据：.sh 一律 755；其余靠 _looks_executable 判断魔数。
                base = os.path.basename(full)
                if base.endswith(".sh"):
                    ti.mode = 0o755
                elif _looks_executable(full):
                    ti.mode = 0o755
                try:
                    fh = open(full, "rb")
                except OSError:
                    continue
                with fh:
                    try:
                        t.addfile(ti, fh)
                        n += 1
                    except OSError:
                        pass
        # 顶层目录自身
        ti = t.gettarinfo(src, arcname=name)
        t.addfile(ti)
    return n


def zip_dir(src_parent, name, dst_zip):
    src = os.path.join(src_parent, name)
    if not os.path.isdir(src):
        print("  ✗ 源目录不存在: %s" % src)
        return None
    if os.path.exists(dst_zip):
        os.remove(dst_zip)
    n = 0
    with zipfile.ZipFile(dst_zip, "w", zipfile.ZIP_DEFLATED, compresslevel=6,
                         allowZip64=True) as z:
        for dp, dns, fns in os.walk(src):
            dns.sort()
            for d in dns:
                full = os.path.join(dp, d)
                arc = os.path.join(name, os.path.relpath(full, src)).replace("\\", "/") + "/"
                z.writestr(zipfile.ZipInfo(arc), b"")
            for f in sorted(fns):
                full = os.path.join(dp, f)
                arc = os.path.join(name, os.path.relpath(full, src)).replace("\\", "/")
                try:
                    z.write(full, arc)
                    n += 1
                except OSError:
                    pass
    return n


# 压缩包名改成中文短名。原先 ARTEX-0.4.2-Linux-amd64_Linux-64位.tar.gz 这种
# 把平台信息写了两遍（英文一遍、中文一遍），太长。直接只用中文，版本号保留。
# 顺序敏感：先匹配更长的键（Linux-arm64 要在 Linux-amd64 之前，macOS-* 同理）。
ZH_NAME = [
    ("Windows-x64-full", "Windows64位"),
    ("Linux-arm64",      "LinuxARM64位"),
    ("Linux-amd64",      "Linux64位"),
    ("macOS-arm64",      "Mac苹果芯片"),
    ("macOS-x86_64",     "MacIntel芯片"),
]

def zh_name(dirname: str) -> str:
    """ARTEX-0.4.2-Linux-amd64 → ARTEX-0.4.2-Linux64位"""
    for key, label in ZH_NAME:
        if key in dirname:
            return dirname.replace(key, label)
    return dirname


def main():
    stage = sys.argv[1] if len(sys.argv) > 1 else r"D:\pkg63b"
    dest = sys.argv[2] if len(sys.argv) > 2 else r"D:\ARTEX-ergai\发布包-0.3.63"
    os.makedirs(dest, exist_ok=True)

    for name in sorted(os.listdir(stage)):
        src = os.path.join(stage, name)
        if not os.path.isdir(src):
            continue
        if "Windows" in name:
            out = os.path.join(dest, zh_name(name) + ".zip")
            n = zip_dir(stage, name, out)
        else:
            out = os.path.join(dest, zh_name(name) + ".tar.gz")
            n = tar_dir(stage, name, out)
        if n is None:
            continue
        print("  %-38s %5d 文件  %6.1f MB"
              % (os.path.basename(out), n, os.path.getsize(out) / 1048576))
    return 0


if __name__ == "__main__":
    sys.exit(main())
