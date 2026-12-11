"""修复便携包成员名编码 + 替换模板文件后重新打包。

用法:
  python repack.py zip  SRC DST [--replace 包内路径=本地文件 ...]
  python repack.py tar  SRC DST [--replace 包内路径=本地文件 ...] [--reprefix OLD=NEW]
"""
import argparse, hashlib, io, json, os, sys, tarfile, zipfile


def fix_zip_name(n: str) -> str:
    """zip 里中文名被写成 GBK 字节却打了 UTF-8 标志；还原成真正的 UTF-8。"""
    try:
        raw = n.encode("cp437")
    except UnicodeEncodeError:
        return n
    try:
        return raw.decode("gbk")
    except UnicodeDecodeError:
        return n


def sha(b):
    return hashlib.sha256(b).hexdigest()


def do_zip(src, dst, replaces, drops=(), adds=None):
    stats = {"renamed": 0, "replaced": [], "dropped": [], "added": [], "members": 0}
    dropset = set(drops)
    adds = adds or {}
    with zipfile.ZipFile(src) as zin:
        with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED, allowZip64=True, compresslevel=6) as zout:
            for name, path in adds.items():
                data = open(path, "rb").read()
                zi = zipfile.ZipInfo(name, date_time=(2026, 10, 25, 18, 50, 0))
                zi.compress_type = zipfile.ZIP_DEFLATED
                zi.external_attr = 0o644 << 16
                zout.writestr(zi, data)
                stats["added"].append({"path": name, "size": len(data)})
            for info in zin.infolist():
                name = fix_zip_name(info.filename)
                if name in dropset or name.rstrip("/") in dropset:
                    stats["dropped"].append(name)
                    continue
                if name in adds:
                    continue
                if name != info.filename:
                    stats["renamed"] += 1
                if info.is_dir():
                    zout.writestr(zipfile.ZipInfo(name + "/", info.date_time), b"", compress_type=zipfile.ZIP_STORED)
                    continue
                data = None
                if name in replaces:
                    data = open(replaces[name], "rb").read()
                    stats["replaced"].append({"path": name, "size": len(data), "sha256": sha(data)})
                else:
                    data = zin.read(info)
                zi = zipfile.ZipInfo(name, date_time=info.date_time)
                zi.external_attr = info.external_attr
                zi.compress_type = info.compress_type
                zout.writestr(zi, data)
                stats["members"] += 1
    return stats


def _exec_mode(name, mode):
    """给 Linux/macOS 包补上可执行位。

    在 Windows 上打的包，tar 里所有成员都是 0o666（Windows 没有 unix 权限位），
    Linux 用户解压后 ./artex / ./start.sh 都跑不了，得手工 chmod +x。
    这里按名字修：artex、*.sh、toolkit 下的无扩展名可执行文件 → 0755。
    """
    base = name.rsplit("/", 1)[-1]
    if base == "artex" or base.endswith(".sh"):
        return 0o755
    if "/toolkit/" in name and not name.endswith("/") and "." not in base:
        return 0o755  # toolkit 里无扩展名的大多是 ELF 工具；误给可执行位无害
    return mode


def do_tar(src, dst, replaces, reprefix, drops=(), adds=None):
    stats = {"members": 0, "replaced": [], "reprefixed": 0, "dropped": [], "added": []}
    dropset = set(drops)
    adds = adds or {}
    with tarfile.open(src, "r|gz") as tin, tarfile.open(dst, "w|gz", compresslevel=6) as tout:
        for name, path in adds.items():
            ti = tarfile.TarInfo(name)
            data = open(path, "rb").read()
            ti.size = len(data)
            ti.mode = 0o644
            ti.mtime = 1793333400
            tout.addfile(ti, io.BytesIO(data))
            stats["added"].append({"path": name, "size": len(data)})
        for m in tin:
            name = m.name
            if name in dropset or name.rstrip("/") in dropset:
                stats["dropped"].append(name)
                continue
            if name in adds:
                continue
            if reprefix:
                old, new = reprefix
                if name == old or name.startswith(old + "/"):
                    name = new + name[len(old):]
                    stats["reprefixed"] += 1
            m.name = name
            m.mode = _exec_mode(name, m.mode)
            if m.pax_headers and "path" in m.pax_headers:
                # pax 扩展头里的 path 会覆盖 m.name，必须同步，否则改名不生效
                m.pax_headers["path"] = name
            if "linkpath" in (m.pax_headers or {}):
                pass
            data = None
            if not m.issparse() and m.isfile() and name in replaces:
                data = open(replaces[name], "rb").read()
                m.size = len(data)
                stats["replaced"].append({"path": name, "size": len(data), "sha256": sha(data)})
            elif m.isfile() and not m.issparse():
                data = tin.extractfile(m)
            if isinstance(data, (bytes, bytearray)):
                data = io.BytesIO(data)
            tout.addfile(m, data)
            stats["members"] += 1
    return stats


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("kind", choices=["zip", "tar"])
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--replace", nargs="*", default=[])
    ap.add_argument("--drop", nargs="*", default=[])
    ap.add_argument("--add", nargs="*", default=[])
    ap.add_argument("--reprefix", default=None)
    a = ap.parse_args()

    replaces = {}
    for spec in a.replace:
        pkg, local = spec.split("=", 1)
        replaces[pkg] = local
    reprefix = tuple(a.reprefix.split("=", 1)) if a.reprefix else None
    adds = {}
    for spec in a.add:
        pkg, local = spec.split("=", 1)
        adds[pkg] = local

    if a.kind == "zip":
        st = do_zip(a.src, a.dst, replaces, a.drop, adds)
    else:
        st = do_tar(a.src, a.dst, replaces, reprefix, a.drop, adds)
    st["src"] = os.path.basename(a.src)
    st["dst"] = os.path.basename(a.dst)
    st["dst_size"] = os.path.getsize(a.dst)
    print(json.dumps(st, ensure_ascii=False))
    with open(a.dst + ".stats.json", "w", encoding="utf-8") as f:
        json.dump(st, f, ensure_ascii=False, indent=2)


if __name__ == "__main__":
    main()
