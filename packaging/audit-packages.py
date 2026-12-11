#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""包完整性审计：逐个校验包内的二进制、技能、知识库、配置。

检查项：
  1. 主程序架构（PE/ELF/Mach-O）与包名一致
  2. data/tools 里每个工具：架构、可执行位、是否在 autobind catalog 里
  3. skills/：每个 SKILL.md 的 frontmatter 有 name + description
  4. redteam/knowledge.db：SQLite 可打开、表结构、条目数
  5. redteam/pocs：文件数
  6. 配置与文档齐备
  7. 敏感数据扫描（私钥、token、绝对路径泄漏）

用法：
  python audit-packages.py --dir D:\\ARTEX-ergai\\发布包-0.3.54
"""
import argparse
import io
import json
import os
import re
import sqlite3
import struct
import sys
import tarfile
import tempfile
import zipfile

# ── 二进制架构识别 ──────────────────────────────────────────────
def bin_arch(head):
    if head[:2] == b"MZ":
        # PE：e_lfanew 在 0x3C
        pe = struct.unpack_from("<I", head, 0x3C)[0] if len(head) > 0x40 else 0
        # 我们只有前 512 字节，通常 PE 头在 0x80 附近
        if pe and pe + 6 <= len(head):
            machine = struct.unpack_from("<H", head, pe + 4)[0]
            return {0x8664: "x86_64", 0xAA64: "arm64", 0x14C: "x86"}.get(machine, "pe?")
        return "pe?"
    if head[:4] == b"\x7fELF":
        m = struct.unpack_from("<H", head, 18)[0]
        return {0x3E: "x86_64", 0xB7: "arm64"}.get(m, "elf?")
    if head[:4] in (b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe"):
        c = struct.unpack_from("<I", head, 4)[0]
        return {16777228: "arm64", 16777223: "x86_64"}.get(c, "macho?")
    if head[:2] == b"#!":
        return "script"
    return "?"


def is_exec(head):
    return head[:4] in (b"\x7fELF", b"\xcf\xfa\xed\xfe", b"\xce\xfa\xed\xfe") or head[:2] == b"MZ"


# ── 技能 frontmatter ───────────────────────────────────────────
def skill_meta(text):
    """从 SKILL.md 头部的 --- 块里取 name / description。"""
    if not text.startswith("---"):
        # 允许 BOM
        text = text.lstrip("\ufeff")
    if not text.startswith("---"):
        return None, None
    end = text.find("\n---", 3)
    if end < 0:
        return None, None
    fm = text[3:end]
    name = desc = None
    for line in fm.splitlines():
        line = line.strip()
        # 注意：必须是顶层 key，形态 "name:" 而不是 "## name:"
        if line.startswith("name:"):
            name = line[5:].strip().strip("\"'")
        elif line.startswith("description:"):
            desc = line[12:].strip().strip("\"'")
    return name, desc


# ── 主流程 ─────────────────────────────────────────────────────
def open_pkg(path):
    """返回 (文件读取回调, 名字列表, 是否是 zip)。"""
    if path.endswith(".zip"):
        z = zipfile.ZipFile(path)
        names = z.namelist()
        return (lambda n: z.read(n)), names, True, z
    t = tarfile.open(path, "r:gz", encoding="utf-8", errors="surrogateescape")
    members = {m.name: m for m in t.getmembers()}
    names = list(members.keys())

    def reader(n):
        f = t.extractfile(members[n])
        return f.read() if f else b""

    return reader, names, False, t


def audit(path, catalog):
    print("\n" + "=" * 70)
    print("  " + os.path.basename(path))
    print("=" * 70)
    read, names, is_zip, handle = open_pkg(path)
    # tar 的目录条目名字不带尾斜杠，靠 isdir 判断；zip 靠尾斜杠。
    if is_zip:
        dirs = {n for n in names if n.endswith("/")}
    else:
        dirs = {m.name for m in handle.getmembers() if m.isdir()}

    # 顶层名（去掉第一层目录）
    tops = set()
    rel = {}
    for n in names:
        parts = n.split("/")
        if len(parts) >= 2:
            rel[n] = "/".join(parts[1:])
            if parts[1]:
                tops.add(parts[1])

    problems = []

    # ── 1. 主程序 ────────────────────────────────────────────
    prog = None
    for cand in ("app/artex.exe", "artex", "artex-arm64", "artex-amd64"):
        for n in names:
            if rel.get(n) == cand:
                prog = n
                break
        if prog:
            break
    if not prog:
        problems.append("找不到主程序")
        print("  [x] 主程序：缺失")
    else:
        head = read(prog)[:512]
        a = bin_arch(head)
        size = None
        print("  [+] 主程序 %-14s 架构=%s" % (rel[prog], a))
        # 架构与包名比对
        low = os.path.basename(path).lower()
        want = None
        if "arm64" in low:
            want = "arm64"
        elif "amd64" in low or "x86_64" in low or "x64" in low:
            want = "x86_64"
        if want and a != want:
            problems.append("主程序架构 %s != 包名期望 %s" % (a, want))
            print("       [x] 与包名不符（期望 %s）" % want)

    # ── 2. data/tools ────────────────────────────────────────
    tool_dir = "app/data/tools" if any(rel.get(n, "").startswith("app/data/tools/") for n in names) else "data/tools"
    direct = []
    for n in names:
        r = rel.get(n, "")
        if not r.startswith(tool_dir + "/"):
            continue
        rest = r[len(tool_dir) + 1:]
        if "/" in rest or not rest:
            continue
        if n.endswith("/"):
            continue
        direct.append((rest, n))
    print("\n  [+] %s：%d 个" % (tool_dir, len(direct)))
    low = os.path.basename(path).lower()
    want = "arm64" if "arm64" in low else ("x86_64" if ("amd64" in low or "x86_64" in low or "x64" in low) else None)
    for name, n in sorted(direct):
        head = read(n)[:512]
        a = bin_arch(head)
        flag = ""
        if want and a not in ("script", "?") and a != want:
            flag = "  [x] 架构不符（期望 %s）" % want
            problems.append("工具 %s 架构 %s != %s" % (name, a, want))
        elif a == "?":
            flag = "  [?] 认不出格式"
        # autobind 的 catalog 用逻辑名（nuclei），Windows 上是 nuclei.exe，
        # 启动时按平台补后缀。所以比对前先把 .exe / .cmd 去掉。
        logical = name
        for suf in (".exe", ".cmd", ".bat", ".py"):
            if logical.lower().endswith(suf):
                logical = logical[: -len(suf)]
        # catalog 的 key 与文件名不一定相同（key=ligolo，文件=ligolo-agent），
        # 所以还要用 rel（catalog 第二条）比一次。
        in_cat = logical in catalog
        cat = "catalog✓" if in_cat else ("catalog—" if logical == "wordlists" else "catalog✗")
        print("       %-14s %-8s %s%s" % (name, a, cat, flag))

    # wordlists
    wl = [n for n in names if rel.get(n, "").startswith(tool_dir + "/wordlists/") and n not in dirs]
    if wl:
        print("       wordlists/ %d 个文件" % len(wl))

    # ── 3. skills ───────────────────────────────────────────
    skill_root = "app/skills" if any(rel.get(n, "").startswith("app/skills/") for n in names) else "skills"
    sk_files = [n for n in names if re.match(r"^%s/[^/]+/SKILL\.md$" % re.escape(skill_root), rel.get(n, ""))]
    print("\n  [+] %s：%d 个技能" % (skill_root, len(sk_files)))
    bad_meta = []
    for n in sk_files:
        txt = read(n).decode("utf-8", "replace")
        nm, ds = skill_meta(txt)
        if not nm or not ds:
            bad_meta.append((rel[n], nm, bool(ds)))
    if bad_meta:
        for r, nm, has_ds in bad_meta[:8]:
            print("       [x] %s  name=%s description=%s" % (r, nm, has_ds))
        problems.append("%d 个技能 frontmatter 不完整" % len(bad_meta))
    else:
        print("       全部 frontmatter 合法 ✓")

    # ── 4. knowledge.db ─────────────────────────────────────
    kb = next((n for n in names if rel.get(n, "") == "redteam/knowledge.db"), None)
    if kb:
        data = read(kb)
        tmp = tempfile.NamedTemporaryFile(suffix=".db", delete=False)
        tmp.write(data)
        tmp.close()
        try:
            con = sqlite3.connect(tmp.name)
            cur = con.cursor()
            tables = [r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='table'")]
            counts = {}
            for t in tables:
                try:
                    counts[t] = cur.execute("SELECT count(*) FROM %s" % t).fetchone()[0]
                except Exception:
                    counts[t] = -1
            con.close()
            print("\n  [+] redteam/knowledge.db  %.1f MB  表: %s" % (len(data) / 1048576, ", ".join(tables)))
            for t, c in counts.items():
                print("       %-18s %d 条" % (t, c))
            if not tables:
                problems.append("knowledge.db 没有表")
        except Exception as e:
            problems.append("knowledge.db 打不开: %s" % e)
            print("\n  [x] redteam/knowledge.db 打不开: %s" % e)
        finally:
            os.unlink(tmp.name)
    else:
        problems.append("缺 knowledge.db")
        print("\n  [x] redteam/knowledge.db 缺失")

    # pocs
    pocs = [n for n in names if rel.get(n, "").startswith("redteam/pocs/") and n not in dirs]
    print("  [+] redteam/pocs：%d 个文件" % len(pocs))

    # ── 5. 配置与文档 ───────────────────────────────────────
    expect_dirs = ["data", "redteam", "skills"] if not is_zip else ["app", "pg", "pgdata-empty", "redteam"]
    expect_files = ["ARTEX新版更新日志.md"]
    if is_zip:
        expect_files += ["部署说明.txt", "start.bat", "stop.bat", "重置密码.bat", "scripts/reset-password.ps1", "app/config.json"]
    else:
        expect_files += ["start.sh", "start-artex.sh", "install-deps.sh", "reset-password.sh", "config.example.json"]
    print("\n  [+] 必备项：")
    for d in expect_dirs:
        ok = d in tops
        print("       %s %s/" % ("✓" if ok else "✗", d))
        if not ok:
            problems.append("缺目录 " + d)
    relpaths = set(rel.values())
    for f in expect_files:
        ok = f in relpaths or f in tops
        print("       %s %s" % ("✓" if ok else "✗", f))
        if not ok:
            problems.append("缺文件 " + f)

    # ── 6. 敏感数据 ─────────────────────────────────────────
    print("\n  [+] 敏感数据扫描：")
    sens = []
    # 例外：nuclei-templates/helpers/payloads/ 下的是 nuclei 官方模板自带的
    # PoC 材料（如 cve-2023-34039 的 Vnera 默认密钥），是检测用的公开数据，
    # 不是本项目的私钥。它们必须随模板一起发，否则那个模板就跑不了。
    NUCLEI_PAYLOAD_MARK = "nuclei-templates/helpers/payloads/"
    for n in names:
        r = rel.get(n, "")
        base = os.path.basename(r)
        if NUCLEI_PAYLOAD_MARK in r:
            continue
        if re.match(r"^(id_rsa|id_dsa|id_ecdsa|id_ed25519|rt-tunnel-key)", base) or \
           r.endswith((".pfx", ".p12")) or "/toolkit/vps/" in r or "/toolkit/runs/" in r:
            sens.append(r)
    if sens:
        for s in sens[:10]:
            print("       [x] " + s)
        problems.append("%d 个敏感文件" % len(sens))
    else:
        print("       无私钥 / 运行痕迹 / VPS 凭据 ✓")

    # 检查 config.json 里有无残留 API key
    cfg = next((n for n in names if rel.get(n, "") in ("app/config.json", "config.json")), None)
    if cfg:
        try:
            c = json.loads(read(cfg).decode("utf-8-sig", "replace"))
            keys = []
            def walk(o, p=""):
                if isinstance(o, dict):
                    for k, v in o.items():
                        if "key" in k.lower() or "token" in k.lower() or "secret" in k.lower():
                            keys.append((p + "." + k, bool(v)))
                        walk(v, p + "." + k)
            walk(c)
            leak = [k for k, has in keys if has]
            print("       config.json 里的凭据字段: %s" % (", ".join("%s=%s" % (k, "空" if not h else "有值") for k, h in keys) or "无"))
            if leak:
                problems.append("config.json 含非空凭据: %s" % leak)
        except Exception as e:
            print("       config.json 解析失败: %s" % e)

    try:
        handle.close()
    except Exception:
        pass

    # ── 结论 ────────────────────────────────────────────────
    print("\n  ── 结论 ──")
    if problems:
        print("  [x] %d 个问题：" % len(problems))
        for p in problems:
            print("      · " + p)
    else:
        print("  [ok] 全部检查项通过")
    return problems


def load_catalog(repo):
    """从 server/autobind.go 里取工具逻辑名列表。"""
    p = os.path.join(repo, "server", "autobind.go")
    if not os.path.isfile(p):
        return set()
    s = io.open(p, encoding="utf-8", errors="replace").read()
    keys = set(re.findall(r'\{"([a-z0-9_]+)"\s*,', s))
    # catalog 条目的第二个字段是包内相对路径（key 可以叫 ligolo，文件叫 ligolo-agent）。
    # 只比 key 会把 ligolo-agent 判成「不在 catalog」，误报。
    rels = set()
    for m in re.finditer(r'\{"([a-z0-9_]+)"\s*,\s*`([^`]+)`', s):
        base = m.group(2).replace("\\", "/").rsplit("/", 1)[-1]
        rels.add(base.lower())
    return keys | rels


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", required=True)
    ap.add_argument("--repo", default=r"D:\ARTEX")
    args = ap.parse_args()

    catalog = load_catalog(args.repo)
    print("autobind catalog：%d 个工具  (%s)" % (len(catalog), ", ".join(sorted(catalog))))

    pkgs = sorted(os.path.join(args.dir, f) for f in os.listdir(args.dir)
                  if f.endswith((".zip", ".tar.gz")))
    if not pkgs:
        sys.exit("目录里没有包")

    allp = {}
    for p in pkgs:
        allp[os.path.basename(p)] = audit(p, catalog)

    print("\n" + "=" * 70)
    print("  汇总")
    print("=" * 70)
    total = 0
    for k, v in allp.items():
        total += len(v)
        print("  %-42s %s" % (k, "✓ 通过" if not v else "✗ %d 个问题" % len(v)))
    print("\n  合计 %d 个问题" % total)


if __name__ == "__main__":
    main()
