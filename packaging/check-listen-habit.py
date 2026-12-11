#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""检查各 agent 的 prompt 里有没有"测试服务绑 0.0.0.0"的隐患。

实测事故：agent 跑渗透测试时会起几十个 python 靶场/OOB 服务，全部
`bind(('0.0.0.0', port))`，测试结束也不关。两个月攒了 70+ 个对公网开放、
无鉴权的监听端口。根因是 prompt 里没有任何"监听该绑哪里、用完要清"的要求。
"""
import io
import json
import os
import subprocess

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
cfg = json.load(io.open(os.path.join(ROOT, "config.json"), encoding="utf-8-sig"))
env = dict(os.environ, PGPASSWORD=cfg["database"]["password"], PGCLIENTENCODING="UTF8")
port = str(cfg["database"].get("port", 15433))


def psql(sql):
    p = subprocess.run(
        [PSQL, "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "artex",
         "-t", "-A", "-q"],
        input=sql.encode("utf-8"), capture_output=True, env=env)
    if p.returncode != 0:
        return "ERR: " + p.stderr.decode("utf-8", "replace")[:200]
    return p.stdout.decode("utf-8", "replace")


sql = ("select json_object_agg(a.key, p.template_text) from agents a "
       "join agent_prompts p on p.id = a.current_prompt_id")
data = json.loads(psql(sql) or "{}")

print("  %-18s %-6s %-8s %-10s %-8s" % ("agent", "版本", "0.0.0.0", "127.0.0.1", "清理要求"))
print("  " + "-" * 60)

for k in sorted(data):
    t = data.get(k) or ""
    has_any = "0.0.0.0" in t
    has_lo = "127.0.0.1" in t
    has_clean = ("清理" in t or "关闭" in t or "杀掉" in t) and ("监听" in t or "服务" in t)
    print("  %-18s %-6s %-8s %-10s %-8s" % (
        k, "-", "有" if has_any else "-", "有" if has_lo else "-",
        "有" if has_clean else "-"))

print()
hit = [k for k in data if "0.0.0.0" in (data[k] or "")]
print("  提到 0.0.0.0 的 agent: %s" % (", ".join(hit) if hit else "无"))
