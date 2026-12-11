#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""打包前的产物新鲜度校验。

存在的理由：2026-10-30 那次打包，改完 server/autobind.go（加了 gospider 工具，
去掉 ksubdomain）之后只重编了 linux-amd64，Windows 和 arm64/darwin 的二进制
还停在改动之前 —— 打出来的五个包里四个缺 gospider，audit 也没报（它只查
文件在不在，不查内容新旧）。最后是靠人工 grep 二进制字符串才发现的。

这个模块把「二进制必须比所有源码新」变成打包的硬前置条件：
过期就直接 exit，不允许打出半新半旧的包。

两个检查维度：
  1. Go 二进制 vs 最新的 .go / go.mod / go.sum
  2. server/webui/dist vs 最新的 web/src 文件（embedui 会把 dist 编进二进制，
     dist 旧等于前端旧）

用法：
    from freshness import check_binary, check_webui
    check_binary(bin_path)      # 过期会 sys.exit(1)
    check_webui(artex_root)     # 同上
"""

import os
import sys
import time

# 这些目录里的文件改动不需要重编（第三方依赖 / 构建产物 / 测试数据）
SKIP_DIRS = {
    "dsh-runtimes",
    "node_modules",
    ".git",
    "__pycache__",
    "dist",          # server/webui/dist 单独判
    "out",           # web/out
    ".next",
    "pgsql",
    "linux-tools",
    "mac-tools",
    "nuclei-templates",
    "data",
    "redteam",
    "skills",
    "kb",            # 注意：kb 有 Go 文件，下面按扩展名筛，不按目录排
}

SKIP_DIRS.discard("kb")  # kb/*.go 是真源码


def newest_source_mtime(root, exts=(".go",), extra_names=("go.mod", "go.sum")):
    """返回 root 下所有源码文件里最新的 mtime。"""
    newest = 0.0
    newest_path = ""

    for dirpath, dirnames, filenames in os.walk(root):
        # 就地裁剪，避免走进不相关的大目录
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]

        for fn in filenames:
            hit = fn.endswith(exts) or fn in extra_names
            if not hit:
                continue
            p = os.path.join(dirpath, fn)
            try:
                m = os.path.getmtime(p)
            except OSError:
                continue
            if m > newest:
                newest = m
                newest_path = p

    return newest, newest_path


def _fmt(t):
    return time.strftime("%m-%d %H:%M:%S", time.localtime(t))


def check_binary(bin_path, root=None, label=""):
    """校验二进制是否比所有 Go 源码新。过期 → sys.exit(1)。

    bin_path 不存在时也退出（没编就打包等于发空壳）。
    """
    if root is None:
        # 默认认为二进制在仓库根，源码也在仓库根
        root = os.path.dirname(os.path.abspath(bin_path))

    if not os.path.isfile(bin_path):
        print("  ✗ 二进制不存在: %s" % bin_path)
        print("    先编译：go build -a -tags embedui -ldflags \"-s -w -X main.version=<ver>\" -o %s ./cmd/artex"
              % os.path.basename(bin_path))
        sys.exit(1)

    bin_mtime = os.path.getmtime(bin_path)
    src_mtime, src_path = newest_source_mtime(root)

    tag = label or os.path.basename(bin_path)

    if src_mtime > bin_mtime:
        behind = src_mtime - bin_mtime
        print("  ✗ %s 已过期" % tag)
        print("      二进制: %s" % _fmt(bin_mtime))
        print("      最新源码: %s  (%s)" % (_fmt(src_mtime), os.path.relpath(src_path, root)))
        print("      落后 %.0f 秒 —— 源码改过但没重编，打出来的包会缺新功能" % behind)
        print("      先重编再打包。")
        sys.exit(1)

    print("  ✓ %s 是最新的（%s）" % (tag, _fmt(bin_mtime)))
    return True


def check_webui(root, label="server/webui/dist"):
    """校验前端产物是否比 web/src 新。

    embedui 标签会把 server/webui/dist 编进二进制，所以 dist 旧 = 前端旧。
    dist 不存在时只警告（可能是纯后端打包，不阻断）。
    """
    dist = os.path.join(root, "server", "webui", "dist")
    if not os.path.isdir(dist):
        print("  ! %s 不存在（跳过前端新鲜度检查）" % label)
        return True

    # dist 里最新的文件
    dist_newest = 0.0
    for dirpath, _, filenames in os.walk(dist):
        for fn in filenames:
            try:
                m = os.path.getmtime(os.path.join(dirpath, fn))
            except OSError:
                continue
            if m > dist_newest:
                dist_newest = m

    # web/src 里最新的文件（+ web 的配置文件）
    web_root = os.path.join(root, "web")
    src_newest = 0.0
    src_path = ""
    for sub in ("src", "public"):
        d = os.path.join(web_root, sub)
        for dirpath, dirnames, filenames in os.walk(d):
            dirnames[:] = [x for x in dirnames if x not in SKIP_DIRS]
            for fn in filenames:
                if not (fn.endswith((".ts", ".tsx", ".js", ".jsx", ".css", ".json"))
                        or fn.startswith("next.config")):
                    continue
                p = os.path.join(dirpath, fn)
                try:
                    m = os.path.getmtime(p)
                except OSError:
                    continue
                if m > src_newest:
                    src_newest = m
                    src_path = p
    # 顶层配置
    for fn in ("package.json", "next.config.js", "next.config.mjs", "next.config.ts", "tsconfig.json"):
        p = os.path.join(web_root, fn)
        if os.path.isfile(p):
            m = os.path.getmtime(p)
            if m > src_newest:
                src_newest = m
                src_path = p

    if src_newest > dist_newest:
        print("  ✗ %s 已过期" % label)
        print("      dist:  %s" % _fmt(dist_newest))
        print("      源码:  %s  (%s)" % (_fmt(src_newest), os.path.relpath(src_path, root)))
        print("      先跑前端构建：cd web && NEXT_EXPORT=1 pnpm build")
        sys.exit(1)

    print("  ✓ %s 是最新的（%s）" % (label, _fmt(dist_newest)))
    return True


def main():
    """命令行自检：python freshness.py <二进制路径> [仓库根]"""
    if len(sys.argv) < 2:
        print("用法: python freshness.py <二进制路径> [仓库根]")
        return 1
    bin_path = sys.argv[1]
    root = sys.argv[2] if len(sys.argv) > 2 else os.path.dirname(os.path.abspath(bin_path))
    print("新鲜度校验:")
    check_webui(root)
    check_binary(bin_path, root)
    return 0


if __name__ == "__main__":
    sys.exit(main())
