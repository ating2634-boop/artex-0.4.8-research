#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""pack-tools.py —— 把红队工具链单独打成一个包（一次性交付物）

为什么要拆开：
  `redteam/toolkit` 在你现有发布包里占 86%（解压后 1099 MB / 压缩后约 580 MB），
  但 jdk11、蚁剑、冰蝎、哥斯拉、各种 ELF 载荷几个月都不会变一次。每次改程序都把它
  重压一遍，才是「每次打包文件很大」的根因。

  拆成两件：
    · 主包（pack-share.ps1 默认，不带 -WithTools）  ~100 MB   每次更新重打
    · 工具链包（本脚本）                            ~580 MB   发一次，之后不动
    · 增量包（packaging/make_update.py）             几 MB     日常更新

用法：
  python packaging/pack-tools.py                       # 默认源 D:\\ARTEX\\redteam\\toolkit
  python packaging/pack-tools.py --src <toolkit目录> --out D:\\ARTEX-ergai

产物：
  ARTEX-toolkit-<日期>.zip            解压到包根（与 ARTEX/ 同级）即可
  ARTEX-toolkit-<日期>.zip.sha256     校验值
  ARTEX-toolkit-<日期>.zip.files.txt  文件清单（人可核对、也可给增量脚本做基线）

排除项（重要）：
  · vps/          SSH 私钥与隧道密钥 —— 绝不外发
  · __pycache__/  解释器缓存
  · *.log *.err   运行残留
"""
import argparse
import hashlib
import os
import sys
import time
import zipfile

# 绝不外发
EXCLUDE_DIRS = {"vps", "__pycache__", ".git", ".idea", ".vscode"}
# 运行残留
EXCLUDE_EXT = {".log", ".err"}


def should_skip(rel_path, name):
    parts = rel_path.replace("\\", "/").split("/")
    if any(p in EXCLUDE_DIRS for p in parts):
        return True
    if os.path.splitext(name)[1].lower() in EXCLUDE_EXT:
        return True
    return False


def walk(src):
    for root, dirs, files in os.walk(src):
        dirs[:] = [d for d in dirs if d not in EXCLUDE_DIRS]
        for f in files:
            full = os.path.join(root, f)
            rel = os.path.relpath(full, src).replace("\\", "/")
            if should_skip(rel, f):
                continue
            yield rel, full


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", default=r"D:\ARTEX\redteam\toolkit")
    ap.add_argument("--out", default=r"D:\ARTEX-ergai")
    ap.add_argument("--name", default="")
    a = ap.parse_args()

    if not os.path.isdir(a.src):
        print(f"找不到工具链目录: {a.src}")
        return 1
    os.makedirs(a.out, exist_ok=True)
    stamp = time.strftime("%Y%m%d")
    name = a.name or f"ARTEX-toolkit-{stamp}.zip"
    dst = os.path.join(a.out, name)

    items = list(walk(a.src))
    total = sum(os.path.getsize(p) for _, p in items)
    print(f"源   {a.src}")
    print(f"文件 {len(items)} 个，原始 {total/1048576:.0f} MB")
    print(f"排除 vps/ __pycache__/ *.log *.err")
    print(f"输出 {dst}\n")

    t0 = time.time()
    want = dict(items)
    n = 0
    with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED, allowZip64=True, compresslevel=6) as z:
        for rel, full in items:
            # 统一用 UTF-8 + flag（标准做法，7-Zip / WinRAR / 资源管理器都能正确显示中文）
            zi = zipfile.ZipInfo(rel)
            zi.compress_type = zipfile.ZIP_DEFLATED
            st = os.stat(full)
            zi.date_time = time.localtime(st.st_mtime)[:6]
            zi.external_attr = (0o755 if os.path.splitext(rel)[1] in (".exe", ".sh") or "." not in os.path.basename(rel) else 0o644) << 16
            with open(full, "rb") as f:
                z.writestr(zi, f.read())
            n += 1
            if n % 200 == 0:
                print(f"  … {n}/{len(items)}", flush=True)

    size = os.path.getsize(dst)
    h = hashlib.sha256()
    with open(dst, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    hexd = h.hexdigest()

    open(dst + ".sha256", "w", encoding="utf-8").write(f"{hexd}  {name}\n")

    lines = [f"ARTEX 工具链包 {name}",
             f"生成时间 {time.strftime('%Y-%m-%d %H:%M:%S')}",
             f"源 {a.src}",
             f"文件 {len(items)} 个，原始 {total/1048576:.1f} MB，压缩后 {size/1048576:.1f} MB",
             f"sha256 {hexd}",
             "",
             "解压方法：把这个 zip 解压到发布包的根目录（与 ARTEX/ 或 artex 同一层），",
             "会得到 redteam/toolkit/…，ARTEX 的 doctor 与 worker 即可直接调用。",
             "",
             "== 文件清单 =="]
    for rel, full in items:
        lines.append(f"{os.path.getsize(full):>12}  {rel}")
    open(dst + ".files.txt", "w", encoding="utf-8").write("\n".join(lines) + "\n")

    print(f"\n完成  {size/1048576:.1f} MB（压缩率 {size/total*100:.0f}%）耗时 {time.time()-t0:.0f}s")
    print(f"      sha256 {hexd}")
    print(f"      清单 {name}.files.txt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
