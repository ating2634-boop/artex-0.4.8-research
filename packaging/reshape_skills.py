"""把便携包里扁平的 skills/<name>.md 改造成 skills/<name>/SKILL.md（目录式）。

面板读文件走 skillDir/<name>/<file>，扁平技能必然 404；agent 的 skill.LoadDir
只扫一层目录下的 SKILL.md，扁平技能也加载不到。包里同步改造后新装用户不再踩。

用法:
  python reshape_skills.py <包路径> <输出路径>
支持 .zip 与 .tar.gz。
"""
import os, sys, tarfile, zipfile, hashlib

MARK = "skills/"


def reshape(rel):
    """只在「包根/skills/<name>.md」与「包根/ARTEX/skills/<name>.md」两处生效。

    必须精确限定层级：patches/ 里的历史备份（.../pkg/skills/*.md、
    .../backup-package-*/skills/*.md）是审计快照，改了会破坏历史证据。
    """
    parts = rel.split("/")
    if len(parts) == 3 and parts[1] == "skills":
        prefix, rest = parts[0] + "/skills/", parts[2]
    elif len(parts) == 4 and parts[1] == "ARTEX" and parts[2] == "skills":
        prefix, rest = parts[0] + "/ARTEX/skills/", parts[3]
    else:
        return None
    if not rest.endswith(".md"):
        return None
    return f"{prefix}{rest[:-3]}/SKILL.md"


def do_zip(src, dst):
    moved, total = 0, 0
    with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED, allowZip64=True, compresslevel=6) as zout:
        for info in zin.infolist():
            total += 1
            if info.is_dir():
                continue
            new = reshape(info.filename)
            if new:
                data = zin.read(info)
                zi = zipfile.ZipInfo(new, date_time=info.date_time)
                zi.external_attr = info.external_attr
                zi.compress_type = info.compress_type
                zout.writestr(zi, data)
                moved += 1
            else:
                zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
                zi.external_attr = info.external_attr
                zi.compress_type = info.compress_type
                zout.writestr(zi, zin.read(info))
    return moved, total


def do_tar(src, dst):
    import io
    moved, total = 0, 0
    with tarfile.open(src, "r|gz") as tin, tarfile.open(dst, "w|gz", compresslevel=6) as tout:
        for m in tin:
            total += 1
            new = reshape(m.name) if m.isfile() else None
            if new:
                data = tin.extractfile(m).read()
                ti = tarfile.TarInfo(new)
                ti.size = len(data)
                ti.mode = m.mode or 0o644
                ti.mtime = m.mtime
                tout.addfile(ti, io.BytesIO(data))
                moved += 1
            else:
                if m.isfile() and not m.issparse():
                    tout.addfile(m, tin.extractfile(m))
                else:
                    tout.addfile(m)
    return moved, total


def main():
    src, dst = sys.argv[1], sys.argv[2]
    if src.lower().endswith(".zip"):
        moved, total = do_zip(src, dst)
    else:
        moved, total = do_tar(src, dst)
    h = hashlib.sha256()
    with open(dst, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    print(f"{os.path.basename(dst)}: 成员 {total}，改造 {moved} 个技能，{os.path.getsize(dst)} B, sha256 {h.hexdigest()}")


if __name__ == "__main__":
    main()
