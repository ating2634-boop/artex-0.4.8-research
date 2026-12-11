#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 planner / worker / mainagent 补「收尾必须有正文」的硬要求。

问题（2026-10-31 实测）：
  全库 26 次「终态 completed 但无文字总结」的轮次，26 次都是「前面有 thinking、
  正文为空」——命中率 100%，是必然而非偶发。

  典型一轮：planner 执行 9 回合、输入 787750 token、输出 12642、耗时 3m17s，
  模型把结论全写在 thinking 里（“大量新进展。总结新发现：”），正文一个字符没出，
  于是 harness 的 asst.Text() == ""，ARTEX 的 capture.go:144 判定成
  「无文字总结」，看板只剩一行灰字。

  thinking 在 UI 里是折叠的（标记“· 含推理”），用户根本看不到，等于这轮白跑。

修法：只改 prompt，不动代码。要求每轮结束前必须用 1-3 句正文说明做了什么。
不改 thinking 兜底——thinking 里有大量内部独白（“Hmm, let me check…”），
摘出来给用户看反而更乱，而且会让模型更不认真写正文。
"""
import io
import json
import os
import subprocess
import sys

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
CFG = os.path.join(ROOT, "config.json")

BLOCK = """
━━ 收尾必须有正文（thinking 不算）━━
本轮结束前，**必须用 1-3 句自然语言写出正文**，说明：这轮判断了什么、做了什么、
为什么这么做。没有正文的收尾视为无效：

  - 用户看板上 thinking 是折叠的（只显示“· 含推理”），**你推理里写的东西用户看不到**
  - 正文为空时，看板会显示「终态 completed：模型正常结束了本轮，但没有留下文字总结」，
    等于这一轮对使用者完全不可读
  - **只调工具不写正文是最常见的问题**：调完 add_intent / record_fact / Bash 就收尾，
    却不解释判断依据 —— 这是要避免的

**不要**把“总结新发现：”这类标题写在 thinking 里然后就结束；标题和内容都要落在正文。
正文简短即可，一两句话说清「做了什么、结论是什么、下一步是什么」就够了。
"""


def psql(sql):
    cfg = json.load(io.open(CFG, encoding="utf-8-sig"))
    env = dict(os.environ,
               PGPASSWORD=cfg["database"]["password"],
               PGCLIENTENCODING="UTF8")
    port = str(cfg["database"].get("port", 15433))
    p = subprocess.run(
        [PSQL, "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "artex",
         "-t", "-A", "-q", "-v", "ON_ERROR_STOP=1"],
        input=sql.encode("utf-8"), capture_output=True, env=env)
    if p.returncode != 0:
        raise RuntimeError(p.stderr.decode("utf-8", "replace"))
    return p.stdout.decode("utf-8", "replace")


def get(k):
    out = psql("SELECT p.version, p.template_text "
               "FROM agents a JOIN agent_prompts p ON p.id = a.current_prompt_id "
               "WHERE a.key = '%s'" % k).strip()
    if not out:
        return None
    ver, text = out.split("|", 1)
    return int(ver), text


def put(k, text, note):
    lit = lambda s: "'" + s.replace("'", "''") + "'"
    psql("""
WITH ins AS (
  INSERT INTO agent_prompts (agent_id, version, template_text, note, updated_by)
  SELECT a.id,
         (SELECT COALESCE(MAX(version),0)+1 FROM agent_prompts WHERE agent_id=a.id),
         %s, %s, 'patch-must-write-body'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(k), lit(k)))


def main():
    print("补「收尾必须有正文」")
    print()
    for k in ("planner", "worker", "worker.intranet", "mainagent"):
        row = get(k)
        if row is None:
            print("  ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "收尾必须有正文" in text:
            print("  - %-16s 已含（v%d）" % (k, ver))
            continue
        new_text = text.rstrip() + "\n" + BLOCK
        put(k, new_text, "补收尾正文硬要求（26/26 空总结事故）")
        row2 = get(k)
        print("  ✓ %-16s v%-3d → v%-3d  %d → %d 字符"
              % (k, ver, row2[0], len(text), len(row2[1])))

    print()
    print("最终状态：")
    for k in ("planner", "worker", "worker.intranet", "mainagent"):
        row = get(k)
        if row:
            print("  %-16s v%-3d  收尾正文=%s  %d 字符"
                  % (k, row[0], "有" if "收尾必须有正文" in row[1] else "无", len(row[1])))


if __name__ == "__main__":
    sys.exit(main())
