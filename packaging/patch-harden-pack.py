#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 harden-server.sh 纳入发布包。

背景（2026-11-01 实测事故）：
  一台公网 VPS 上的 ARTEX 部署运行两个月后积累了一堆安全问题：
    · SSH 累计 6.4 万次 Failed password，出现过陌生 IP 的 root 会话（挂 22 小时）
    · 渗透测试期间 agent 起了 70+ 个靶场/OOB 服务，全部监听 0.0.0.0 且无鉴权
    · config.json 里数据库口令权限过宽
    · /tmp 被 PT 脚本写满
  这些都不是 ARTEX 代码 bug，而是"部署到公网后没有加固"导致的。
  所以把加固做成随包脚本，新部署时跑一次即可。

改动：
  1. pack-linux.py / pack-mac.py 的文件清单里加 harden-server.sh
  2. install-deps.sh 结尾的"下一步"里提示运行
  3. README-linux.txt 里补一段说明
"""
import io
import os
import sys

ok = 0


def patch(path, old, new, label, count=1):
    global ok
    if not os.path.isfile(path):
        print("  ! 文件不存在: %s" % path)
        return
    s = io.open(path, encoding="utf-8").read()
    if new in s:
        print("  - 已改过: %s" % label)
        return
    if old not in s:
        print("  ! 未命中: %s" % label)
        return
    s = s.replace(old, new, count)
    io.open(path, "w", encoding="utf-8", newline="\n").write(s)
    print("  ✓ %s" % label)
    ok += 1


# ── 1. pack-linux.py：清单加 harden-server.sh ─────────────────
patch(
    r"D:\ARTEX\pack-linux.py",
    '"start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", '
    '"reset-password.sh", "apply-update.sh", "如何选择Linux版本.txt")',
    '"start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", '
    '"reset-password.sh", "apply-update.sh", "harden-server.sh", '
    '"如何选择Linux版本.txt")',
    "pack-linux.py 文件清单",
)

# ── 2. pack-mac.py：同样加上 ──────────────────────────────────
patch(
    r"D:\ARTEX\pack-mac.py",
    '"start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", '
    '"reset-password.sh", "apply-update.sh")',
    '"start-artex.sh", "install-deps.sh", "python-tools.sh", "defaults.sql", '
    '"reset-password.sh", "apply-update.sh", "harden-server.sh")',
    "pack-mac.py 文件清单",
)

# ── 3. install-deps.sh：结尾提示 ──────────────────────────────
patch(
    r"D:\ARTEX\packaging\portable-linux\install-deps.sh",
    """下一步：
  1. 启动：./start-artex.sh
  2. 浏览器打开 http://127.0.0.1:8787 ，首次进 /setup 设置登录密码
  3. 到「API KEY 配置」填模型 Key
""",
    """下一步：
  1. 启动：./start-artex.sh
  2. 浏览器打开 http://127.0.0.1:8787 ，首次进 /setup 设置登录密码
  3. 到「API KEY 配置」填模型 Key

公网服务器强烈建议再加一步：
  4. 安全加固：sudo bash harden-server.sh --yes
     做三件事：只允许密钥登录 SSH、收窄公网端口、收紧 config.json 权限。
     不跑也不会报错，但公网机器会被持续暴力破解（实测两个月攒了 6.4 万次尝试）。
     注意：跑之前要先把你的公钥放进 ~/.ssh/authorized_keys，脚本检测到公钥
     才会禁用密码登录，没有公钥会自动跳过，不会把你锁在外面。
""",
    "install-deps.sh 下一步提示",
)

# ── 4. README-linux.txt：补一节 ───────────────────────────────
p = r"D:\ARTEX\packaging\portable-linux\README-linux.txt"
if os.path.isfile(p):
    s = io.open(p, encoding="utf-8").read()
    if "harden-server.sh" not in s:
        s = s.rstrip() + """


公网服务器安全加固
────────────────────────────────────────────────────────
如果这台机器有公网 IP，装完请务必跑一次：

    sudo bash harden-server.sh --yes

它会做三件事：
  · SSH 只允许密钥登录（密码登录关闭；没有公钥时会自动跳过，不会锁死）
  · 封掉 ARTEX 内部用的代理端口（1080/9050/19446 等，这些不该对公网开）
  · 收紧 config.json 权限到 600，并装一个清理 /tmp 的定时任务

为什么要跑：
  实测一台公网 VPS 跑了两个月，SSH 累积 6.4 万次暴力破解尝试，还出现过
  陌生 IP 的 root 会话。渗透测试期间 ARTEX 会起几十个靶场/OOB 服务，
  它们默认绑 0.0.0.0 且无鉴权，属于"知道地址就能用"的状态。

跑之前先准备好公钥：
    ssh-keygen -t ed25519                  # 在你自己的电脑上生成
    # 把 ~/.ssh/id_ed25519.pub 内容追加到服务器的 ~/.ssh/authorized_keys

回滚：脚本结束时会打印回滚命令，所有改动都有备份。
"""
        io.open(p, "w", encoding="utf-8").write(s)
        print("  ✓ README-linux.txt 补说明")
        ok += 1
    else:
        print("  - README-linux.txt 已含说明")

print()
print("  共改 %d 处" % ok)
sys.exit(0)
