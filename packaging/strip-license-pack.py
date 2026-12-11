#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 pack-share.ps1 里跟授权有关的逻辑摘掉（0.3.63 起不再需要 license.dat）。

要处理的地方：
  1. $License 参数定义        —— 删
  2. config.json 里的授权注释  —— 改
  3. license.dat 生成块       —— 删（整段 if ($License) {...} else {...}）
  4. start.bat 里的授权失败检测 —— 删（那段 if exist 授权失败.txt）
  5. 包说明里的 license.dat 行  —— 删
  6. 备份说明里提到 license.dat —— 改

改完必须编码不变：这个文件是 UTF-8 无 BOM + CRLF（.ps1 通常要 BOM，但这个
仓库的 pack-share.ps1 是无 BOM 的，保持一致）。
"""
import io
import sys

P = r"D:\ARTEX\pack-share.ps1"

raw = open(P, "rb").read()
had_bom = raw[:3] == b"\xef\xbb\xbf"
crlf = b"\r\n" in raw
s = raw.decode("utf-8-sig")
n = s.count("\r\n")
if n == 0:
    s = s.replace("\n", "\r\n")

print("  原文件: %d 字节, BOM=%s, CRLF=%d 行" % (len(raw), had_bom, n))

changes = []


def rep(old, new, label):
    global s
    if old not in s:
        print("  ! 未命中: %s" % label)
        return False
    s = s.replace(old, new, 1)
    changes.append(label)
    print("  ✓ %s" % label)
    return True


# ── 1. 删 $License 参数 ─────────────────────────────────────────────
rep(
    '    [string]$License = "",         # 启动授权码（空 = 包里留空，买家自己填）\r\n',
    '',
    '删 $License 参数',
)

# ── 2. config.json 里的授权注释 ─────────────────────────────────────
rep(
    '  # 授权不走 config：见包根的 license.dat（由 -License 参数写入，或签发给买家后自行复制）。\r\n',
    '  # 0.3.63 起不再需要授权：没有 license.dat，也不需要 license_key。\r\n',
    '改 config.json 授权注释',
)

# ── 3. 删 license.dat 生成块 ────────────────────────────────────────
old_block = '''  # 授权文件：-License 给了就生成 license.dat 到包根（买家复制即可用）；
  # 不给则包里没有，买家启动时会被授权闸拦住并提示找你要文件。
  if ($License) {
    $lic = @"
  # ARTEX 授权文件
  # 客户: (由分发者签发)
  # 到期: (见签发记录)
  #
  # 请勿修改下面这一行
  $License
  "@
    # 统一成 CRLF + 无 BOM：程序按行解析，BOM 会让第一行变成乱码行
    $lic = $lic.Replace("`r`n","`n").Replace("`n","`r`n")
    [System.IO.File]::WriteAllText("$Out\\license.dat", $lic, (New-Object System.Text.UTF8Encoding($false)))
    Ok "  已写入 license.dat（$License）"
  } else {
    Write-Host "     （未指定 -License：包里不含 license.dat，买家需自行放入）"
  }

'''
old_block = old_block.replace("\n", "\r\n")
rep(
    old_block,
    '  # 0.3.63 起不生成 license.dat：授权已取消，任何机器直接可用。\r\n\r\n',
    '删 license.dat 生成块',
)

# ── 4. start.bat 里的授权失败检测 ───────────────────────────────────
# 先看原文长什么样
import re
m = re.search(
    r'(if exist "%~dp0授权失败\.txt" \(.*?\r\n\)\r\n)',
    s, re.S)
if m:
    seg = m.group(1)
    rep(seg, '', '删 start.bat 授权失败检测 (%d 字符)' % len(seg))
else:
    print("  ? start.bat 授权检测段落没匹配到，需手工看")

# ── 5. 包说明里的 license.dat 行 ────────────────────────────────────
rep(
    '  license.dat  授权文件\r\n',
    '',
    '删包说明里的 license.dat',
)

# ── 6. 备份说明 ─────────────────────────────────────────────────────
rep(
    '里有 config.json / jwt.key / license.dat 的备份。',
    '里有 config.json / jwt.key 的备份。',
    '改备份说明',
)

out = s.encode("utf-8")
if had_bom:
    out = b"\xef\xbb\xbf" + out
open(P, "wb").write(out)

print()
print("  改了 %d 处，写回 %d 字节（BOM=%s）" % (len(changes), len(out), had_bom))

# 语法检查
import subprocess
r = subprocess.run(
    ["powershell", "-NoProfile", "-Command",
     "$null = [System.Management.Automation.PSParser]::Tokenize((Get-Content -Raw '%s'), [ref]$null); 'SYNTAX_OK'" % P],
    capture_output=True)
o = r.stdout.decode("utf-8", "replace").strip()
print("  语法检查: %s" % ("通过" if "SYNTAX_OK" in o else "失败 " + o[:200]))
sys.exit(0 if "SYNTAX_OK" in o else 1)
