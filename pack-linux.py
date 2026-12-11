#!/usr/bin/env python3
"""组装 ARTEX Linux 发布包。

    --arch amd64    只带 linux/amd64
    --arch arm64    只带 linux/arm64

只做文件组装 —— 不改代码、不编译。二进制由外部传入。

与 Windows 包的区别：
  * 不带 PostgreSQL 二进制。Linux 上各发行版的包管理更可靠，
    由 install-deps.sh 用 apt/dnf 装 postgresql-16 并在包内 initdb。
  * 不带 redteam/toolkit 里的 Windows exe。Linux 版工具另从
    linux-tools/ 取，放 data/tools/。
  * 不带 kb-tgsec / engagements / runs（开发机历史数据）。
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

# data/tools 下登记的工具（逻辑名，不带扩展名）
TOOL_NAMES = ["nuclei", "httpx", "subfinder", "naabu", "dnsx", "katana", "ffuf", "chisel"]
# 额外工具：源前缀 -> 目标名
# ksubdomain 不随包：上游的 linux 构建要求 GLIBC_2.34，Debian 11 只有 2.31，
# 发出去也是 libc 版本错。子域枚举用 dnsx + subfinder，够用。
# penelope.py 是纯 Python 脚本（反向 shell 处理器），跨平台，直接带上。
EXTRA_TOOLS = [("suo5", "suo5"), ("gospider", "gospider"), ("penelope", "penelope.py"),
               ("frp-frpc", "frpc"), ("frp-frps", "frps"),
               ("ligolo-agent", "ligolo-agent"), ("ligolo-proxy", "ligolo-proxy")]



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

def copy_tree(src, dst, exclude=()):
    os.makedirs(dst, exist_ok=True)
    for name in os.listdir(src):
        s, d = os.path.join(src, name), os.path.join(dst, name)
        if os.path.isdir(s):
            if name in exclude:
                continue
            copy_tree(s, d, exclude)
        else:
            shutil.copy2(s, d)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--arch", choices=["amd64", "arm64"], required=True)
    ap.add_argument("--bin", required=True, help="linux/<arch> 的 artex 二进制")
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    arch = args.arch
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

    # ── 1. 主程序 ──────────────────────────────────────────────
    if not os.path.isfile(args.bin):
        sys.exit("找不到二进制: " + args.bin)

    # 新鲜度硬校验：二进制必须比所有 .go / go.mod / go.sum 新，否则包里会缺
    # 刚改的功能（2026-10-30 漏编 gospider 就是这么发生的）。过期直接退出。
    print("  --- 新鲜度校验 ---")
    check_webui(ROOT)
    check_binary(args.bin, ROOT, label="%s (%s)" % (os.path.basename(args.bin), arch))
    shutil.copy2(args.bin, os.path.join(out, "artex"))
    os.chmod(os.path.join(out, "artex"), 0o755)
    print("  artex  %.1f MB  (%s)" % (os.path.getsize(args.bin) / 1048576, arch))

    # ── 2. 脚本 ────────────────────────────────────────────────
    pkgsrc = os.path.join(ROOT, "packaging", "portable-linux")
    for name in ("start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", "reset-password.sh", "apply-update.sh", "harden-server.sh", "如何选择Linux版本.txt"):
        s = os.path.join(pkgsrc, name)
        if not os.path.isfile(s):
            sys.exit("缺少 " + s)
        shutil.copy2(s, os.path.join(out, name))
        if name.endswith(".sh"):
            os.chmod(os.path.join(out, name), 0o755)
        print("  " + name)

    shutil.copy2(os.path.join(ROOT, "start.sh"), os.path.join(out, "start.sh"))
    os.chmod(os.path.join(out, "start.sh"), 0o755)
    print("  start.sh")

    # README 按架构替换
    with open(os.path.join(pkgsrc, "README-linux.txt"), encoding="utf-8") as f:
        readme = f.read()
    readme = readme.replace(
        "ARTEX (Linux amd64)",
        "ARTEX (Linux %s)" % ("amd64 / x86_64" if arch == "amd64" else "arm64 / aarch64"),
        1,
    )
    with open(os.path.join(out, "README-linux.txt"), "w", encoding="utf-8") as f:
        f.write(readme)
    print("  README-linux.txt")

    req = os.path.join(ROOT, "requirements.txt")
    if os.path.isfile(req):
        shutil.copy2(req, os.path.join(out, "requirements.txt"))
        print("  requirements.txt")

    # ── 3. 工具 ────────────────────────────────────────────────
    tools_src = os.path.join(ROOT, "linux-tools")
    tools_dst = os.path.join(out, "data", "tools")
    os.makedirs(tools_dst, exist_ok=True)
    got, tsize = 0, 0

    for name in TOOL_NAMES:
        s = os.path.join(tools_src, "%s-%s" % (name, arch))
        if not os.path.isfile(s):
            print("  %-14s ✗ 缺" % name)
            continue
        d = os.path.join(tools_dst, name)
        shutil.copy2(s, d)
        os.chmod(d, 0o755)
        got += 1
        tsize += os.path.getsize(d)

    # mihomo：IP 代理池的内核，把机场订阅的 vmess/vless/trojan 节点
    # 转成本地 SOCKS5/HTTP。按架构只带自己那份（单个约 30MB，全带会胖 60MB）。
    mihomo_src = os.path.join(ROOT, "data", "tools", "mihomo", "mihomo-linux-%s" % arch)
    if os.path.isfile(mihomo_src):
        mihomo_dst = os.path.join(tools_dst, "mihomo")
        os.makedirs(mihomo_dst, exist_ok=True)
        dst_bin = os.path.join(mihomo_dst, "mihomo-linux-%s" % arch)
        shutil.copy2(mihomo_src, dst_bin)
        os.chmod(dst_bin, 0o755)
        print("  data/tools/mihomo/mihomo-linux-%s  %.1f MB"
              % (arch, os.path.getsize(dst_bin) / 1048576))
    else:
        print("  ! 缺 mihomo-linux-%s（代理池功能不可用）；先跑 packaging/fetch-mihomo.py" % arch)

    for src_name, dst_name in EXTRA_TOOLS:
        s = os.path.join(tools_src, "%s-%s" % (src_name, arch))
        if not os.path.isfile(s):
            # ksubdomain 没有 linux-arm64 官方资产，缺是正常的
            print("  %-14s - 无此架构" % dst_name)
            continue
        d = os.path.join(tools_dst, dst_name)
        shutil.copy2(s, d)
        os.chmod(d, 0o755)
        got += 1
        tsize += os.path.getsize(d)

    # wordlists
    # ── 配套数据：没有这些，工具装了也是空壳 ────────────────────
    # nuclei 模板（14000+）：没有模板 nuclei 扫不出任何东西
    # dirsearch 字典：没有 dicc.txt 目录爆破直接报错
    # oneforall：git clone 在离线环境会失败，必须随包带
    # suo5-payloads：suo5 建隧道要 webshell payload
    EXTRA_DATA = [
        ("nuclei-templates", "nuclei-templates"),
        # 整目录：只带 db/dicc.txt 会缺 __init__.py / dirsearch.py / config.ini,
        # dirsearch 根本跑不起来（0.3.63 审计发现；Windows 包一直是完整的）。
        ("data/tools/dirsearch", "data/tools/dirsearch"),
        ("data/tools/oneforall", "data/tools/oneforall"),
        ("data/tools/suo5-payloads", "data/tools/suo5-payloads"),
        # 自带 MCP server（FOFA 等）。这些脚本只用标准库，随包带走，
        # 用户不必在离线环境里 npm/pip 装依赖。
        ("data/tools/mcp", "data/tools/mcp"),
    ]
    for src_rel, dst_rel in EXTRA_DATA:
        sp = os.path.join(ROOT, src_rel.replace("/", os.sep))
        dp = os.path.join(out, dst_rel.replace("/", os.sep))
        if not os.path.exists(sp):
            print("  ! %-24s 源不存在，跳过" % src_rel)
            continue
        if os.path.isdir(sp):
            if os.path.isdir(dp):
                shutil.rmtree(dp)
            shutil.copytree(sp, dp, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
            n = sum(len(fs) for _, _, fs in os.walk(dp))
            sz = sum(os.path.getsize(os.path.join(r, f)) for r, _, fs in os.walk(dp) for f in fs) / 1048576
            print("  %-26s %d 个文件  %.1f MB" % (dst_rel + "/", n, sz))
        else:
            os.makedirs(os.path.dirname(dp), exist_ok=True)
            shutil.copy2(sp, dp)
            print("  %-26s %.1f KB" % (dst_rel, os.path.getsize(dp) / 1024))
        tsize += 0

    wl = os.path.join(ROOT, "data", "tools", "wordlists")
    if os.path.isdir(wl):
        wlDst = os.path.join(tools_dst, "wordlists")
        os.makedirs(wlDst, exist_ok=True)
        for f in os.listdir(wl):
            sp = os.path.join(wl, f)
            if os.path.isfile(sp):
                shutil.copy2(sp, os.path.join(wlDst, f))
                tsize += os.path.getsize(sp)
    print("  data/tools/  %d 个工具  %.1f MB" % (got, tsize / 1048576))

    # ── 文档：产品介绍 / 部署 / 升级 / 排查 / 加固 / 选包 ──────────
    # 买家解压后根目录就能看到，不用另外找。
    # 这些文档在仓库根（D:\ARTEX\*.md），打包时不再手动 cp。
    DOCS = [
        "ARTEX部署指南.md",
        "ARTEX升级指南.md",
        "ARTEX故障排查.md",
        "ARTEX安全加固.md",
        "ARTEX-Linux版本选择.md",
        "ARTEX新版更新日志.md",
    ]
    doc_got = 0
    for d in DOCS:
        sp = os.path.join(ROOT, d) if d != "ARTEX新版更新日志.md"              else os.path.join(ROOT, "packaging", d)
        if not os.path.isfile(sp):
            print("  ! 文档缺失: %s" % d)
            continue
        shutil.copy2(sp, os.path.join(out, d))
        doc_got += 1
    print("  文档/  %d 份" % doc_got)


    # ── 4. 技能库 ──────────────────────────────────────────────
    skills_dst = os.path.join(out, "skills")
    os.makedirs(skills_dst, exist_ok=True)
    kept = 0
    for name in sorted(os.listdir(os.path.join(ROOT, "skills"))):
        p = os.path.join(ROOT, "skills", name)
        if not os.path.isdir(p):
            continue
        if name.startswith(SKILL_EXCLUDE_PREFIX) or name in SKILL_EXCLUDE_EXACT:
            continue
        shutil.copytree(p, os.path.join(skills_dst, name))
        kept += 1
    print("  skills/  %d 个" % kept)

    # ── 5. 知识库 ──────────────────────────────────────────────
    rt_src = os.path.join(ROOT, "redteam")
    rt_dst = os.path.join(out, "redteam")
    os.makedirs(rt_dst, exist_ok=True)
    kb = os.path.join(rt_src, "knowledge.db")
    if os.path.isfile(kb):
        shutil.copy2(kb, os.path.join(rt_dst, "knowledge.db"))
        print("  redteam/knowledge.db  %.1f MB" % (os.path.getsize(kb) / 1048576))
    # CVE 语料（19 万条，CC0，来自 CVEProject/cvelistV5 转换）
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

    # ── 6. 跨平台 toolkit 内容（jar / Python）──────────────────
    tk = os.path.join(rt_src, "toolkit")
    tkDst = os.path.join(rt_dst, "toolkit")
    COPY = [
        ("Behinder_v4.1/Behinder.jar", "Behinder/Behinder.jar"),
        ("Godzilla/godzilla.jar", "Godzilla/godzilla.jar"),
        ("oneforall", "oneforall"),
        ("dirsearch/db/dicc.txt", "dirsearch/db/dicc.txt"),
        ("清单.md", "清单.md"),
        ("dga_jumper.py", "dga_jumper.py"),
        ("jumper.js", "jumper.js"),
        ("p78_client.py", "p78_client.py"),
        ("p79.py", "p79.py"),
        # 内网扫描：技能里写死 $DSH_HOME/redteam/toolkit/{gogo,fscan}/，
        # 之前只有 Windows 包带，Linux 包没有 → 两个技能指向不存在的文件。
        # 主文件名按本机架构选（见下面循环里的 arch 判断），另一份加后缀备用。
        ("gogo/gogo", "gogo/gogo"),
        ("gogo/gogo_linux_arm64", "gogo/gogo_arm64"),
        ("gogo/.82.40.45.98_top2_web_db_mail_ftp_ssh_default_jl.dat",
         "gogo/.82.40.45.98_top2_web_db_mail_ftp_ssh_default_jl.dat"),
        ("fscan/fscan", "fscan/fscan"),
        ("fscan/fscan_linux_arm64", "fscan/fscan_arm64"),
    ]
    for src_rel, dst_rel in COPY:
        # gogo / fscan 的主文件名按目标架构选：arm64 机器用 arm64 那份
        if arch == "arm64":
            if src_rel == "gogo/gogo":
                src_rel = "gogo/gogo_linux_arm64"
            elif src_rel == "fscan/fscan":
                src_rel = "fscan/fscan_linux_arm64"
        else:
            if src_rel in ("gogo/gogo_linux_arm64", "fscan/fscan_linux_arm64"):
                continue
        s = os.path.join(tk, src_rel.replace("/", os.sep))
        d = os.path.join(tkDst, dst_rel.replace("/", os.sep))
        if not os.path.exists(s):
            continue
        if os.path.isdir(s):
            if os.path.isdir(d):
                shutil.rmtree(d)
            shutil.copytree(s, d)
        else:
            os.makedirs(os.path.dirname(d), exist_ok=True)
            shutil.copy2(s, d)
    # linpeas
    lp = os.path.join(tools_src, "linpeas-linux-%s.sh" % arch)
    if os.path.isfile(lp):
        peass = os.path.join(tkDst, "peass")
        os.makedirs(peass, exist_ok=True)
        d = os.path.join(peass, "linpeas.sh")
        shutil.copy2(lp, d)
        os.chmod(d, 0o755)
    print("  redteam/toolkit/")

    # ── 7. config.example.json ────────────────────────────────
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

    total = sum(os.path.getsize(os.path.join(dp, f))
                for dp, _, fs in os.walk(out) for f in fs)
    print("\n  %s  总计 %.1f MB -> %s" % (arch, total / 1048576, out))


if __name__ == "__main__":
    main()
