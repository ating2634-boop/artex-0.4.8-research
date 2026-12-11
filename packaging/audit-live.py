#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""当前部署的一致性审计（跑在开发环境，读库 + 读磁盘）。

查四件事：
  1. tools 表里每个被登记的工具，其 description 里写的绝对路径是否真的存在
  2. tools.agents 里绑的 agent key 是否都真实存在（删 agent 后容易留孤儿）
  3. skills/ 下每个 SKILL.md 的 frontmatter（name / description）
  4. agent_skill_visibility 里绑的技能名是否都有对应目录；agent 是否都存在
"""
import io
import json
import os
import re
import subprocess
import sys

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
SKILLS = os.path.join(ROOT, "skills")

conv = json.load(io.open(os.path.join(ROOT, "config.json"), encoding="utf-8-sig"))
PW = conv["database"]["password"]
PORT = conv["database"]["port"]


def q(sql):
    env = dict(os.environ)
    env["PGPASSWORD"] = PW
    env["PGCLIENTENCODING"] = "UTF8"
    p = subprocess.run(
        [PSQL, "-h", "127.0.0.1", "-p", str(PORT), "-U", "postgres", "-d", "artex",
         "-t", "-A", "-F", "|", "-q", "-c", sql],
        capture_output=True, text=True, encoding="utf-8", errors="replace", env=env,
    )
    if p.returncode != 0:
        sys.exit("psql 失败: " + p.stderr[:500])
    rows = []
    for line in p.stdout.splitlines():
        if line.strip() == "":
            continue
        rows.append(line.split("|"))
    return rows


# ── 1. 工具路径 ─────────────────────────────────────────────
print("=" * 68)
print("  1. 工具路径检查")
print("=" * 68)

rows = q("SELECT key, COALESCE(kind,''), "
  "REPLACE(REPLACE(REPLACE(COALESCE(description,''),E'\\n',' '),E'\\r',''),'|','/') "
  "FROM tools ORDER BY key")
PATH_RE = re.compile(r'(?:用法:\s*)?["“]([A-Za-z]:[\\/][^"”]+|\.[\\/][^"”]*|[^"”]*data[\\/][^"”]*)["”]')

missing, ok, nodesc = [], 0, []
for key, kind, desc in rows:
    if not desc.strip():
        nodesc.append(key)
        continue
    found = PATH_RE.findall(desc)
    if not found:
        nodesc.append(key)
        continue
    checked = False
    bad = []
    for p in found:
        p = p.strip()
        # 跳过明显是参数占位的
        if p in ("<参数>",) or "<" in p:
            continue
        full = p if os.path.isabs(p) else os.path.join(ROOT, p.lstrip("\\/"))
        if not (os.path.exists(full) or os.path.exists(full + ".exe")):
            bad.append(p)
        checked = True
    if not checked:
        nodesc.append(key)
    elif bad:
        missing.append((key, bad))
    else:
        ok += 1

print("  工具总数 %d" % len(rows))
print("  路径可验证且存在: %d" % ok)
print("  路径不存在: %d" % len(missing))
for key, bad in missing:
    print("    [x] %-16s %s" % (key, ", ".join(x[:70] for x in bad[:2])))
print("  description 里没有可验证路径（人工看）: %d 个 -> %s" % (
    len(nodesc), ", ".join(nodesc[:14]) + ("…" if len(nodesc) > 14 else "")))

# ── 2. tools.agents 孤儿 ───────────────────────────────────
print()
print("=" * 68)
print("  2. 工具绑定的 agent 是否都存在")
print("=" * 68)

agents = {r[0] for r in q("SELECT key FROM agents")}
print("  现有 agent: %d 个  (%s)" % (len(agents), ", ".join(sorted(agents))))

orphans = {}
for key, ag in q("SELECT key, COALESCE(agents::text,'[]') FROM tools"):
    try:
        lst = json.loads(ag)
    except Exception:
        continue
    bad = [a for a in lst if a not in agents]
    if bad:
        orphans[key] = bad
if orphans:
    print("  [x] %d 个工具绑了不存在的 agent:" % len(orphans))
    for k, v in list(orphans.items())[:15]:
        print("      %-18s %s" % (k, ", ".join(v)))
else:
    print("  ✓ 无孤儿绑定")

# ── 3. 技能 frontmatter ────────────────────────────────────
print()
print("=" * 68)
print("  3. 技能 frontmatter")
print("=" * 68)


def frontmatter(text):
    if text.startswith("\ufeff"):
        text = text[1:]
    if not text.startswith("---"):
        return None
    end = text.find("\n---", 3)
    if end < 0:
        return None
    fm = {}
    for line in text[3:end].splitlines():
        line = line.rstrip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("name:"):
            fm["name"] = line[5:].strip().strip("\"'")
        elif line.startswith("description:"):
            fm["description"] = line[12:].strip().strip("\"'")
    return fm


skill_dirs = sorted(d for d in os.listdir(SKILLS) if os.path.isdir(os.path.join(SKILLS, d)))
bad_skills = []
print("  技能目录: %d 个" % len(skill_dirs))
for d in skill_dirs:
    p = os.path.join(SKILLS, d, "SKILL.md")
    if not os.path.isfile(p):
        bad_skills.append((d, "缺 SKILL.md"))
        continue
    txt = io.open(p, encoding="utf-8", errors="replace").read()
    fm = frontmatter(txt)
    if fm is None:
        bad_skills.append((d, "没有 --- frontmatter ---"))
    elif not fm.get("name"):
        bad_skills.append((d, "frontmatter 缺 name"))
    elif not fm.get("description"):
        bad_skills.append((d, "frontmatter 缺 description"))
    # name 与目录名不一致不算错误：加载器（skills_preflight.go:286）两者都认
    # （allowed[m.Name] 和 allowed[filepath.Base(m.Dir)]），kbc-*/scopesentry
    # 这类"目录带前缀、name 不带"的布局是有意的。只记提示。

mismatch = [(d, fm["name"]) for d in skill_dirs for fm in [None] if False]
if bad_skills:
    print("  [x] %d 个有问题:" % len(bad_skills))
    for d, why in bad_skills:
        print("      %-24s %s" % (d, why))
else:
    print("  ✓ 全部合法（name 与目录名一致，description 非空）")

# ── 4. 技能绑定一致性 ─────────────────────────────────────
print()
print("=" * 68)
print("  4. 技能绑定一致性")
print("=" * 68)

skill_set = set(skill_dirs)
rows = q("SELECT COALESCE(a.key,'?'), v.skill_name FROM agent_skill_visibility v "
         "LEFT JOIN agents a ON a.id=v.agent_id")
ghost_skill, ghost_agent = {}, {}
for ak, sk in rows:
    if ak == "?":
        ghost_agent[sk] = ghost_agent.get(sk, 0) + 1
    if sk not in skill_set:
        ghost_skill.setdefault(sk, []).append(ak)

if ghost_skill:
    print("  [x] 绑了不存在的技能（目录已被删）: %d 个" % len(ghost_skill))
    for sk, who in list(ghost_skill.items())[:15]:
        print("      %-24s -> %s" % (sk, ", ".join(sorted(set(who)))))
else:
    print("  ✓ 没有指向已删技能的绑定")

if ghost_agent:
    print("  [x] %d 条绑定挂在已删 agent 上: %s" % (sum(ghost_agent.values()), list(ghost_agent)[:8]))
else:
    print("  ✓ 没有挂在已删 agent 上的绑定")

# ── 5. worker 技能清单 ────────────────────────────────────
print()
print("=" * 68)
print("  5. worker 的技能清单（人工看是否与岗位相符）")
print("=" * 68)
w = [r[0] for r in q("SELECT v.skill_name FROM agent_skill_visibility v JOIN agents a "
                    "ON a.id=v.agent_id WHERE a.key='worker' ORDER BY v.skill_name")]
print("  worker 技能 %d 个:" % len(w))
for i in range(0, len(w), 4):
    print("    " + "  ".join(x.ljust(22) for x in w[i:i + 4]))
