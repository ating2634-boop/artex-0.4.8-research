#!/usr/bin/env python3
"""生成增量更新包：对比两个便携包，只把变化的文件打出来。

用法：
  # zip vs zip（Windows 包）
  python make_update.py --base 旧.zip --new 新.zip --out update-win.zip

  # tar vs tar（Linux/mac 包）
  python make_update.py --base 旧.tar.gz --new 新.tar.gz --out update-linux.tar.gz

  # 也可以跨格式（按包内相对路径对比）
  python make_update.py --base 旧.zip --new 新.tar.gz --out update.zip

产物：
  <out>                       只含新增/修改文件的包，解压覆盖到包根即可
  <out>.changes.txt           变更清单（人看）
  <out>.deleted.txt           基线里有、新版没有的相对路径（需删除）
  <out>.sha256                更新包自身的校验值
  <out>.meta.json             基线/新版的包名与 sha256、计数、时间（供应用端校验底包）

规则：
  · pgdata / ARTEX\\config.json / jwt.key 永远不进更新包（那是用户数据）
  · 顶层目录名不同（ARTEX-Friend / ARTEX-linux-amd64）会自动按新包归一

—— 2026-10-26 性能重写 ——
旧的实现里 content_hash() / extract() 每次都重新打开并从头上扫一遍整个 tar.gz：
一次更新只要改了 N 个文件，就要扫 2N 遍全包（改 50 个文件 ≈ 100 遍 × 680 MB ≈ 二三十分钟）。
现在改成「基线扫一遍建 (size, sha256) 索引 → 新版扫一遍边读边比边写」，
总耗时固定为两遍（实测 680 MB 包 18 秒），与变化文件数无关。
zip 更快：基线只读中央目录里的 CRC，不碰内容。

同时修了两个正确性坑：
  · tar 里中文名是 GBK 字节，读写都要 surrogateescape，否则抛 UnicodeDecodeError
  · 顶层目录名不同时（ARTEX-Friend / ARTEX-linux-amd64）按新包归一
"""
import argparse
import hashlib
import io
import json
import os
import sys
import tarfile
import time
import zipfile

# 用户数据，永不进更新包
SKIP_BASENAMES = {"config.json", "jwt.key", "postmaster.pid", "PID", "scheduler_state.json"}
SKIP_PREFIXES = (
    # pgdata-empty 是"首次解压自动改名成 pgdata"的模板库。每打一次包 initdb 都会
    # 重生成，内容必然不同（pg_control 里有时间戳），算进增量包纯属噪音。
    "pgdata/", "pgdata-empty/", "data/pgdata/", "data/tmp/", "_backup_", ".env", "data/jwt.key",
    # ── 第三方语料，不随包分发（版权归原作者）──────────────────────────────
    # 与 pack-share.ps1 第 1 步、第 5 步的排除清单必须保持一致：
    #   · 只在本机使用，打进包里等于替别人分发已下架的知识库
    #   · 这些同时加在 skipped() 里，所以 deleted 判定也不会记它们 ——
    #     否则基线有、新版无会被写进 .deleted.txt，消费端更新时反而删掉本地语料
    "redteam/kb-tgsec/",          # 外部攻击面文档库（205 MB，署名 @TGSEC社区）
    "skills/kbc-",                # 15 个 kbc-* 技能
    "skills/tgsec-kb/",           # 知识库路由与检索
    "skills/tgsec-offensive/",    # 手法分册 / 脚本 / payload 工具台
    "skills/kb-finding-merge/",   # 案件合并收尾
)

CHUNK = 1 << 20
TAR_KW = dict(encoding="utf-8", errors="surrogateescape")


# ---------- 读包：一遍建立索引 ----------

def index_tar(path):
    """{rel: (size, sha256)}，一次顺序扫完。"""
    idx = {}
    with tarfile.open(path, "r|gz", **TAR_KW) as tf:
        for m in tf:
            if not m.isfile():
                continue
            h = hashlib.sha256()
            f = tf.extractfile(m)
            while True:
                b = f.read(CHUNK)
                if not b:
                    break
                h.update(b)
            idx[m.name] = (m.size, h.hexdigest())
    return idx


def index_zip(path):
    """{rel: (size, crc32)}，只读中央目录，秒级。"""
    idx = {}
    with zipfile.ZipFile(path) as zf:
        for i in zf.infolist():
            if i.is_dir():
                continue
            idx[i.filename] = (i.file_size, "%08x" % i.CRC)
    return idx


def index_pack(path):
    if path.lower().endswith(".zip"):
        return index_zip(path)
    return index_tar(path)


def top_of(idx):
    from collections import Counter
    c = Counter(n.split("/")[0] for n in idx)
    return c.most_common(1)[0][0] if c else ""


