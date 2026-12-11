#!/usr/bin/env python3
"""组装 ARTEX macOS 发布包。

支持三种输出：
    --arch universal   带 arm64 + amd64 两份，运行时自动选（体积大，一个包通吃）
    --arch arm64       只带 arm64（Apple Silicon 专用，体积小）
    --arch amd64       只带 amd64（Intel Mac 专用）

只做文件组装 —— 不改代码、不编译。二进制由外部传入（已交叉编译好的
darwin/arm64 与 darwin/amd64）。

设计取舍（与 Windows 包不同）：
  * 不带 PostgreSQL 二进制。macOS 上没有官方「便携版」，能用的都是
    Homebrew / Postgres.app / EDB 安装器，任何一个都比包内自带更可靠。
    所以买家跑一次 install-deps.sh，用 brew 装 PG16 并在包内 initdb。
  * 不带 redteam/toolkit。里面是 Windows 的 exe 扫描器，macOS 跑不了，
    占了 1 GB 只会让下载变慢。nmap 等由 install-deps.sh 用 brew 装。
  * 不带 kb-tgsec / engagements / runs。前一个是另一份语料库（205 MB，
    且它的 routing.json 指向的目录本来就不存在），后两个是开发机上的
    历史任务记录，不该出厂。

用法：
    python pack-mac.py --arch universal --arm64 ./artex-darwin-arm64 \\
                       --amd64 ./artex-darwin-amd64 --out ./ARTEX-0.3.46-macOS-universal
"""

import argparse
import io
import json
import os
import sys as _sys

_sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "packaging"))
from freshness import check_binary, check_webui
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))

SKILL_EXCLUDE_PREFIX = ("kbc-",)
SKILL_EXCLUDE_EXACT = {"tgsec-kb", "tgsec-offensive", "kb-finding-merge"}

ARCH_LABEL = {
    "universal": "universal",
    "arm64": "arm64",
    "amd64": "x86_64",
}

def export_deploy_defaults(out, artex_root):
    """把本机"部署者配置"导出到包内 data/deploy-defaults.json。

    没有这个文件，买家装完就是 schema 默认：破甲没了、拦截规则是初始的、
    agent 提示词是老版本 —— 而 Windows 包一直带了这份（pack-share.ps1 5.5 步），
    mac/Linux 漏了，等于两个平台的交付质量不一致。
    首次启动由 server/seeddefaults.go 导入一次。
    """
    sql = os.path.join(ROOT, "packaging", "export-deploy-config.sql")
    if not os.path.exists(sql):
        return False
    try:
        cfg = json.load(io.open(os.path.join(artex_root, "config.json"), encoding="utf-8-sig"))
        pw = cfg["database"]["password"]
        port = cfg["database"].get("port", 15433)
    except Exception as e:
        print("   ! 读不到 config.json，跳过部署者配置导出: %s" % e)
        return False

    env = dict(os.environ, PGPASSWORD=pw, PGCLIENTENCODING="UTF8")
    psql = os.path.join(artex_root, "pgsql", "bin", "psql.exe")
    if not os.path.exists(psql):
        psql = "psql"
    try:
        p = subprocess.run(
            [psql, "-h", "127.0.0.1", "-p", str(port), "-U", "postgres", "-d", "artex",
             "-t", "-A", "-q", "-f", sql],
            capture_output=True, text=True, encoding="utf-8", errors="replace", env=env, timeout=120)
    except Exception as e:
        print("   ! 导出部署者配置失败（库没起？）: %s" % e)
        return False
    body = (p.stdout or "").strip()
    if p.returncode != 0 or not body.startswith("{"):
        print("   ! 导出部署者配置失败（库里没数据？），包里不带，买家是默认配置")
        return False

    dst = os.path.join(out, "data", "deploy-defaults.json")
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    # 绝对不能写 BOM：Go 的 json.Unmarshal 拒绝，表现为 seeddefaults 静默跳过
    io.open(dst, "w", encoding="utf-8", newline="").write(body + "\n")
    print("  deploy-defaults.json (%.0f KB)" % (len(body) / 1024.0))
    return True

