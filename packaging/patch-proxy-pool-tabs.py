#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""把代理池页面的「类型切换按钮 + 单卡片条件渲染」改成真正的 Tabs。

用户反馈：「两个点进去后各显示各的，不要都显示在同一个面板」。

原来的写法是同一个 Card 里顶部放两个按钮、下面条件渲染另一种表单 ——
视觉上像"同一个面板在换内容"。改成 Tabs 后，每种模式是一块独立的
Card（自己的标题、说明、表单、操作按钮），切换时整块替换。

节点列表保持在 Tabs 外面共用：它展示的是结果（当前池里有哪些节点），
跟来源是订阅还是网关无关，分开写会有两份重复代码且状态容易不同步。
"""
import io
import sys

P = r"D:\ARTEX\web\src\app\(main)\proxy-pool\page.tsx"
s = io.open(P, encoding="utf-8").read()

if "TabsTrigger" in s:
    print("  - 已经是 Tabs 结构")
    sys.exit(0)

# 1) import Tabs
old_imp = 'import { Switch } from "@/components/ui/switch";'
if old_imp in s:
    s = s.replace(old_imp, old_imp + '\nimport { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";', 1)
    print("  ✓ import Tabs")
else:
    # 没有 Switch 就插在 Card 之后
    s = s.replace('import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";',
                  'import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";\n'
                  'import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";', 1)
    print("  ✓ import Tabs（备用锚点）")

# 2) 定位「类型切换块」到「条件渲染结束」的整段，替换成 Tabs
start_marker = '          {/* 池类型切换：机场订阅 vs 网关账密 */}'
if start_marker not in s:
    print("  ! 找不到池类型切换块")
    sys.exit(1)

start = s.index(start_marker)

# 结束位置：条件渲染的收尾 `          )}`，其后是错误/提示块
rest = s[start:]
# 找到 subscription 分支结束后的 `          )}`
end_rel = rest.find('\n          )}\n\n          {st?.last_error')
if end_rel < 0:
    print("  ! 找不到条件渲染结束")
    sys.exit(1)
end = start + end_rel + len('\n          )}\n')

block = s[start:end]
print("  替换块长度: %d 字符" % len(block))

# 从原块里抠出两个分支的表单内容（保留原样，只换外壳）
sub_begin = block.find('            <div className="flex flex-col gap-2">\n              <Label htmlFor="sub-url">订阅地址</Label>')
gw_begin = block.find('            <div className="flex flex-col gap-3">\n              <div className="grid gap-2 sm:grid-cols-[1fr_120px]">')

if sub_begin < 0 or gw_begin < 0:
    print("  ! 找不到两个分支的表单起点")
    sys.exit(1)

# subscription 分支：从 sub_begin 到 "          ) : (" 之前
sep = block.find('          ) : (\n', sub_begin)
if sep < 0:
    print("  ! 找不到分支分隔")
    sys.exit(1)
sub_form = block[sub_begin:sep].rstrip('\n')

# gateway 分支：从 gw_begin 到块尾 "          )}\n" 之前
gw_end = block.rfind('          )}')
gw_form = block[gw_begin:gw_end].rstrip('\n')

new_block = '''          <Tabs
            value={kind}
            onValueChange={(v) => setKind(v as "subscription" | "gateway")}
            className="flex flex-col gap-3"
          >
            <TabsList className="w-fit">
              <TabsTrigger value="subscription">机场订阅</TabsTrigger>
              <TabsTrigger value="gateway">网关账密</TabsTrigger>
            </TabsList>

            {/* ---------- 机场订阅 ---------- */}
            <TabsContent value="subscription" className="mt-0">
              <div className="flex flex-col gap-3 rounded-lg border p-3">
                <div>
                  <p className="text-sm font-medium">机场订阅</p>
                  <p className="text-muted-foreground text-xs">
                    贴订阅链接，解析出 vmess / ss / trojan / vless 节点。拉取只解析，点「启用」才生效。
                  </p>
                </div>
''' + sub_form + '''
              </div>
            </TabsContent>

            {/* ---------- 网关账密 ---------- */}
            <TabsContent value="gateway" className="mt-0">
              <div className="flex flex-col gap-3 rounded-lg border p-3">
                <div>
                  <p className="text-sm font-medium">网关账密</p>
                  <p className="text-muted-foreground text-xs">
                    填服务商给的网关地址和账号密码（CLIProxy / IPIDEA 这类）。
                    每个 sid 对应一条独立出口 IP。若服务商拒绝大陆 IP 直连网关，
                    在「前置代理」里填一个能出国的本地代理。
                  </p>
                </div>
''' + gw_form + '''
              </div>
            </TabsContent>
          </Tabs>
'''

s = s[:start] + new_block + s[end:]
print("  ✓ 已替换为 Tabs 结构")

# 3) 说明文字里那句随 kind 变化的话删掉（Tab 内已有各自说明）
s = s.replace('''            <p className="text-muted-foreground text-xs">
              {kind === "subscription"
                ? "机场订阅：贴订阅链接，解析出 vmess/ss/trojan/vless 节点。"
                : "网关账密：填服务商给的网关地址和账号密码（CLIProxy / IPIDEA 这类）。每个 sid 对应一条独立出口 IP。"}
            </p>
''', '')

io.open(P, "w", encoding="utf-8", newline="\n").write(s)
print("  ✓ 已保存")
