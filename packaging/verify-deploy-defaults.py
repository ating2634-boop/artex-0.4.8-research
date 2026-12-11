#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""验证 deploy-defaults 导出内容（不落地，直接查库比对）。

确认两点：
  1. 8 个执行类 agent 都带上了「测试服务规范」
  2. 14 个 agent 都带上了「收尾必须有正文」
  3. 破甲预设中文正常（不是 鑰佹潹 那种乱码）
"""
import io
import json
import os
import subprocess

ROOT = r"D:\ARTEX"
SQL = os.path.join(ROOT, "packaging", "export-deploy-config.sql")
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
cfg = json.load(io.open(os.path.join(ROOT, "config.json"), encoding="utf-8-sig"))
env = dict(os.environ, PGPASSWORD=cfg["database"]["password"], PGCLIENTENCODING="UTF8")
port = str(cfg["database"].get("port", 15433))

p = subprocess.run(
    [PSQL, "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "artex",
     "-t", "-A", "-q", "-f", SQL],
    capture_output=True, env=env)

if p.returncode != 0:
    print("  psql 失败: %s" % p.stderr.decode("utf-8", "replace")[:300])
    raise SystemExit(1)

raw = p.stdout
print("  导出字节数: %d (%.1f KB)" % (len(raw), len(raw) / 1024.0))

try:
    d = json.loads(raw.decode("utf-8-sig"))
except Exception as e:
    print("  ✗ JSON 解析失败: %s" % e)
    print("  前 200 字节: %r" % raw[:200])
    raise SystemExit(1)

aps = d.get("agent_prompts") or {}
print("  顶层键: %d 个 -> %s" % (len(d), ", ".join(d.keys())))
print("  agent_prompts: %d 个" % len(aps))

r1 = sorted(k for k in aps if "收尾必须有正文" in (aps[k] or ""))
r2 = sorted(k for k in aps if "测试服务规范" in (aps[k] or ""))
print()
print("  ① 收尾必须有正文: %d 个" % len(r1))
print("     %s" % (", ".join(r1) if r1 else "无"))
print("  ② 测试服务规范:   %d 个" % len(r2))
print("     %s" % (", ".join(r2) if r2 else "无"))

presets = [x.get("name") for x in (d.get("armor") or {}).get("presets") or []]
print()
print("  ③ 破甲预设（中文应正常）: %s" % (", ".join(presets[:4]) if presets else "无"))

bad = [p for p in presets if "\u9fa5" not in p and any(ord(c) > 0x3000 for c in p)]
# 简单判定：出现 "鑰" 这类 GBK 误解码字符就是坏的
garbled = [p for p in presets if any(c in p for c in "鑰佹潹棰勮")]
print("  ④ 乱码检查: %s" % ("✓ 正常" if not garbled else "✗ 有乱码 %s" % garbled))

print()
ok = len(r1) >= 14 and len(r2) >= 8 and not garbled
print("  结论: %s" % ("✓ 全部通过" if ok else "✗ 有问题"))
raise SystemExit(0 if ok else 1)
