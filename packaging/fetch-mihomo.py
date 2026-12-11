#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""下载 mihomo（Clash.Meta 内核）各平台二进制到 data/tools/mihomo/。

为什么要内置 mihomo：
  IP 代理池功能要把 vmess/vless/trojan/ss 节点转成本地 SOCKS5/HTTP 代理。
  mihomo 是 Clash.Meta 的内核，单文件、支持全协议、自带 REST API 可切换节点，
  是这类需求的标准方案。实测用它跑 Shadowrocket 订阅（30 个 vmess 节点）出网正常，
  切换 API `PUT /proxies/{group}` 即时生效。

为什么按平台分开下：
  单平台约 12MB（压缩后）。如果全平台都塞进每个包，包体积要多 60MB。
  这里是"下载全部到 data/tools/mihomo/"，打包脚本再按平台挑选需要的那个。

用法：
    python fetch-mihomo.py              # 下载全部平台
    python fetch-mihomo.py --only linux # 只下 Linux
"""
import io
import os
import sys
import urllib.request
import zipfile

VERSION = "v1.19.14"
BASE = "https://github.com/MetaCubeX/mihomo/releases/download/%s" % VERSION

# (输出文件名, release 里的资产名, 是否 zip)
TARGETS = [
    ("mihomo-linux-amd64",     "mihomo-linux-amd64-%s.gz" % VERSION,          False),
    ("mihomo-linux-arm64",     "mihomo-linux-arm64-%s.gz" % VERSION,          False),
    ("mihomo-darwin-amd64",    "mihomo-darwin-amd64-%s.gz" % VERSION,         False),
    ("mihomo-darwin-arm64",    "mihomo-darwin-arm64-%s.gz" % VERSION,         False),
    ("mihomo-windows-amd64.exe", "mihomo-windows-amd64-%s.zip" % VERSION,     True),
]

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DST = os.path.join(ROOT, "data", "tools", "mihomo")


def download(url, dst):
    """下载。urllib 在 cross-border 链路上经常 SSL EOF，失败就退到 curl。

    实测 GitHub release 的 .gz 资产用 urllib 会报
    `UNEXPECTED_EOF_WHILE_READING`，同一 URL 用 curl 正常。
    这里先试 urllib（无外网依赖），挂了用 curl 兜底。
    """
    last = None
    req = urllib.request.Request(url, headers={"User-Agent": "artex-pack"})
    for attempt in range(2):
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                data = r.read()
            if len(data) > 1024:
                io.open(dst, "wb").write(data)
                return len(data)
        except Exception as e:
            last = e

    # curl 兜底
    import subprocess
    for attempt in range(2):
        try:
            p = subprocess.run(
                ["curl", "-sL", "--max-time", "300", "--retry", "2",
                 "-o", dst, url],
                capture_output=True)
            if p.returncode == 0 and os.path.exists(dst) and os.path.getsize(dst) > 1024:
                return os.path.getsize(dst)
        except Exception as e:
            last = e
    raise RuntimeError("下载失败: %s" % last)


def main():
    only = None
    for i, a in enumerate(sys.argv):
        if a == "--only" and i + 1 < len(sys.argv):
            only = sys.argv[i + 1].lower()

    os.makedirs(DST, exist_ok=True)
    print("  目标目录: %s" % DST)
    print()

    ok = 0
    for out_name, asset, is_zip in TARGETS:
        if only and only not in out_name:
            continue
        out = os.path.join(DST, out_name)
        if os.path.exists(out) and os.path.getsize(out) > 5 * 1024 * 1024:
            print("  - %-28s 已存在（%.1f MB），跳过"
                  % (out_name, os.path.getsize(out) / 1048576))
            ok += 1
            continue

        url = "%s/%s" % (BASE, asset)
        try:
            if is_zip:
                z = os.path.join(DST, "_tmp.zip")
                n = download(url, z)
                with zipfile.ZipFile(z) as zf:
                    for m in zf.namelist():
                        if m.endswith(".exe"):
                            with zf.open(m) as src, io.open(out, "wb") as dst:
                                dst.write(src.read())
                            break
                os.remove(z)
            else:
                n = download(url, out)
            sz = os.path.getsize(out)
            print("  ✓ %-28s %.1f MB" % (out_name, sz / 1048576))
            ok += 1
        except Exception as e:
            print("  ✗ %-28s %s" % (out_name, str(e)[:80]))

    print()
    print("  完成 %d 个" % ok)


if __name__ == "__main__":
    main()