def rebase(name, src_top, dst_top):
    if src_top and name.startswith(src_top + "/"):
        name = name[len(src_top):]
    return dst_top + name


def strip_top_of(name, top):
    """去掉 name 的顶层目录前缀。top 为空则原样返回。

    结果不带前导斜杠 —— 拼到包根时才对（'/app/x' 会变成盘根下的 app/x）。
    """
    if not top:
        return name
    pfx = top + "/"
    if name.startswith(pfx):
        return name[len(pfx):]
    return name


def skipped(rel):
    """rel 一律是"包内相对路径"（已去掉顶层目录），不要再剥第一段。

    早先这里会 split("/",1)[1] 去掉一层，那是为"带顶层目录的原始名"准备的；
    改成 strip-top 之后传进来的已经是 app/artex.exe 这种形式，再剥就把
    "pgdata-empty/global/x" 剥成 "global/x"，排除规则永远匹配不上。
    """
    if os.path.basename(rel) in SKIP_BASENAMES:
        return True
    return any(rel.startswith(p) for p in SKIP_PREFIXES)


def pretty_name(raw, kind):
    """把"机器用的原名"翻成"人看/用于删文件的中文名"。

    包里的中文名是 GBK 字节：
      · zip 读出来是 cp437 误解码的 str
      · tar 读出来是 UTF-8+surrogateescape 的结果
    清单（.changes.txt / .deleted.txt）必须是**正确中文**，否则：
      · 人看不懂
      · apply-update.ps1 按行删文件时 Test-Path 永远匹配不上
    注意：包内写入仍用原名，保证字节与原包一致；只有清单用 pretty。
    """
    try:
        if kind == "zip":
            return raw.encode("cp437").decode("gbk")
        return raw.encode("utf-8", "surrogateescape").decode("gbk")
    except Exception:
        return raw


# ---------- 流式写增量 ----------

def _emit(zout, tout, is_zip, rel, data, date_time=None, m=None):
    if is_zip:
        zi = zipfile.ZipInfo(rel, date_time=date_time or (2026, 1, 1, 0, 0, 0))
        zi.compress_type = zipfile.ZIP_DEFLATED
        zi.external_attr = (0o755 if rel.endswith((".sh", "/artex", ".bat")) else 0o644) << 16
        zout.writestr(zi, data)
    else:
        ti = tarfile.TarInfo(rel)
        ti.size = len(data)
        ti.mtime = m.mtime if m is not None else 0
        ti.mode = m.mode if m is not None else (0o755 if rel.endswith(".sh") else 0o644)
        ti.uname, ti.gname = (m.uname, m.gname) if m is not None else ("", "")
        tout.addfile(ti, io.BytesIO(data))
    return len(data)


def _file_sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for b in iter(lambda: f.read(CHUNK), b""):
            h.update(b)
    return h.hexdigest()


