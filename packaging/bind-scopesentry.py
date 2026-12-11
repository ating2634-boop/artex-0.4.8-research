#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把 ScopeSentry MCP 绑给需要的 agent，并在 prompt 里给一段使用指引。

现状（2026-10-31）：
  mcp_servers 里 ScopeSentry(id=1) 已配好 url + X-API-Key，17 个工具能列出来，
  但 agent_visibility 里只有 resource_id=2（browser）的绑定，没有任何 agent 绑
  ScopeSentry —— 也就是说 agent 的装配阶段根本不会去连它，工具看不到更调不了。

  prompt 里也一句没提。所以就算绑了，agent 不知道"有这么一个数据源"也不会用。

这个脚本做两件事：
  1. 给需要外部资产面的 agent 插 agent_visibility(resource_kind='mcp', resource_id=1)
  2. 给它们的 prompt 追加一段「什么时候查 ScopeSentry、怎么查」

绑给谁：
  worker / worker.intranet  打点主力，开局要看这个目标历史上扫过什么
  exploit                   利用阶段查资产详情
  pentest                   独立跑全链，自己测绘
  planner                   派活前判断攻击面
  mainagent                 人机接口，用户说"扫一下"时能落地

不绑：goals（不碰工具）、kb_curator（管知识库）、payout_analyst / retester /
      verifier（各有专职，不负责测绘）。
"""
import io
import json
import os
import subprocess
import sys

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
CFG = os.path.join(ROOT, "config.json")

SS_NAME = "ScopeSentry"

TARGET_AGENTS = ["worker", "worker.intranet", "exploit", "pentest", "planner", "mainagent"]

BLOCK = """
━━ 外部资产面：ScopeSentry ━━
平台接了 ScopeSentry（资产测绘系统），它的扫描结果通过 MCP 工具 `mcp__ScopeSentry__*` 直接可查。
**开局先看一眼这里有什么**，比自己从零探一遍快得多：

  - `list_projects` / `list_projects_data`   有哪些项目、项目里包含哪些根域
  - `list_assets`                            按类型拉资产（subdomain / asset / vulnerability）
  - `get_asset_detail`                       某个资产的详情（端口、指纹、标题）
  - `count_assets`                           只要数量（判断规模）
  - `list_nodes`                             测绘节点是否在线（离线时新任务派不出去）
  - `list_tasks` / `get_task`                历史扫描任务与进度

**什么时候查**：
  - 拿到一个新目标 → 先 `list_projects` 看有没有现成的测绘结果，命中就省掉一轮子域枚举
  - 要判断"这个 C 段还有多少资产没打" → `list_assets` + `count_assets`
  - 需要派新的测绘任务 → `create_scan_task`（先 `list_scan_templates` 选模板，
    再 `list_nodes` 确认有在线节点）

**注意**：
  - 工具名带 `mcp__ScopeSentry__` 前缀，参数用 JSON。查不到东西就如实说「ScopeSentry
    里没有这个目标的记录」，别把空结果当成"目标没有资产"。
  - 它是**外部数据源**，不是本地知识库：本地 POC 用 `kb_search`，历史测绘用这里。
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


def get_prompt(k):
    out = psql("SELECT p.version, p.template_text "
               "FROM agents a JOIN agent_prompts p ON p.id = a.current_prompt_id "
               "WHERE a.key = '%s'" % k).strip()
    if not out:
        return None
    ver, text = out.split("|", 1)
    return int(ver), text


def put_prompt(k, text, note):
    lit = lambda s: "'" + s.replace("'", "''") + "'"
    psql("""
WITH ins AS (
  INSERT INTO agent_prompts (agent_id, version, template_text, note, updated_by)
  SELECT a.id,
         (SELECT COALESCE(MAX(version),0)+1 FROM agent_prompts WHERE agent_id=a.id),
         %s, %s, 'bind-scopesentry-mcp'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(k), lit(k)))


def bind(k, server_id, enabled=True):
    """插一条 agent_visibility；已存在就改 enabled。"""
    sql = """
INSERT INTO agent_visibility (agent_id, resource_kind, resource_id, mcp_tool_name, enabled)
SELECT a.id, 'mcp', %d, '', %s FROM agents a WHERE a.key = '%s'
ON CONFLICT DO NOTHING;
""" % (server_id, "true" if enabled else "false", k)
    psql(sql)


def main():
    # 取 ScopeSentry 的 server id
    sid = psql("SELECT id FROM mcp_servers WHERE name = '%s'" % SS_NAME).strip()
    if not sid:
        print("  ✗ mcp_servers 里没有 %s，先配好数据源" % SS_NAME)
        return 1
    sid = int(sid)
    print("ScopeSentry 的 mcp_servers.id = %d" % sid)
    print()

    print("── 1. 绑定可见性 ──")
    for k in TARGET_AGENTS:
        have = psql(
            "SELECT count(*) FROM agent_visibility v JOIN agents a ON a.id=v.agent_id "
            "WHERE a.key='%s' AND v.resource_kind='mcp' AND v.resource_id=%d" % (k, sid)).strip()
        if have and int(have) > 0:
            print("  - %-16s 已绑定" % k)
            continue
        bind(k, sid)
        print("  ✓ %-16s 已绑定" % k)

    print()
    print("── 2. prompt 加使用指引 ──")
    for k in TARGET_AGENTS:
        row = get_prompt(k)
        if row is None:
            print("  ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "ScopeSentry" in text:
            print("  - %-16s 已提过（v%d）" % (k, ver))
            continue
        new_text = text.rstrip() + "\n" + BLOCK
        put_prompt(k, new_text, "接入 ScopeSentry 外部资产面（MCP）")
        row2 = get_prompt(k)
        print("  ✓ %-16s v%-3d → v%-3d  %d → %d 字符"
              % (k, ver, row2[0], len(text), len(row2[1])))

    print()
    print("── 最终状态 ──")
    print(psql("""
SELECT a.key || ' | mcp=' || COALESCE(string_agg(m.name, ',') FILTER (WHERE m.name IS NOT NULL), '(无)')
FROM agents a
LEFT JOIN agent_visibility v ON v.agent_id = a.id AND v.resource_kind = 'mcp'
LEFT JOIN mcp_servers m ON m.id = v.resource_id
WHERE a.key IN ('worker','worker.intranet','exploit','pentest','planner','mainagent','verifier')
GROUP BY a.key ORDER BY a.key;"""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