def copy_tree(src, dst, exclude_dir_names=()):
    os.makedirs(dst, exist_ok=True)
    for name in os.listdir(src):
        s = os.path.join(src, name)
        d = os.path.join(dst, name)
        if os.path.isdir(s):
            if name in exclude_dir_names:
                continue
            copy_tree(s, d, exclude_dir_names)
        else:
            shutil.copy2(s, d)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--arch", choices=["universal", "arm64", "amd64"], required=True)
    ap.add_argument("--arm64", help="darwin/arm64 二进制（arch=universal/arm64 时需要）")
    ap.add_argument("--amd64", help="darwin/amd64 二进制（arch=universal/amd64 时需要）")
    ap.add_argument("--out", required=True, help="输出目录")
    args = ap.parse_args()

    need_arm = args.arch in ("universal", "arm64")
    need_amd = args.arch in ("universal", "amd64")
    if need_arm and not args.arm64:
        sys.exit("arch=%s 需要 --arm64" % args.arch)
    if need_amd and not args.amd64:
        sys.exit("arch=%s 需要 --amd64" % args.arch)

    out = os.path.abspath(args.out)
    if os.path.exists(out):
        try:
            shutil.rmtree(out)
        except OSError:
            # 上次的产物删不掉：Windows 上 MAX_PATH（中文长路径）+ 杀软句柄锁定，
            # poc.php 这类路径超过 260 字符就 rmtree 不了。改名挪开，不阻断打包。
            import time as _t
            stale = out + "_stale_" + str(int(_t.time()))
            os.rename(out, stale)
            print("   ! 旧目录删不掉，改名挪开: %s" % os.path.basename(stale))
    os.makedirs(out)

    # ── 1. 二进制 ──────────────────────────────────────────────
    plan = []
    if need_arm:
        plan.append((args.arm64, "artex-arm64"))
    if need_amd:
        plan.append((args.amd64, "artex-amd64"))
    for src, name in plan:
        if not os.path.isfile(src):
            sys.exit("找不到二进制: " + src)
        shutil.copy2(src, os.path.join(out, name))
        print("  %-14s %.1f MB" % (name, os.path.getsize(src) / 1048576))

    # ── 2. 启动/安装脚本 ────────────────────────────────────────
    pkgsrc = os.path.join(ROOT, "packaging", "portable-macos")
    for name in ("start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", "reset-password.sh", "apply-update.sh", "harden-server.sh"):
        s = os.path.join(pkgsrc, name)
        if not os.path.isfile(s):
            sys.exit("缺少 " + s)
        shutil.copy2(s, os.path.join(out, name))
        print("  " + name)

    # README 按架构替换第一行的架构说明
    readme_src = os.path.join(pkgsrc, "README-macos.txt")
    with open(readme_src, encoding="utf-8") as f:
        readme = f.read()
    label = ARCH_LABEL[args.arch]
    if args.arch == "universal":
        note = "arm64 + x86_64（一个包通吃，启动时按 uname -m 自动选）"
    elif args.arch == "arm64":
        note = "arm64（仅 Apple Silicon：M1/M2/M3/M4）"
    else:
        note = "x86_64（仅 Intel Mac；Apple Silicon 上跑需要 Rosetta 2）"
    readme = readme.replace("{{ARCH}}", note)
    with open(os.path.join(out, "README-macos.txt"), "w", encoding="utf-8") as f:
        f.write(readme)
    print("  README-macos.txt  (~%s)" % note.split("（")[0])

    shutil.copy2(os.path.join(ROOT, "start.sh"), os.path.join(out, "start.sh"))
    print("  start.sh")

    # ── 3. Python 依赖清单 ──────────────────────────────────────
    req = os.path.join(ROOT, "requirements.txt")
    if os.path.isfile(req):
        shutil.copy2(req, os.path.join(out, "requirements.txt"))
        print("  requirements.txt")

    # ── 4. 技能库 ───────────────────────────────────────────────
    skills_src = os.path.join(ROOT, "skills")
    skills_dst = os.path.join(out, "skills")
    os.makedirs(skills_dst, exist_ok=True)
    kept = 0
    for name in sorted(os.listdir(skills_src)):
        p = os.path.join(skills_src, name)
        if not os.path.isdir(p):
            continue
        if name.startswith(SKILL_EXCLUDE_PREFIX) or name in SKILL_EXCLUDE_EXACT:
            continue
        shutil.copytree(p, os.path.join(skills_dst, name))
        kept += 1
    print("  skills/  %d 个" % kept)

    # ── 5. 知识库：只带 knowledge.db 与 pocs/skills ────────────
    rt_src = os.path.join(ROOT, "redteam")
    rt_dst = os.path.join(out, "redteam")
    os.makedirs(rt_dst, exist_ok=True)
    s = os.path.join(rt_src, "knowledge.db")
    if os.path.isfile(s):
        shutil.copy2(s, os.path.join(rt_dst, "knowledge.db"))
        print("  redteam/knowledge.db  %.1f MB" % (os.path.getsize(s) / 1048576))
    # CVE 语料（19 万条，CC0）
    cve = os.path.join(rt_src, "cve.db")
    if os.path.isfile(cve):
        shutil.copy2(cve, os.path.join(rt_dst, "cve.db"))
        print("  redteam/cve.db  %.1f MB" % (os.path.getsize(cve) / 1048576))
    else:
        print("   ! 未找到 cve.db，本包不带 CVE 语料")
    for name in ("pocs", "skills"):
        s = os.path.join(rt_src, name)
        if os.path.isdir(s):
            copy_tree(s, os.path.join(rt_dst, name))
            print("  redteam/%s/" % name)

    # ── 5b. 随包工具（macOS 版二进制）────────────────────────────
    # 从 mac-tools/ 取当前架构那份，放到 data/tools/ 下并改成逻辑名
    # （nuclei 而非 nuclei.exe）—— autobind 在非 Windows 平台就是按这个名字找。
    # 注意是 out/data/tools 而不是 out/app/data/tools：macOS 包里 artex 直接躺在
    # 包根，config.BaseDir() 就是包根，dataDir 自然是 <包根>/data。
    # 新鲜度硬校验（同 pack-linux.py）
    print("  --- 新鲜度校验 ---")
    check_webui(ROOT)
    for _b in (getattr(args, "arm64", None), getattr(args, "amd64", None)):
        if _b and os.path.isfile(_b):
            check_binary(_b, ROOT, label="%s (%s)" % (os.path.basename(_b), args.arch))

    tools_src = os.path.join(ROOT, "mac-tools")
    tools_dst = os.path.join(out, "data", "tools")
    base_tools = ["nuclei", "httpx", "subfinder", "naabu", "dnsx", "katana", "ffuf", "chisel"]
    extra_tools = [("suo5", "suo5"), ("gospider", "gospider"), ("penelope", "penelope.py"), ("ksubdomain", "ksubdomain"),
                   ("ligolo-agent", "ligolo-agent"), ("ligolo-proxy", "ligolo-proxy"),
                   ("frp-frpc", "frpc"), ("frp-frps", "frps")]
    # mac-tools/ 里的文件名用的是 x86_64（不是 Go 的 amd64），这里做个映射，
    # 否则 --arch amd64 会一个工具都匹配不上。
    arch_tag = {"amd64": "x86_64", "x64": "x86_64", "arm64": "arm64"}.get(args.arch, args.arch)
    arch_for_tools = [] if args.arch == "universal" else [arch_tag]

    if arch_for_tools:
        os.makedirs(tools_dst, exist_ok=True)
        got = 0
        tsize = 0

        for name in base_tools + [e[0] for e in extra_tools]:
            dst_name = name
            for src_n, dst_n in extra_tools:
                if src_n == name:
                    dst_name = dst_n
            src = os.path.join(tools_src, "%s-%s" % (name, arch_for_tools[0]))
            if not os.path.isfile(src):
                print("  %-14s - 无此架构" % dst_name)
                continue
            dst = os.path.join(tools_dst, dst_name)
            shutil.copy2(src, dst)
            try:
                os.chmod(dst, 0o755)
            except OSError:
                pass
            got += 1
            tsize += os.path.getsize(dst)

        # mihomo：IP 代理池内核（把订阅节点转本地 SOCKS5）。mac 版用 darwin-<arch>。
        mihomo_tag = {"x86_64": "amd64", "amd64": "amd64", "arm64": "arm64"}.get(arch_for_tools[0], "arm64")
        mihomo_src = os.path.join(ROOT, "data", "tools", "mihomo", "mihomo-darwin-%s" % mihomo_tag)
        if os.path.isfile(mihomo_src):
            mihomo_dir = os.path.join(tools_dst, "mihomo")
            os.makedirs(mihomo_dir, exist_ok=True)
            dst_bin = os.path.join(mihomo_dir, "mihomo-darwin-%s" % mihomo_tag)
            shutil.copy2(mihomo_src, dst_bin)
            try:
                os.chmod(dst_bin, 0o755)
            except OSError:
                pass
            got += 1
            tsize += os.path.getsize(dst_bin)
            print("  %-14s %.1f MB" % ("mihomo-" + mihomo_tag, os.path.getsize(dst_bin) / 1048576))
        else:
            print("  ! 缺 mihomo-darwin-%s（代理池不可用）；先跑 packaging/fetch-mihomo.py" % mihomo_tag)

        # wordlists（纯文本，跨平台）
        wl = os.path.join(ROOT, "data", "tools", "wordlists")
        if os.path.isdir(wl):
            wlDst = os.path.join(tools_dst, "wordlists")
            os.makedirs(wlDst, exist_ok=True)
            for f in os.listdir(wl):
                fp = os.path.join(wl, f)
                if os.path.isfile(fp):
                    shutil.copy2(fp, os.path.join(wlDst, f))
                    tsize += os.path.getsize(fp)
        print("  data/tools/  %d 个工具  %.1f MB" % (got, tsize / 1048576))

        # post-exploitation 枚举脚本放 toolkit/peass（不进 data/tools，它不是 autobind 工具）
        peass_src = os.path.join(tools_src, "linpeas-darwin-%s.sh" % arch_for_tools[0])
        if os.path.isfile(peass_src):
            peass = os.path.join(out, "redteam", "toolkit", "peass")
            os.makedirs(peass, exist_ok=True)
            pdst = os.path.join(peass, "linpeas.sh")
            shutil.copy2(peass_src, pdst)
            try:
                os.chmod(pdst, 0o755)
            except OSError:
                pass
            print("  redteam/toolkit/peass/linpeas.sh")

    # ── 5c. 跨平台 toolkit（jar / Python，macOS 也能用）────────────
    # 这些不是 autobind 工具（不需要可执行位），放 redteam/toolkit/ 供技能引用。
    tk = os.path.join(ROOT, "redteam", "toolkit")
    tk_dst = os.path.join(out, "redteam", "toolkit")
    copy_items = [
        ("Behinder_v4.1/Behinder.jar", "Behinder/Behinder.jar"),
        ("Godzilla/godzilla.jar", "Godzilla/godzilla.jar"),
        ("oneforall", "oneforall"),
        # 整目录：toolkit 里这份 dirsearch 也要带全，否则技能调用会缺模块。
        ("dirsearch", "dirsearch"),
        ("dga_jumper.py", "dga_jumper.py"),
        ("jumper.js", "jumper.js"),
        ("p78_client.py", "p78_client.py"),
        ("p79.py", "p79.py"),
        ("清单.md", "清单.md"),
        # 内网扫描：技能里写死 $DSH_HOME/redteam/toolkit/{gogo,fscan}/。
        # macOS 包里原来完全没有这两个目录，两个技能都用不了。
        # 主文件名（gogo / fscan）放本机架构的 darwin 版，另一架构加后缀备用；
        # 顺带把 linux 版也塞进去，方便从 Mac 上打 Linux 目标。
        ("gogo/gogo_darwin_arm64", "gogo/gogo"),
        ("gogo/gogo_darwin_amd64", "gogo/gogo_amd64"),
        ("gogo/gogo", "gogo/gogo_linux_amd64"),
        ("gogo/gogo_linux_arm64", "gogo/gogo_linux_arm64"),
        ("gogo/.82.40.45.98_top2_web_db_mail_ftp_ssh_default_jl.dat",
         "gogo/.82.40.45.98_top2_web_db_mail_ftp_ssh_default_jl.dat"),
        ("fscan/fscan_darwin_arm64", "fscan/fscan"),
        ("fscan/fscan_darwin_amd64", "fscan/fscan_amd64"),
        ("fscan/fscan", "fscan/fscan_linux_amd64"),
        ("fscan/fscan_linux_arm64", "fscan/fscan_linux_arm64"),
    ]
    for src_rel, dst_rel in copy_items:
        # gogo / fscan 的主文件名（gogo / fscan）默认是 arm64。
        # 打 x86_64 包时换成 amd64 那份当主文件，否则 Intel Mac 跑不了。
        if arch_tag == "x86_64":
            if src_rel == "gogo/gogo_darwin_arm64" and dst_rel == "gogo/gogo":
                src_rel = "gogo/gogo_darwin_amd64"
                dst_rel = "gogo/gogo"
            elif src_rel == "gogo/gogo_darwin_amd64" and dst_rel == "gogo/gogo_amd64":
                src_rel = "gogo/gogo_darwin_arm64"
                dst_rel = "gogo/gogo_arm64"
            elif src_rel == "fscan/fscan_darwin_arm64" and dst_rel == "fscan/fscan":
                src_rel = "fscan/fscan_darwin_amd64"
                dst_rel = "fscan/fscan"
            elif src_rel == "fscan/fscan_darwin_amd64" and dst_rel == "fscan/fscan_amd64":
                src_rel = "fscan/fscan_darwin_arm64"
                dst_rel = "fscan/fscan_arm64"
        sp = os.path.join(tk, src_rel.replace("/", os.sep))
        dp = os.path.join(tk_dst, dst_rel.replace("/", os.sep))
        if not os.path.exists(sp):
            continue
        if os.path.isdir(sp):
            if os.path.isdir(dp):
                shutil.rmtree(dp)
            shutil.copytree(sp, dp, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        else:
            os.makedirs(os.path.dirname(dp), exist_ok=True)
            shutil.copy2(sp, dp)

    # ── 5d. 配套数据：没有这些，工具装了也是空壳 ──────────────
    # nuclei 模板：没有模板 nuclei 扫不出任何东西（Windows/Linux 包都有，mac 之前漏了）
    # suo5-payloads：suo5 建隧道要 webshell payload
    EXTRA_DATA = [
        ("nuclei-templates", "nuclei-templates"),
        ("data/tools/suo5-payloads", "data/tools/suo5-payloads"),
        # 自带 MCP server（FOFA 等）。这些脚本只用标准库，随包带走，
        # 用户不必在离线环境里 npm/pip 装依赖。
        ("data/tools/mcp", "data/tools/mcp"),
        # oneforall 完整版（data/tools 下那份 182 文件）；toolkit 里那份是老版本、
        # 只有一半文件，dirsearch 调用会缺模块
        ("data/tools/oneforall", "data/tools/oneforall"),
        # dirsearch 字典也要放 data/tools 位置（autobind 按这个路径找）
        # 整目录：只带 db/dicc.txt 会缺程序本体（0.3.63 审计发现）。
        ("data/tools/dirsearch", "data/tools/dirsearch"),
    ]
    for src_rel, dst_rel in EXTRA_DATA:
        sp = os.path.join(ROOT, src_rel.replace("/", os.sep))
        dp = os.path.join(out, dst_rel.replace("/", os.sep))
        if not os.path.exists(sp):
            print("  ! %-22s 源不存在，跳过" % src_rel)
            continue
        if os.path.isdir(sp):
            if os.path.isdir(dp):
                shutil.rmtree(dp)
            shutil.copytree(sp, dp)
            n = sum(len(fs) for _, _, fs in os.walk(dp))
            sz = sum(os.path.getsize(os.path.join(r, f)) for r, _, fs in os.walk(dp) for f in fs) / 1048576
            print("  %-24s %d 个文件  %.1f MB" % (dst_rel + "/", n, sz))
        else:
            os.makedirs(os.path.dirname(dp), exist_ok=True)
            shutil.copy2(sp, dp)
            print("  %-24s %.1f KB" % (dst_rel, os.path.getsize(dp) / 1024))

    print("  redteam/toolkit/  (Behinder / Godzilla / oneforall / dirsearch / 小脚本)")

    # ── 6. config.example.json ─────────────────────────────────
    cfg = """{
    "database": {
        "host": "127.0.0.1",
        "port": 5432,
        "user": "postgres",
        "password": "把 install-deps.sh 生成的 .pgpass.generated 内容填这里",
        "dbname": "artex",
        "sslmode": "disable"
    },
    "knowledge_dir": "redteam"
}
"""
    with open(os.path.join(out, "config.example.json"), "w", encoding="utf-8") as f:
        f.write(cfg)
    print("  config.example.json")

    # 部署者配置（破甲 / 拦截规则 / agent 提示词）：Windows 包一直带，
    # mac/Linux 之前漏了 —— 买家装完是 schema 默认，破甲没了、拦截规则也是初始的。
    # 库没起时只警告，不影响打包。
    export_deploy_defaults(out, ROOT)

    # ── 文档：产品介绍 / 部署 / 升级 / 排查 / 加固 / 选包 ──────────
    # 买家解压后根目录就能看到。文档在仓库根，更新日志在 packaging/。
    DOCS = [
        "ARTEX部署指南.md", "ARTEX升级指南.md",
        "ARTEX故障排查.md", "ARTEX安全加固.md", "ARTEX-Linux版本选择.md",
    ]
    doc_got = 0
    for d in DOCS:
        sp = os.path.join(ROOT, d)
        if not os.path.isfile(sp):
            print("  ! 文档缺失: %s" % d)
            continue
        shutil.copy2(sp, os.path.join(out, d))
        doc_got += 1
    cl = os.path.join(ROOT, "packaging", "ARTEX新版更新日志.md")
    if os.path.isfile(cl):
        shutil.copy2(cl, os.path.join(out, "ARTEX新版更新日志.md"))
        doc_got += 1
    print("  文档  %d 份" % doc_got)

    total = sum(
        os.path.getsize(os.path.join(dp, f))
        for dp, _, fs in os.walk(out)
        for f in fs
    )
    print("\n  %s  总计 %.1f MB -> %s" % (label, total / 1048576, out))

if __name__ == "__main__":
    main()
