#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给执行类 agent 补「测试服务规范」——监听地址、端口、清理、口令不上命令行。

事故背景（2026-11-01 实测）：
  一台公网 VPS 上 ARTEX 跑了两个月，攒下 70+ 个对公网开放的监听端口：
    :53 :4444 :7001 :8888 :9000 :1099 :1389  ← 同一个 srv.py 开的
    :19090~:19099 一堆 oob.py
    :18096 :18097 :18080 :8099 :9599 :9600 ...
  全是 agent 用 python 起的靶场/OOB 服务，代码里 `bind(('0.0.0.0', port))`，
  无鉴权，测完不关。攻击者扫到就能用（日志里确实有外部 IP 在访问）。

  同时 /tmp 里堆了几万个 `_xxx.py` 脚本，还有把 VPS 口令明文写在命令行里的
  情况 —— ps 一查就是明文。

根因：14 个 agent 的 prompt 里**没有任何一条**关于监听绑定、端口规划、
清理、口令传递的约束。agent 只知道"要把活干完"。

本脚本给执行类 agent 追加一段规范。
"""
import io
import json
import os
import subprocess
import sys

ROOT = r"D:\ARTEX"
PSQL = os.path.join(ROOT, "pgsql", "bin", "psql.exe")
cfg = json.load(io.open(os.path.join(ROOT, "config.json"), encoding="utf-8-sig"))
env = dict(os.environ, PGPASSWORD=cfg["database"]["password"], PGCLIENTENCODING="UTF8")
port = str(cfg["database"].get("port", 15433))

# 会起服务的 agent
TARGETS = ["worker", "worker.intranet", "exploit", "pentest", "mainagent",
           "avevasion", "cloud", "auto"]

BLOCK = """
━━ 测试服务规范（监听地址 / 端口 / 清理）━━
你在这台机器上起的**任何**监听服务（python http.server、socat、nc -l、
临时 DNS、OOB 回连端、HTTP logger 等），默认会绑 `0.0.0.0` 直接暴露到公网。
公网 VPS 上这类端口会被扫描器在几小时内发现并滥用。遵守以下四条：

**1. 默认只绑回环**
除非目标必须从外部回连（OOB / SSRF 回调 / 反弹 shell），一律绑 `127.0.0.1`：
```python
s.bind(('127.0.0.1', 18080))     # 对
s.bind(('0.0.0.0', 18080))       # 错，除非确实需要外部回连
```
需要外部回连时，在代码注释里写明"这条必须对外，因为 XXX 要打回来"。

**2. 端口要登记，不要随手pick**
对外回连端口在 fact 里记一条：端口号 / 用途 / 哪个意图在用 / 计划何时关。
同一任务不要为每个小实验都开一个新端口，复用同一个监听。

**3. 测完立刻关**
一个探测动作做完（拿到回连、确认 SSRF 打不通、OOB 收到包），
就把对应监听关掉。**不要留到任务结束**。能用一次性监听就不要常驻。
收尾阶段检查一次 `ss -lntp | grep -v '127.0.0.1'`，把自己起的东西清干净。

**4. 口令不要写在命令行里**
命令行的完整内容会出现在 `ps`、bash history、以及进程列表里，
任何能登机器的人都能看到。密码/密钥用这些方式传：
```bash
# 好：从环境变量或文件读
PGPASSWORD="$PG_PASS" psql ...
mysql --defaults-extra-file=/root/.my.cnf ...
curl -H "Authorization: Bearer $TOKEN" ...

# 差：明文写进命令行（ps 可见，也会进 history）
curl -u admin:P@ssw0rd http://target/
sshpass -p 'P@ssw0rd' ssh user@host
```
必须用临时文件时，用完立刻 `shred -u` 或 `rm -f`。

这些约束不影响你把活干成，只是别把测试环境变成别人的跳板。
"""


def psql(sql):
    p = subprocess.run(
        [PSQL, "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "artex",
         "-t", "-A", "-q", "-v", "ON_ERROR_STOP=1"],
        input=sql.encode("utf-8"), capture_output=True, env=env)
    if p.returncode != 0:
        raise RuntimeError(p.stderr.decode("utf-8", "replace")[:300])
    return p.stdout.decode("utf-8", "replace")


def get(k):
    out = psql("SELECT p.version || chr(9) || p.template_text "
               "FROM agents a JOIN agent_prompts p ON p.id = a.current_prompt_id "
               "WHERE a.key = '%s'" % k).strip()
    if not out:
        return None
    ver, text = out.split("\t", 1)
    return int(ver), text


def put(k, text, note):
    lit = lambda s: "'" + s.replace("'", "''") + "'"
    psql("""
WITH ins AS (
  INSERT INTO agent_prompts (agent_id, version, template_text, note, updated_by)
  SELECT a.id,
         (SELECT COALESCE(MAX(version),0)+1 FROM agent_prompts WHERE agent_id=a.id),
         %s, %s, 'patch-listen-habit'
  FROM agents a WHERE a.key = %s
  RETURNING id
)
UPDATE agents SET current_prompt_id = (SELECT id FROM ins), updated_at = now()
WHERE key = %s;
""" % (lit(text), lit(note), lit(k), lit(k)))


def main():
    print("  给执行类 agent 补测试服务规范")
    print()
    done = 0
    for k in TARGETS:
        row = get(k)
        if row is None:
            print("    ! %-16s 没有 prompt" % k)
            continue
        ver, text = row
        if "测试服务规范" in text:
            print("    - %-16s 已含（v%d）" % (k, ver))
            continue
        put(k, text.rstrip() + "\n" + BLOCK, "补测试服务规范（监听/端口/清理/口令）")
        r2 = get(k)
        print("    ✓ %-16s v%-3d → v%-3d   %d → %d 字符"
              % (k, ver, r2[0], len(text), len(r2[1])))
        done += 1

    print()
    print("  共更新 %d 个 agent" % done)
    return 0


if __name__ == "__main__":
    sys.exit(main())
