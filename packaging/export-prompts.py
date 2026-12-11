#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""导出全部 agent 的当前 prompt 到一个 JSON，供推到远端。"""
import io
import json
import os
import subprocess
import sys

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
CFG = os.path.join(ROOT, "config.json")

cfg = json.load(io.open(CFG, encoding="utf-8-sig"))
env = dict(os.environ,
           PGPASSWORD=cfg["database"]["password"],
           PGCLIENTENCODING="UTF8")
port = str(cfg["database"].get("port", 15433))

sql = ("select json_object_agg(a.key, p.template_text) from agents a "
       "join agent_prompts p on p.id = a.current_prompt_id")
p = subprocess.run(
    [PSQL, "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "artex",
     "-t", "-A", "-q"],
    input=sql.encode(), capture_output=True, env=env)
if p.returncode != 0:
    print("PSQL 失败: %s" % p.stderr.decode("utf-8", "replace")[:300])
    sys.exit(1)

data = json.loads(p.stdout.decode("utf-8"))
out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    os.environ.get("TEMP", "/tmp"), "prompts63.json")

print("  导出 %d 个 agent" % len(data))
bad = [k for k, v in data.items() if "收尾必须有正文" not in (v or "")]
print("  含收尾要求: %d/%d" % (len(data) - len(bad), len(data)))
if bad:
    print("  缺: %s" % ", ".join(bad))
for k in sorted(data):
    print("    %-18s %6d 字符" % (k, len(data[k] or "")))

io.open(out, "w", encoding="utf-8").write(json.dumps(data, ensure_ascii=False))
print("  已写 %s (%.0f KB)" % (out, os.path.getsize(out) / 1024.0))
