#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 worker / exploit / pentest 补「RCE 之后要落地 webshell」的收尾要求。

起因：2026-10-31 用户报「webshell 完成了但 WebShell 管理里空」。
查下来 goal 6470「拿到WebShell」被 planner 标成 met，证据是一条 fact：
「sub2api 备份恢复→psql 客户端命令注入 RCE 成立」。

也就是说 agent 把「RCE 能执行命令」当成了「拿到 WebShell」。语义上不是一回事：

  RCE       打一次执行一次，目标重启/补丁后失效
  WebShell  持久化入口，能反复调用、传文件、跑多步

而 register_session 只认 webshell 协议（php/jsp/aspx/phpxor/phpenc/jspenc），
RCE 这种一次性执行通道根本没有登记入口 —— 于是 sessions 表永远 0 行，
「WebShell 管理」页永远是空的。

这个脚本补的是行为侧：要求 agent 在 RCE 之后**主动把执行能力固化成 webshell**，
固化不了就老实写清为什么（Go/Python 单体、无写权限、WAF…），别当据点。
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
━━ RCE 之后别停在「能执行命令」━━
命令注入 / 代码执行 / 反序列化 验证成功后，**「能执行一次命令」不是终点**。
那不是 WebShell —— 「WebShell 管理」页面里不会有任何东西，下一轮 worker
还得从头再打一遍，等于这条链只活一次。

**真正的收尾是把它固化成可反复调用的入口**：

  ① 用这条 RCE 往目标写一个 webshell（php / jsp / aspx，最简一句话马即可）
  ② `register_session` 登记它（url + lang + password）
  ③ `session_exec` 实测一条命令，确认连通

**写不进去怎么办**（目标是 Go/Python/Node 单体、web 根只读、被 WAF 拦）：
  - 在 fact 里写清「RCE 成立，但没有可落地的 webshell 面」+ 实测证据，
    并说明具体原因（什么语言写的、哪个路径不可写、什么拦截返回）
  - 这条 RCE 就按**一次性执行通道**处理，别当据点登记
  - 明确写出这条链的持久化上限，让 planner 判断是继续深挖还是换方向

**判定口径**：
  - `register_session` 成功返回 session_id → 才算「拿到 WebShell」
  - 只有 RCE 能执行命令、没有登记会话 → 是「拿到命令执行能力」，不是 WebShell
  - 写 fact / 标 goal 时用这个口径，别把两者混为一谈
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
         %s, %s, 'patch-rce-to-webshell'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(k), lit(k)))


def main():
    print("补「RCE → webshell 固化」收尾要求")
    print()
    for k in ("worker", "worker.intranet", "exploit", "pentest"):
        row = get(k)
        if row is None:
            print("  ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "RCE 之后别停在" in text:
            print("  - %-16s 已含（v%d）" % (k, ver))
            continue
        new_text = text.rstrip() + "\n" + BLOCK
        put(k, new_text, "补 RCE→webshell 固化要求（webshell 管理为空事故）")
        row2 = get(k)
        print("  ✓ %-16s v%-3d → v%-3d  %d → %d 字符"
              % (k, ver, row2[0], len(text), len(row2[1])))

    print()
    print("最终状态：")
    for k in ("worker", "worker.intranet", "exploit", "pentest"):
        row = get(k)
        if row:
            has_rce = "RCE 之后别停在" in row[1]
            n = row[1].count("register_session")
            print("  %-16s v%-3d  RCE固化=%s  register_session %d 次  %d 字符"
                  % (k, row[0], "有" if has_rce else "无", n, len(row[1])))


if __name__ == "__main__":
    sys.exit(main())
