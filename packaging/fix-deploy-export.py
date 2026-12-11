#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""修 pack-share.ps1 的 deploy-defaults 导出 —— 中文变乱码 + JSON 损坏。

现象（0.3.63 打包时发现）：
  Windows 包 app/data/deploy-defaults.json = 329 KB，Linux 包 = 268 KB，
  而且 Windows 那份 `json.load` 直接报错（line 1 column 4505: Expecting ','），
  破甲预设名 "老杨预设" 变成 "鑰佹潹棰勮" —— 典型的 UTF-8 字节被 GBK 解码。

根因：
  L349  $deployRaw = & psql.exe ... 2>$null
  L362  [System.IO.File]::WriteAllLines($deployJson, $deployRaw, UTF8(no BOM))

  psql 输出的是 UTF-8 字节流，但 PowerShell 5.1 捕获外部程序 stdout 时，
  按**控制台输出代码页**（中文 Windows = 936/GBK）解码成 .NET 字符串。
  于是 "老杨" 的 UTF-8 三字节被当成 GBK 双字节解出别的字，再以 UTF-8 写回，
  数据被永久破坏。PS5.1 的 $OutputEncoding 只管**输入**，管不了输出解码。
  WriteAllLines 还会按数组元素逐行加换行 —— psql -A 输出本来单行，
  一旦含换行就被拆开，也容易和 JSON 语义冲突。

修法：
  不让 PowerShell 接触内容。用 psql 自带的 -o 重定向直接落盘，
  psql 自己按 UTF-8 写什么就是什么，字节原样到文件。
  然后只检查文件大小和能否 JSON 解析，不经过字符串中转。

  注意 -o 与 -f 一起用时，-o 指定输出文件、-f 指定执行的 SQL 文件。
"""
import re
import subprocess
import sys

P = r"D:\ARTEX\pack-share.ps1"

raw = open(P, "rb").read()
bom = b"\xef\xbb\xbf" if raw[:3] == b"\xef\xbb\xbf" else b""
body = raw[len(bom):]

old = '''      $deployRaw = & "$PgBin\\bin\\psql.exe" -h 127.0.0.1 -p $pgPort -U postgres -d artex -t -A -q -f $expSql 2>$null
    } catch {
      $deployRaw = $null
    } finally {
      $ErrorActionPreference = $prevEAP
    }
    if (-not $deployRaw) {
      # $deployRaw 为空必须直接跳过。早期版本只 Warn 不返回，接着把 $null
      # 传给 WriteAllLines，抛 "Value cannot be null. Parameter name: contents"，
      # 整个打包在这里中断（$ErrorActionPreference=Stop）。库没起是常见情况，
      # 不该让打包挂掉。
      Warn "  导出失败（库没起？）—— 包里将不带部署者配置，跳过"
    } else {
      [System.IO.File]::WriteAllLines($deployJson, $deployRaw, (New-Object System.Text.UTF8Encoding($false)))
    }
'''

new = '''      # 关键：用 psql 的 -o 直接写文件，绝不用 PowerShell 变量中转。
      #
      # 早期写法是 $deployRaw = & psql.exe ... 再把 $deployRaw 写文件，结果中文
      # 全变乱码、JSON 还坏了（破甲预设 "老杨预设" → "鑰佹潹棰勮"）。原因：
      # PowerShell 5.1 捕获外部程序 stdout 时按控制台代码页（中文 Windows 是
      # 936/GBK）解码，而 psql 输出的是 UTF-8 字节 —— 字节被错误解码后，再以
      # UTF-8 写回，数据就永久损坏了。$OutputEncoding 只管输入，管不了这个。
      # 让 psql 自己写文件，字节原样落盘，谁都不碰，就不会有问题。
      Remove-Item $deployJson -Force -ErrorAction SilentlyContinue
      & "$PgBin\\bin\\psql.exe" -h 127.0.0.1 -p $pgPort -U postgres -d artex -t -A -q -f $expSql -o $deployJson 2>$null | Out-Null
    } finally {
      $ErrorActionPreference = $prevEAP
    }
    if (-not (Test-Path $deployJson)) {
      # 文件没生成必须直接跳过。早期版本只 Warn 不返回，接着把 $null
      # 传给 WriteAllLines，抛 "Value cannot be null. Parameter name: contents"，
      # 整个打包在这里中断（$ErrorActionPreference=Stop）。库没起是常见情况，
      # 不该让打包挂掉。
      Warn "  导出失败（库没起？）—— 包里将不带部署者配置，跳过"
    } else {
      # 校验：能 JSON 解析才留下，否则删掉（宁可不带配置，也不能带坏配置）。
      $jsonOK = $false
      try {
        $null = Get-Content $deployJson -Raw -Encoding UTF8 | ConvertFrom-Json
        $jsonOK = $true
      } catch {
        Warn "  导出的 JSON 解析失败：$($_.Exception.Message)"
      }
      if (-not $jsonOK) {
        Remove-Item $deployJson -Force -ErrorAction SilentlyContinue
        Warn "  已删除损坏的 deploy-defaults.json —— 朋友那边会是默认配置"
      }
    }
'''

ob = old.replace("\n", "\r\n").encode("utf-8")
nb = new.replace("\n", "\r\n").encode("utf-8")

if ob not in body:
    print("  ! 锚点未命中")
    sys.exit(1)

body = body.replace(ob, nb, 1)
out = bom + body
open(P, "wb").write(out)

print("  ✓ pack-share.ps1：deploy-defaults 改为 psql -o 直接写文件")
print("    BOM=%s  CRLF=%d  大小=%d 字节"
      % (out[:3] == b"\xef\xbb\xbf", out.count(b"\r\n"), len(out)))

r = subprocess.run(
    ["powershell", "-NoProfile", "-Command",
     "$null = [System.Management.Automation.PSParser]::Tokenize("
     "(Get-Content -Raw '%s'), [ref]$null); 'SYNTAX_OK'" % P],
    capture_output=True)
o = r.stdout.decode("utf-8", "replace").strip()
print("  PowerShell 语法: %s" % ("通过" if "SYNTAX_OK" in o else "失败 " + o[:300]))
sys.exit(0 if "SYNTAX_OK" in o else 1)