def run(base, new, out, strip_top=True):
    t0 = time.time()
    print(f"[1/3] 索引基线 {os.path.basename(base)} …")
    b_idx = index_pack(base)
    b_top = top_of(b_idx)
    print(f"      {len(b_idx)} 个文件，顶层 {b_top}  （{time.time()-t0:.0f}s）")

    print(f"[2/3] 索引新版 {os.path.basename(new)} …")
    n_idx = index_pack(new)
    n_top = top_of(n_idx)
    print(f"      {len(n_idx)} 个文件，顶层 {n_top}  （{time.time()-t0:.0f}s）")

    # 归一到「不带顶层目录」：更新包里的路径相对包根。
    # 这样 apply 脚本把 entry 直接拼到包根就对了，不管用户把包解压成什么名字。
    # 原先归一到「新包顶层名」会让 app/artex.exe 变成 <新包名>/app/artex.exe，
    # 覆盖时凭空多建一个目录，旧 exe 根本没被替换。
    # 比较用的 key 一律"去顶层"；读文件和写包时另用原始名。
    # 基线已经全是旧包顶层 → 统一去掉；新版同理。
    b_rel = "" if strip_top else b_top     # 基线 key 归到这
    n_rel = "" if strip_top else n_top
    base_map = {strip_top_of(k, b_top) if strip_top else k: v for k, v in b_idx.items()}

    added, modified, deleted, same = [], [], [], []
    for rel, (size, sig) in n_idx.items():
        key = strip_top_of(rel, n_top) if strip_top else rel
        if skipped(key):
            continue
        old = base_map.get(key)
        if old is None:
            added.append(rel)          # 存原始名，后面要按它读文件
        elif old[0] != size or old[1] != sig:
            modified.append(rel)
        else:
            same.append(rel)
    n_keys = {(strip_top_of(k, n_top) if strip_top else k): k for k in n_idx}
    for key in base_map:
        if key not in n_keys and not skipped(key):
            deleted.append(key)        # 删的是"包内相对路径"，用去顶层的形式

    print(f"      新增 {len(added)} / 修改 {len(modified)} / 未变 {len(same)} / 删除 {len(deleted)}")

    # 一遍扫描新版，命中目标就写出
    targets = sorted(set(added) | set(modified))
    want = set(targets)
    total = 0
    out_zip = out.lower().endswith(".zip")
    zout = tout = None
    # 输出目录可能还不存在（make_all_updates 传 <base>/_updates/<日期>/），
    # 不建就会在打开输出文件时 FileNotFoundError。
    _outdir = os.path.dirname(os.path.abspath(out))
    if _outdir:
        os.makedirs(_outdir, exist_ok=True)
    if out_zip:
        zout = zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED, allowZip64=True, compresslevel=6)
    else:
        tout = tarfile.open(out, "w:gz", compresslevel=6, **TAR_KW)
    try:
        if new.lower().endswith(".zip"):
            with zipfile.ZipFile(new) as zf:
                for rel in targets:
                    data = zf.read(rel)
                    arc = strip_top_of(rel, n_top) if strip_top else rel
                    total += _emit(zout, tout, out_zip, arc, data, zf.getinfo(rel).date_time)
        else:
            with tarfile.open(new, "r|gz", **TAR_KW) as tf:
                for m in tf:
                    if not m.isfile() or m.name not in want:
                        continue
                    data = tf.extractfile(m).read()
                    arc = strip_top_of(m.name, n_top) if strip_top else m.name
                    total += _emit(zout, tout, out_zip, arc, data, None, m)
                    want.discard(m.name)
                    if not want:
                        break
    finally:
        if out_zip:
            zout.close()
        else:
            tout.close()

    # 清单（用正确中文名，见 pretty_name）
    stamp = time.strftime("%Y-%m-%d %H:%M:%S")
    kind_of = "zip" if new.lower().endswith(".zip") else "tar"
    def shown(r):
        return pretty_name(strip_top_of(r, n_top) if strip_top else r, kind_of)

    p_added = [shown(r) for r in added]
    p_mod = [shown(r) for r in modified]
    p_del = [pretty_name(r, kind_of) for r in sorted(deleted)]
    lines = [f"增量更新包 {os.path.basename(out)}",
             f"生成时间 {stamp}",
             f"基线 {os.path.basename(base)}（{len(b_idx)} 文件）",
             f"新版 {os.path.basename(new)}（{len(n_idx)} 文件）",
             f"新增 {len(added)} / 修改 {len(modified)} / 删除 {len(deleted)}",
             "", "== 新增 =="] + p_added + ["", "== 修改 =="] + p_mod
    open(out + ".changes.txt", "w", encoding="utf-8").write("\n".join(lines) + "\n")
    open(out + ".deleted.txt", "w", encoding="utf-8").write("\n".join(p_del) + "\n")

    h = hashlib.sha256()
    with open(out, "rb") as f:
        for b in iter(lambda: f.read(CHUNK), b""):
            h.update(b)
    open(out + ".sha256", "w", encoding="utf-8").write(f"{h.hexdigest()}  {os.path.basename(out)}\n")

    meta = {
        "generated_at": stamp,
        "base": {"name": os.path.basename(base), "sha256": _file_sha(base), "files": len(b_idx), "top": b_top},
        "new": {"name": os.path.basename(new), "sha256": _file_sha(new), "files": len(n_idx), "top": n_top},
        "update": {"name": os.path.basename(out), "sha256": h.hexdigest(), "bytes": os.path.getsize(out)},
        "counts": {"added": len(added), "modified": len(modified), "deleted": len(deleted), "same": len(same)},
    }
    json.dump(meta, open(out + ".meta.json", "w", encoding="utf-8"), ensure_ascii=False, indent=2)

    print(f"[3/3] 完成  更新包 {os.path.getsize(out)/1048576:.2f} MB（原始 {total/1048576:.1f} MB）")
    print(f"      sha256 {h.hexdigest()}")
    print(f"      总耗时 {time.time()-t0:.0f}s")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True)
    ap.add_argument("--new", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--no-strip-top", action="store_true",
                    help="更新包内保留顶层目录名（默认去掉；去掉后才能直接覆盖到包根）")
    a = ap.parse_args()
    for p in (a.base, a.new):
        if not os.path.exists(p):
            print("找不到文件:", p)
            return 1
    run(a.base, a.new, a.out, strip_top=not a.no_strip_top)
    return 0


if __name__ == "__main__":
    sys.exit(main())
