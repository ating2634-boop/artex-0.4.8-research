#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 prompt 补「什么时候自己建 ScopeSentry 项目」。

现状：prompt 里提了 create_scan_task，但一句没提 create_project。
而 create_scan_task 必填 node，扫描目标是靠 project 圈定的 —— 没有项目就
没有目标范围，agent 想扫也扫不起来，只能干看。

create_project(name, target) 是幂等的（同名会替换资产范围），适合让 agent 自己建。
但要给边界，否则容易在 ScopeSentry 里堆一堆垃圾项目。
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
**要扫的新目标没有对应项目时，先建一个**：

```
create_project(name="<简短标识，如 cc-v6x8>", target="cc.v6x8.com")
  → 返回项目 id；同名已存在时会替换该项目的资产范围（幂等，可重复调）
  可选：template（扫描模板 id）、node（指定节点）、tag、ignore（排除规则）
```

**建之前必须**：
  - 先 `list_projects` 看有没有覆盖同一目标的现成项目（同名/同根域）→ 有就复用，别重复建
  - `target` 只能是**本次任务的授权目标**（任务 goal / scope 里的域名或 IP 段），
    不能拿"扫描行为"当目标，也不能把无关资产塞进来

**不要做的事**：
  - 一个目标建多个项目（用同名覆盖，别每次换名字）
  - 为了"试试工具"建空项目（没 target 的 create_project 会失败，别浪费轮次）
  - 任务结束时留着只跑了一半的垃圾项目（要么扫完，要么在 fact 里写清为什么没扫完）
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
         %s, %s, 'patch-scopesentry-create-project'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(k), lit(k)))


def main():
    print("补 create_project 用法")
    print()
    for k in ("worker", "worker.intranet", "exploit", "pentest", "planner", "mainagent"):
        row = get(k)
        if row is None:
            print("  ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "create_project" in text:
            print("  - %-16s 已含（v%d）" % (k, ver))
            continue
        new_text = text.rstrip() + "\n" + BLOCK
        put(k, new_text, "补 ScopeSentry create_project 用法")
        row2 = get(k)
        print("  ✓ %-16s v%-3d → v%-3d  %d → %d 字符"
              % (k, ver, row2[0], len(text), len(row2[1])))

    print()
    print("最终：")
    for k in ("worker", "worker.intranet", "exploit", "pentest", "planner", "mainagent"):
        row = get(k)
        if row:
            print("  %-16s v%-3d  create_project=%s  create_scan_task=%s  %d 字符"
                  % (k, row[0],
                     "有" if "create_project" in row[1] else "无",
                     "有" if "create_scan_task" in row[1] else "无",
                     len(row[1])))


if __name__ == "__main__":
    sys.exit(main())
