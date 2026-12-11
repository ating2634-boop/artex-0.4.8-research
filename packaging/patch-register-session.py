#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 worker / pentest / mainagent 的提示词补上「拿到入口必须登记」。

问题：2026-10-31 用户反馈「webshell 完成了但 WebShell 管理里没有」。
根因是 sessions 表 0 行 —— agent 从没调 register_session。

查代码确认：
  exploit / cloud / avevasion 的 prompt 有完整流程（生成→上传→登记→实测）
  worker / pentest / mainagent 完全没提这个工具
而 worker 恰恰是打点主力，webshell 大多由它落地，于是打完全程没登记。

这个脚本把同一段指引补进缺的那几个 agent。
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
━━ 拿到入口必须登记（不登记等于白打）━━
你打下来的任何**可用入口**都要在会话台账里登记，否则「WebShell 管理」页面看不到它、
后续 worker 也用不上，等于这一趟白跑：

  · webshell（php / phpcmd / jsp / aspx / phpxor）
  · 反弹 shell（有稳定回连的）
  · 数据库直连（能执行 SQL 的凭据）
  · 后门账号 / 伪造 token（能反复登录的）

**登记方式**：`register_session(url=完整地址, lang=..., password=口令 或 secret=key_b64)`
  - 平台自研加密马：先 `generate_webshell(lang=php|jsp)` 生成，它返回
    content / filename / key_b64；上传后用 `register_session(secret=key_b64)` 登记
  - 标准马：直接 `register_session(password=口令)`
  - 只作临时中转的，在 remark 里写明原因（否则后续 worker 会当成据点）

**登记完必须立刻用 `session_exec` 实测一条命令**，确认真的能连通再写事实。
连不上就在 fact 里写清失败原因，不要留一条假会话骗后续 worker。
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


def get(agent_key):
    out = psql("SELECT p.version, p.template_text "
               "FROM agents a JOIN agent_prompts p ON p.id = a.current_prompt_id "
               "WHERE a.key = '%s'" % agent_key).strip()
    if not out:
        return None
    ver, text = out.split("|", 1)
    return int(ver), text


def put(agent_key, text, note):
    lit = lambda s: "'" + s.replace("'", "''") + "'"
    psql("""
WITH ins AS (
  INSERT INTO agent_prompts (agent_id, version, template_text, note, updated_by)
  SELECT a.id,
         (SELECT COALESCE(MAX(version),0)+1 FROM agent_prompts WHERE agent_id=a.id),
         %s, %s, 'patch-register-session'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(agent_key), lit(agent_key)))


def main():
    print("给缺 register_session 指引的 agent 补提示词")
    print()
    targets = ("worker", "worker.intranet", "pentest", "mainagent")
    for k in targets:
        row = get(k)
        if row is None:
            print("  ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "register_session" in text:
            print("  - %-16s 已含（v%d）" % (k, ver))
            continue
        new_text = text.rstrip() + "\n" + BLOCK
        put(k, new_text, "补 register_session 登记指引（webshell 管理为空事故）")
        row2 = get(k)
        print("  ✓ %-16s v%-3d → v%-3d  %d → %d 字符"
              % (k, ver, row2[0], len(text), len(row2[1])))

    print()
    print("最终状态：")
    for k in ("worker", "worker.intranet", "exploit", "cloud", "avevasion",
              "pentest", "mainagent", "planner"):
        row = get(k)
        if row:
            n = row[1].count("register_session")
            print("  %-16s v%-3d  register_session %d 次  %d 字符"
                  % (k, row[0], n, len(row[1])))


if __name__ == "__main__":
    sys.exit(main())
