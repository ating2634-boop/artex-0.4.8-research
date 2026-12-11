#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 IP 代理池页面加「网关型」支持（CLIProxy / IPIDEA 这类）。

改动：
  1. 顶部加池类型切换（机场订阅 / 网关账密）
  2. 网关表单：host / port / 用户名 / 密码 / 节点数 / 会话时长 / 协议
  3. 网关模式下的两个动作：换一批 IP（重建全部 sid）、只换当前 sid
  4. 节点列表的空态文案按类型区分
"""
import io
import sys

P = r"D:\ARTEX\web\src\app\(main)\proxy-pool\page.tsx"
s = io.open(P, encoding="utf-8").read()

if "网关型" in s:
    print("  - 已改过")
    sys.exit(0)

n = 0


def rep(old, new, label):
    global s, n
    if old not in s:
        print("  ! 未命中: %s" % label)
        return False
    s = s.replace(old, new, 1)
    n += 1
    print("  ✓ %s" % label)
    return True


# ── 1. import 补 Tailwind 组件与图标 ────────────────────────────
rep(
    'import { Switch } from "@/components/ui/switch";',
    'import { Switch } from "@/components/ui/switch" as _unused;',
    "(占位，跳过)",
) if False else None

# ── 2. state：加 kind / 网关表单字段 ────────────────────────────
rep(
    '''  const [urlInput, setUrlInput] = React.useState("");''',
    '''  const [urlInput, setUrlInput] = React.useState("");
  // 池类型：subscription（机场订阅）| gateway（网关账密）
  const [kind, setKind] = React.useState<"subscription" | "gateway">("subscription");
  // 网关表单
  const [gwHost, setGwHost] = React.useState("");
  const [gwPort, setGwPort] = React.useState("3010");
  const [gwUser, setGwUser] = React.useState("");
  const [gwPass, setGwPass] = React.useState("");
  const [gwNodes, setGwNodes] = React.useState("10");
  const [gwDur, setGwDur] = React.useState("15");
  const [gwScheme, setGwScheme] = React.useState("http");''',
    "state 加网关字段",
)

# ── 3. 初始化时从后端状态同步 kind 与网关表单 ────────────────────
rep(
    '''      if (!initialized) {
        setUrlInput(s.subscription_url || "");
        setInitialized(true);
      }''',
    '''      if (!initialized) {
        setUrlInput(s.subscription_url || "");
        setKind((s.kind as "subscription" | "gateway") === "gateway" ? "gateway" : "subscription");
        if (s.gateway) {
          setGwHost(s.gateway.host || "");
          setGwPort(String(s.gateway.port || 3010));
          setGwUser(s.gateway.username || "");
          // 密码不回填明文（后端也不返回），留空表示"不修改"
          setGwNodes(String(s.gateway.node_count || 10));
          setGwDur(String(s.gateway.duration || 15));
          setGwScheme(s.gateway.scheme || "http");
        }
        setInitialized(true);
      }''',
    "初始化同步 kind/网关表单",
)

# ── 4. 三个网关 handler ────────────────────────────────────────
rep(
    '''  async function handleEnable() {''',
    '''  async function handleSaveGateway() {
    const host = gwHost.trim();
    const username = gwUser.trim();
    if (!host) return toast.error("请填网关地址");
    if (!username) return toast.error("请填用户名");
    if (!gwPass.trim()) return toast.error("请填密码");
    setBusy("gateway");
    try {
      const r = await api.proxyPoolSetGateway({
        host,
        port: Number(gwPort) || 3010,
        username,
        password: gwPass,
        duration: Number(gwDur) || 15,
        node_count: Number(gwNodes) || 10,
        scheme: gwScheme,
      });
      toast.success(`已生成 ${r.count} 个出口节点`);
      setBusy("");
      await reload(true);
    } catch (e) {
      toast.error(`保存失败：${(e as Error).message}`);
      setBusy("");
    }
  }

  async function handleRefreshGateway() {
    setBusy("refresh-gw");
    try {
      const r = await api.proxyPoolRefreshGateway();
      toast.success(`已换一批 IP（${r.count} 个新出口）`);
      notifyEgressChanged();
      setBusy("");
      await reload(true, true);
    } catch (e) {
      toast.error(`换 IP 失败：${(e as Error).message}`);
      setBusy("");
    }
  }

  async function handleRotateSID() {
    setBusy("rotate-sid");
    try {
      const r = await api.proxyPoolRotateSID();
      toast.success(`已换出口 IP（节点 ${r.node}）`);
      notifyEgressChanged();
      setBusy("");
      await reload(true, true);
    } catch (e) {
      toast.error(`换 sid 失败：${(e as Error).message}`);
      setBusy("");
    }
  }

  async function handleEnable() {''',
    "加 3 个网关 handler",
)

# ── 5. 表单区：按 kind 条件渲染 ─────────────────────────────────
old_form = '''          <div className="flex flex-col gap-2">
            <Label htmlFor="sub-url">订阅地址</Label>
            <div className="flex gap-2">
              <Input
                id="sub-url"
                value={urlInput}
                onChange={(e) => setUrlInput(e.target.value)}
                placeholder="https://example.com/api/v1/client/subscribe?token=..."
                className="font-mono text-xs"
              />
              <Button onClick={handleFetch} disabled={busy === "fetch" || !urlInput.trim()}>
                {busy === "fetch" ? (
                  <Loader2Icon className="size-4 animate-spin" />
                ) : (
                  <RefreshCwIcon className="size-4" />
                )}
                拉取
              </Button>
            </div>
            <p className="text-muted-foreground text-xs">
              支持 Shadowrocket / Clash 的 base64 订阅。拉取只解析节点，点「启用」才生效。
            </p>
          </div>
'''

new_form = '''          {/* 池类型切换：机场订阅 vs 网关账密 */}
          <div className="flex flex-col gap-2">
            <Label>代理池类型</Label>
            <div className="flex gap-2">
              <Button
                size="sm"
                variant={kind === "subscription" ? "default" : "outline"}
                onClick={() => setKind("subscription")}
              >
                机场订阅
              </Button>
              <Button
                size="sm"
                variant={kind === "gateway" ? "default" : "outline"}
                onClick={() => setKind("gateway")}
              >
                网关账密
              </Button>
            </div>
            <p className="text-muted-foreground text-xs">
              {kind === "subscription"
                ? "机场订阅：贴订阅链接，解析出 vmess/ss/trojan/vless 节点。"
                : "网关账密：填服务商给的网关地址和账号密码（CLIProxy / IPIDEA 这类）。每个 sid 对应一条独立出口 IP。"}
            </p>
          </div>

          {kind === "subscription" ? (
            <div className="flex flex-col gap-2">
              <Label htmlFor="sub-url">订阅地址</Label>
              <div className="flex gap-2">
                <Input
                  id="sub-url"
                  value={urlInput}
                  onChange={(e) => setUrlInput(e.target.value)}
                  placeholder="https://example.com/api/v1/client/subscribe?token=..."
                  className="font-mono text-xs"
                />
                <Button onClick={handleFetch} disabled={busy === "fetch" || !urlInput.trim()}>
                  {busy === "fetch" ? (
                    <Loader2Icon className="size-4 animate-spin" />
                  ) : (
                    <RefreshCwIcon className="size-4" />
                  )}
                  拉取
                </Button>
              </div>
              <p className="text-muted-foreground text-xs">
                支持 Shadowrocket / Clash 的 base64 订阅。拉取只解析节点，点「启用」才生效。
              </p>
            </div>
          ) : (
            <div className="flex flex-col gap-3">
              <div className="grid gap-2 sm:grid-cols-[1fr_120px]">
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-host">网关地址</Label>
                  <Input
                    id="gw-host"
                    value={gwHost}
                    onChange={(e) => setGwHost(e.target.value)}
                    placeholder="us2.cliproxy.io"
                    className="font-mono text-xs"
                  />
                </div>
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-port">端口</Label>
                  <Input
                    id="gw-port"
                    value={gwPort}
                    onChange={(e) => setGwPort(e.target.value)}
                    placeholder="3010"
                    className="font-mono text-xs"
                  />
                </div>
              </div>
              <div className="flex flex-col gap-1.5">
                <Label htmlFor="gw-user">用户名</Label>
                <Input
                  id="gw-user"
                  value={gwUser}
                  onChange={(e) => setGwUser(e.target.value)}
                  placeholder="aj5r1286355-region-US"
                  className="font-mono text-xs"
                />
                <p className="text-muted-foreground text-xs">
                  只要账号和地区部分（如 <code>aj5r1286355-region-US</code>）。
                  带 <code>-sid-</code>/<code>-t-</code> 也能贴，平台会自动剥掉再重新生成。
                </p>
              </div>
              <div className="flex flex-col gap-1.5">
                <Label htmlFor="gw-pass">密码</Label>
                <Input
                  id="gw-pass"
                  type="password"
                  value={gwPass}
                  onChange={(e) => setGwPass(e.target.value)}
                  placeholder={st?.gateway ? "（已保存，留空表示不修改）" : ""}
                  className="font-mono text-xs"
                />
              </div>
              <div className="grid gap-2 sm:grid-cols-3">
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-nodes">节点数</Label>
                  <Input
                    id="gw-nodes"
                    value={gwNodes}
                    onChange={(e) => setGwNodes(e.target.value)}
                    placeholder="10"
                    className="font-mono text-xs"
                  />
                </div>
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-dur">会话时长(分钟)</Label>
                  <Input
                    id="gw-dur"
                    value={gwDur}
                    onChange={(e) => setGwDur(e.target.value)}
                    placeholder="15"
                    className="font-mono text-xs"
                  />
                </div>
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-scheme">协议</Label>
                  <select
                    id="gw-scheme"
                    value={gwScheme}
                    onChange={(e) => setGwScheme(e.target.value)}
                    className="border-input bg-background h-9 rounded-md border px-2 text-xs"
                  >
                    <option value="http">HTTP</option>
                    <option value="socks5">SOCKS5</option>
                  </select>
                </div>
              </div>
              <div className="flex flex-wrap gap-2">
                <Button onClick={handleSaveGateway} disabled={busy === "gateway"}>
                  {busy === "gateway" ? (
                    <Loader2Icon className="size-4 animate-spin" />
                  ) : (
                    <PlusIcon className="size-4" />
                  )}
                  生成节点
                </Button>
                {st?.kind === "gateway" && running ? (
                  <>
                    <Button variant="outline" onClick={handleRefreshGateway} disabled={busy === "refresh-gw"}>
                      {busy === "refresh-gw" ? (
                        <Loader2Icon className="size-4 animate-spin" />
                      ) : (
                        <RefreshCwIcon className="size-4" />
                      )}
                      换一批 IP
                    </Button>
                    <Button variant="outline" onClick={handleRotateSID} disabled={busy === "rotate-sid"}>
                      {busy === "rotate-sid" ? (
                        <Loader2Icon className="size-4 animate-spin" />
                      ) : (
                        <ShuffleIcon className="size-4" />
                      )}
                      换当前 sid
                    </Button>
                  </>
                ) : null}
              </div>
              <p className="text-muted-foreground text-xs">
                节点数决定池子里有多少条独立 IP。生成后点「启用」交给 mihomo 管理，
                被封时自动切下一个节点（= 换一条 IP）。
              </p>
            </div>
          )}
'''

rep(old_form, new_form, "表单区按 kind 条件渲染")

# ── 6. 节点空态文案 ────────────────────────────────────────────
rep(
    '''              还没有节点，先在上方贴订阅地址并点「拉取」。''',
    '''              {kind === "gateway"
                ? "还没有节点，先填网关账密并点「生成节点」。"
                : "还没有节点，先在上方贴订阅地址并点「拉取」。"}''',
    "空态文案按类型区分",
)

# ── 7. 补 PlusIcon import ─────────────────────────────────────
if "PlusIcon" not in s:
    s = s.replace("  PlayIcon,\n", "  PlayIcon,\n  PlusIcon,\n", 1)
    print("  ✓ import PlusIcon")
    n += 1

io.open(P, "w", encoding="utf-8", newline="\n").write(s)
print()
print("  共改 %d 处" % n)
