#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""用新的主程序刷新已有的增量包（不依赖基线包）。

场景：0.3.60→0.3.61 的增量包已经生成过，但里面的 app/artex.exe 是带 bug 的旧版。
基线包（0.3.60 完整包）已经删了，没法重新跑 make_all_updates。

这批增量包的内容很简单——只有一个文件：app/artex.exe。
所以直接把新 exe 塞进去、重算哈希、更新元信息就行。

用法：
    python refresh-update.py <增量包目录> <新exe路径> <平台>
    平台：win / linux-amd64 / linux-arm64 / macos-amd64 / macos-arm64
"""
import hashlib
import io
import json
import os
import sys
import tarfile
import zipfile
from datetime import datetime

EXE_IN_ZIP = {
    "win": "app/artex.exe",
    "linux-amd64": "artex",
    "linux-arm64": "artex",
    "macos-amd64": "artex-amd64",
    "macos-arm64": "artex-arm64",
}


def sha256_file(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def refresh_zip(update_path, new_exe):
    """Windows：rt+ 直接替换 zip 里的条目。"""
    member = "app/artex.exe"
    with zipfile.ZipFile(update_path, "r") as z:
        names = z.namelist()
        if member not in names:
            raise SystemExit("zip 里没有 %s，实际有：%s" % (member, names))
        others = {n: z.read(n) for n in names if n != member}

    tmp = update_path + ".tmp"
    with zipfile.ZipFile(tmp, "w", zipfile.ZIP_DEFLATED, compresslevel=9) as z:
        for n, data in others.items():
            z.writestr(n, data)
        z.write(new_exe, member)
    os.replace(tmp, update_path)


def refresh_tar(update_path, new_exe, member):
    """Linux/macOS：重打 tar.gz。"""
    entries = []
    with tarfile.open(update_path, "r:gz") as t:
        for m in t:
            if m.name == member:
                continue
            if m.isfile():
                entries.append((m.name, m.mode, t.extractfile(m).read()))
            else:
                entries.append((m.name, m.mode, None))

    tmp = update_path + ".tmp"
    with tarfile.open(tmp, "w:gz") as t:
        for name, mode, data in entries:
            if data is None:
                continue
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            ti.mode = mode
            ti.mtime = int(datetime.now().timestamp())
            t.addfile(ti, io.BytesIO(data))
        # 新 exe 放最后
        data = open(new_exe, "rb").read()
        ti = tarfile.TarInfo(member)
        ti.size = len(data)
        ti.mode = 0o755
        ti.mtime = int(datetime.now().timestamp())
        t.addfile(ti, io.BytesIO(data))
    os.replace(tmp, update_path)


def main():
    if len(sys.argv) < 4:
        sys.exit(__doc__)
    upd_dir, new_exe, plat = sys.argv[1], sys.argv[2], sys.argv[3]

    if plat == "win":
        name = "update-win.zip"
        path = os.path.join(upd_dir, name)
        refresh_zip(path, new_exe)
    else:
        name = "update-%s.tar.gz" % plat
        path = os.path.join(upd_dir, name)
        member = EXE_IN_ZIP[plat]
        refresh_tar(path, new_exe, member)

    # 重算哈希
    h = sha256_file(path)
    size = os.path.getsize(path)
    with open(path + ".sha256", "w", encoding="utf-8", newline="\n") as f:
        f.write("%s  %s\n" % (h, name))

    # 更新 meta
    meta_path = path + ".meta.json"
    if os.path.exists(meta_path):
        with open(meta_path, encoding="utf-8") as f:
            meta = json.load(f)
        meta["generated_at"] = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        meta["update"] = {"name": name, "sha256": h, "bytes": size}
        with open(meta_path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(meta, f, ensure_ascii=False, indent=2)
            f.write("\n")

    # 更新 changes
    ch_path = path + ".changes.txt"
    if os.path.exists(ch_path):
        with open(ch_path, encoding="utf-8") as f:
            txt = f.read()
        txt = txt.replace("生成时间 ", "重新打包 ")
        with open(ch_path, "w", encoding="utf-8", newline="\n") as f:
            f.write(txt)

    print("  %-26s %8.2f MB  %s" % (name, size / 1048576.0, h[:16]))


if __name__ == "__main__":
    main()
