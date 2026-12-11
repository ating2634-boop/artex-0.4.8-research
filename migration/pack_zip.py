"""ARTEX 迁移包打包器（UTF-8 文件名安全版）

为什么不用 tar/Compress-Archive：
  Windows 上 bsdtar 写 zip 时按系统 ANSI 代码页（本机 cp936/GBK）编码非 ASCII 文件名，
  且不设 zip 的 UTF-8(EFS) 标志 → 换到英文/其它语言的新电脑解压会变成乱码。
  Python 的 zipfile 对非 ASCII 名一律写 UTF-8 并置 EFS 位，跨语言系统都正确。

用法：
    python pack_zip.py <输出.zip> [--with-dsh-toolkit]
"""

import os
import sys
import time
import fnmatch
import zipfile

ROOTS = [
    (r"D:\ARTEX", "ARTEX"),
    (r"D:\pgsql", "pgsql"),
    (r"D:\pgdata", "pgdata"),
    (r"C:\Users\Ql\.dsh\redteam", "redteam"),
]

# 相对归档路径（含 / 前缀）的前缀匹配，命中即跳过
EXCLUDES = [
    "ARTEX/data/tools/impacket",        # 目录联接：解包需管理员权限 → 由部署脚本重建
    "ARTEX/data/.delete-staging",
    "ARTEX/_q.sql",
    "ARTEX/_boot.log",
    "ARTEX/_boot.err",
    "ARTEX/_boot.err.log",
    "ARTEX/4…最多",                      # 0 字节的意外残留
    "ARTEX/web/node_modules",            # 760M 前端构建依赖：前端已嵌进 artex.exe，新机不需要
    "ARTEX/web/.next",                   # Next 构建缓存，同上
    "redteam/toolkit",                  # 1.6G DSH 自带工具，ARTEX 不用（除非 --with-dsh-toolkit）
]


EXCLUDE_GLOBS = [
    "ARTEX/artex.old-*.exe",  # 本机回滚副本，迁到新机无用
]


def is_link(p):
    try:
        if os.path.islink(p):
            return True
        if hasattr(os.path, "isjunction") and os.path.isjunction(p):
            return True
    except OSError:
        return True
    return False


def excluded(arc, excludes):
    for e in excludes:
        if arc == e or arc.startswith(e + "/"):
            return True
    for g in EXCLUDE_GLOBS:
        if fnmatch.fnmatch(arc, g):
            return True
    return False


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else r"D:\artex-migrate.zip"
    keep_toolkit = "--with-dsh-toolkit" in sys.argv
    # 默认排除 redteam/toolkit（1.6G，DSH 自带工具，ARTEX 不需要）；
    # 只有显式 --with-dsh-toolkit 时才把这条从排除表里拿掉。
    excludes = [e for e in EXCLUDES
                if not (e.startswith("redteam/toolkit") and keep_toolkit)]

    if os.path.exists(out):
        os.remove(out)

    n_files = n_dirs = n_skip = 0
    raw_bytes = 0
    t0 = time.time()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, allowZip64=True, compresslevel=6) as zf:
        for src, prefix in ROOTS:
            if not os.path.isdir(src):
                print("  [!] 跳过不存在的目录：%s" % src)
                continue
            if excluded(prefix, excludes):
                continue
            for dirpath, dirnames, filenames in os.walk(src):
                rel = os.path.relpath(dirpath, os.path.dirname(src))
                arc_dir = rel.replace(os.sep, "/")
                # 目录级排除
                dirnames[:] = [
                    d for d in dirnames
                    if not excluded(arc_dir + "/" + d, excludes) and not is_link(os.path.join(dirpath, d))
                ]
                if excluded(arc_dir, excludes):
                    continue
                zf.writestr(arc_dir + "/", "")
                n_dirs += 1
                for fn in filenames:
                    full = os.path.join(dirpath, fn)
                    arc = arc_dir + "/" + fn
                    if excluded(arc, excludes) or is_link(full):
                        n_skip += 1
                        continue
                    try:
                        zf.write(full, arc)
                        raw_bytes += os.path.getsize(full)
                        n_files += 1
                    except OSError as e:
                        print("  [!] 读不到，跳过：%s（%s）" % (full, e))
                        n_skip += 1
                    if n_files % 5000 == 0:
                        print("    ... 已写入 %d 个文件（%.0f MB）%.1f 分钟"
                              % (n_files, os.path.getsize(out) / 1048576, (time.time() - t0) / 60))

    size = os.path.getsize(out) / 1048576
    print("  [+] %s" % out)
    print("      文件 %d 个 / 目录 %d 个 / 跳过 %d 个" % (n_files, n_dirs, n_skip))
    print("      原始 %.0f MB → 压缩后 %.0f MB，用时 %.1f 分钟"
          % (raw_bytes / 1048576, size, (time.time() - t0) / 60))

    # 自查：所有条目名必须是合法 UTF-8，且非 ASCII 名必须带 EFS 标志
    with zipfile.ZipFile(out) as zf:
        bad_utf8 = bad_efs = 0
        for i in zf.infolist():
            try:
                nm = i.filename.encode("cp437").decode("utf-8")
            except Exception:
                nm = i.filename
            if nm.isascii():
                continue
            if not (i.flag_bits & 0x800):
                bad_efs += 1
            else:
                bad_utf8 += 1
        print("      自查：非 ASCII 名条目全部带 UTF-8 标志" if bad_efs == 0
              else "      [x] 自查失败：%d 条非 ASCII 名没带 UTF-8 标志" % bad_efs)

    import hashlib
    h = hashlib.sha256()
    with open(out, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    with open(out + ".sha256", "w", encoding="ascii") as fh:
        fh.write("%s  %s\n" % (h.hexdigest().upper(), os.path.basename(out)))
    print("      SHA256 = %s" % h.hexdigest().upper())


if __name__ == "__main__":
    main()
