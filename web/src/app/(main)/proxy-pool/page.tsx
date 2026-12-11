"use client";

// IP 代理池页：贴机场订阅 → 解析节点 → 启用后 agent 自动换 IP。
//
// 为什么需要这个页：
//   打靶时目标 WAF 会按来源 IP 封（403/429/人机验证）。以前只能手改 global_proxy
//   或换 VPS，现在贴一个订阅链接就有几十个节点可用，被封了自动换下一个。
//
// 三层状态在这里能看清：
//   1. 订阅层  —— 拉到了几个节点
//   2. 进程层  —— mihomo 是否在跑、监听哪个本地端口
//   3. 节点层  —— 每个节点的延迟、哪个在用
//
// 关键交互约束：
//   · 「拉取」只解析不启用，让用户先看清有多少节点，避免订阅错还静默生效
//   · 「启用」才拉起 mihomo 并写 global_proxy
//   · 测速/切换都要求已启用（没进程时无意义）

import * as React from "react";
import {
  ActivityIcon,
  CircleDotIcon,
  Globe2Icon,
  Loader2Icon,
  NetworkIcon,
  PlayIcon,
  PlusIcon,
  RefreshCwIcon,
  ShuffleIcon,
  SquareIcon,
  ZapIcon,
} from "lucide-react";
import { toast } from "sonner";

import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from "@/components/ui/card";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { ScrollArea } from "@/components/ui/scroll-area";
import { Switch } from "@/components/ui/switch";
import { api, type ProxyPoolState } from "@/lib/api";
import { notifyEgressChanged } from "@/lib/egress";

// 常用国家/地区。CLIProxy 支持 ISO 3166-1 全量，这里列主要的；
// 冷门地区也能用 —— 后端接受任意两字母代码。
const COMMON_REGIONS: [string, string][] = [
  ["Rand", "全球随机"], ["US", "美国"], ["JP", "日本"], ["SG", "新加坡"],
  ["HK", "中国香港"], ["TW", "中国台湾"], ["KR", "韩国"], ["GB", "英国"],
  ["DE", "德国"], ["FR", "法国"], ["NL", "荷兰"], ["CA", "加拿大"],
  ["AU", "澳大利亚"], ["SE", "瑞典"], ["CH", "瑞士"], ["IT", "意大利"],
  ["ES", "西班牙"], ["BR", "巴西"], ["IN", "印度"], ["TH", "泰国"],
  ["VN", "越南"], ["MY", "马来西亚"], ["ID", "印尼"], ["PH", "菲律宾"],
  ["TR", "土耳其"], ["AE", "阿联酋"], ["RU", "俄罗斯"], ["MX", "墨西哥"],
];

export default function ProxyPoolPage() {
  const [st, setSt] = React.useState<ProxyPoolState | null>(null);
  const [urlInput, setUrlInput] = React.useState("");
  // 池类型：subscription（机场订阅）| gateway（网关账密）
  const [kind, setKind] = React.useState<"subscription" | "gateway" | "static">("subscription");
  // 网关表单
  const [gwHost, setGwHost] = React.useState("");
  const [gwPort, setGwPort] = React.useState("3010");
  const [gwUser, setGwUser] = React.useState("");
  // 账号 + 地区 + 会话类型：比手填一长串 username 直观
  const [gwAccount, setGwAccount] = React.useState("");
  const [gwRegion, setGwRegion] = React.useState("Rand");
  const [gwSession, setGwSession] = React.useState("sticky");
  const [gwPass, setGwPass] = React.useState("");
  const [gwNodes, setGwNodes] = React.useState("50");
  const [gwDur, setGwDur] = React.useState("15");
  const [gwScheme, setGwScheme] = React.useState("http");
  // 前置代理：连网关前先经它出去（CLIProxy 拒绝大陆 IP 直连时用）
  const [gwUpstream, setGwUpstream] = React.useState("");

  // 前置代理拆成 4 个字段，而不是一个 URL 输入框 ——
  // 长效静态 ISP（ClipProxy 那种）给的是「IP:端口 + 用户名 + 密码」，
  // 让用户自己拼 http://user:pass@host:port 很容易漏编码
  // （密码里带 @ / : / # 就废了）。这里分开填，保存时再拼并做 URL 编码。
  const [upScheme, setUpScheme] = React.useState("http");
  const [upHostPort, setUpHostPort] = React.useState("");
  const [upUser, setUpUser] = React.useState("");
  const [upPass, setUpPass] = React.useState("");

  // URL → 4 字段（回填）。解析失败就整串塞进 host:port，不丢用户数据。
  React.useEffect(() => {
    const raw = (gwUpstream || "").trim();
    if (!raw) return;
    try {
      const u = new URL(raw);
      setUpScheme(u.protocol.replace(":", "") || "http");
      setUpHostPort(u.port ? `${u.hostname}:${u.port}` : u.hostname);
      setUpUser(decodeURIComponent(u.username || ""));
      setUpPass(decodeURIComponent(u.password || ""));
    } catch {
      setUpHostPort(raw);
    }
  }, [gwUpstream]);

  // 4 字段 → URL（保存用）。host:port 空就返回空串（= 直连）。
  const composedUpstream = React.useMemo(() => {
    const hp = upHostPort.trim();
    if (!hp) return "";
    const scheme = ["http", "https", "socks5"].includes(upScheme) ? upScheme : "http";
    const u = upUser.trim();
    const p = upPass;
    if (!u) return `${scheme}://${hp}`;
    return `${scheme}://${encodeURIComponent(u)}:${encodeURIComponent(p)}@${hp}`;
  }, [upScheme, upHostPort, upUser, upPass]);
  // 静态代理由用户粘贴清单（每行一条），这里只存原文
  const [stLines, setStLines] = React.useState("");

  const [loading, setLoading] = React.useState(false);
  const [busy, setBusy] = React.useState<string>("");
  const [initialized, setInitialized] = React.useState(false);

  const reload = React.useCallback(async (silent = false, probe = false) => {
    try {
      const s = await api.proxyPoolState(probe);
      setSt(s);
      if (!initialized) {
        setUrlInput(s.subscription_url || "");
        setKind(
            s.kind === "gateway" ? "gateway" : s.kind === "static" ? "static" : "subscription",
          );
        if (s.gateway) {
          setGwHost(s.gateway.host || "");
          setGwPort(String(s.gateway.port || 3010));
          setGwUser(s.gateway.username || "");
          setGwAccount(s.gateway.account || "");
          setGwRegion(s.gateway.region || "Rand");
          setGwSession(s.gateway.session_type || "sticky");
          // 密码不回填明文（后端也不返回），留空表示"不修改"
          setGwNodes(String(s.gateway.node_count || 50));
          setGwDur(String(s.gateway.duration || 15));
          setGwScheme(s.gateway.scheme || "http");
          setGwUpstream(s.gateway.upstream || "");
          if (s.static) {
            setStLines(s.static.lines || "");
            setUpScheme(s.static.scheme || "http");
            // 静态池的前置代理也回填到同一组 4 字段（复用 buildUpstreamProxy 的解析）
            if (s.static.upstream) setGwUpstream(s.static.upstream);
          }
        }
        setInitialized(true);
      }
    } catch (e) {
      if (!silent) toast.error(`读取状态失败：${(e as Error).message}`);
    }
  }, [initialized]);

  React.useEffect(() => {
    reload();
    // 有进程在跑时 5 秒刷一次，否则 20 秒 —— 避免无谓轮询
    const iv = setInterval(() => reload(true), st?.mihomo_running ? 5000 : 20000);
    return () => clearInterval(iv);
  }, [reload, st?.mihomo_running]);

  async function handleFetch() {
    const u = urlInput.trim();
    if (!u) {
      toast.error("请先填订阅地址");
      return;
    }
    setBusy("fetch");
    try {
      const r = await api.proxyPoolFetch(u);
      toast.success(`解析到 ${r.count} 个节点`);
      await reload();
    } catch (e) {
      toast.error(`拉取失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleSaveGateway() {
    const host = gwHost.trim();
    const account = gwAccount.trim() || gwUser.trim();
    if (!host) return toast.error("请填网关地址");
    if (!account) return toast.error("请填账号");
    // 密码留空 = 沿用已保存的（后端不返回明文，所以改地区/节点数时不用重输）
    const hasSavedGateway = !!st?.gateway?.host;
    if (!gwPass.trim() && !hasSavedGateway) return toast.error("请填密码");
    setBusy("gateway");
    try {
      const r = await api.proxyPoolSetGateway({
        host,
        port: Number(gwPort) || 3010,
        username: account,
        account,
        region: gwRegion,
        session_type: gwSession,
        password: gwPass,
        duration: Number(gwDur) || 15,
        node_count: Number(gwNodes) || 50,
        scheme: gwScheme,
        upstream: composedUpstream,
      });
      toast.success(`已生成 ${r.count} 个出口节点`);
      setBusy("");
      await reload(true);
    } catch (e) {
      toast.error(`保存失败：${(e as Error).message}`);
      setBusy("");
    }
  }

  async function handleSaveStatic() {
    if (!stLines.trim()) return toast.error("请先粘贴代理清单");
    setBusy("static");
    try {
      const r = await api.proxyPoolSetStatic({
        lines: stLines,
        scheme: upScheme,
        upstream: composedUpstream,
      });
      const errs = (r as { errors?: string[] }).errors ?? [];
      if (errs.length > 0) {
        toast.warning(`导入 ${r.count} 条，${errs.length} 行失败`, {
          description: errs.slice(0, 3).join("；"),
        });
      } else {
        toast.success(`已导入 ${r.count} 个静态出口节点`);
      }
      setBusy("");
      await reload(true);
    } catch (e) {
      toast.error(`导入失败：${(e as Error).message}`);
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

  async function handleToggleAutoSwitch(next: boolean) {
    setBusy("autoswitch");
    try {
      await api.proxyPoolSetAutoSwitch(next);
      toast.success(next ? "已开启：命中封禁自动换节点" : "已关闭自动切换");
      await reload(true);
    } catch (e) {
      toast.error(`设置失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleEnable() {
    setBusy("enable");
    try {
      const r = await api.proxyPoolEnable();
      toast.success(`代理池已启用 · 当前节点 ${r.current_node || "-"}`);
      notifyEgressChanged();  // 让顶栏「出口 IP」立刻重新探测
      await reload(true);
    } catch (e) {
      toast.error(`启用失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleDisable() {
    setBusy("disable");
    try {
      const r = await api.proxyPoolDisable();
      toast.success(r.restored_proxy
        ? `代理池已停用，出口恢复为 ${r.restored_proxy}`
        : "代理池已停用，出口恢复直连");
      notifyEgressChanged();
      await reload(true);
    } catch (e) {
      toast.error(`停用失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleTest() {
    setBusy("test");
    try {
      const r = await api.proxyPoolTest();
      if (r.mode === "tcp") {
        toast.success(`${r.alive}/${r.total} 个节点 TCP 可达（未启用，仅连通性）`);
      } else {
        toast.success(`${r.alive}/${r.total} 个节点可用`);
      }
      await reload();
    } catch (e) {
      toast.error(`测速失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleRotate() {
    setBusy("rotate");
    try {
      const r = await api.proxyPoolRotate();
      toast.success(`已切到 ${r.switched_to}`);
      notifyEgressChanged();
      await reload(true);
    } catch (e) {
      toast.error(`切换失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  async function handleSwitch(name: string) {
    setBusy(`switch:${name}`);
    try {
      const r = await api.proxyPoolSwitch(name);
      toast.success(`已固定到 ${r.current_node || name}`);
      notifyEgressChanged();
      await reload(true);
    } catch (e) {
      toast.error(`切换失败：${(e as Error).message}`);
    } finally {
      setBusy("");
    }
  }

  const nodes = st?.nodes ?? [];
  const alive = nodes.filter((n) => n.alive).length;
  const running = st?.mihomo_running ?? false;
  const enabled = st?.enabled ?? false;

  function delayTone(d: number) {
    if (d <= 0) return "text-muted-foreground";
    if (d < 400) return "text-emerald-500";
    if (d < 900) return "text-amber-500";
    return "text-orange-500";
  }

  // 节点列表：订阅型与网关型各显示一份（内容取自当前池），
  // 切换 tab 时列表跟着进到对应面板里，避免「上面切了类型、下面还停着另一套」的错觉。
  const nodesCard = (
        <Card className="min-h-0 flex-1">
          <CardHeader className="pb-2">
            <div className="flex items-center justify-between gap-2">
              <CardTitle className="text-base">节点（{nodes.length}）</CardTitle>
              <div className="flex items-center gap-1">
                {/* 测延迟：不用滚到下面的操作区，拉完订阅就能点。
                    走 mihomo 的 delay 接口，所以必须先启用（没进程就测不了）。 */}
                <label className="flex cursor-pointer items-center gap-1.5 text-xs">
                  <Switch
                    checked={!!st?.auto_switch}
                    onCheckedChange={handleToggleAutoSwitch}
                    disabled={busy === "autoswitch"}
                  />
                  <span className="text-muted-foreground">封禁自动换</span>
                </label>
                <Button
                  size="sm"
                  variant="outline"
                  className="h-7 text-xs"
                  onClick={handleTest}
                  disabled={!!busy || nodes.length === 0}
                  title={
                    running
                      ? "逐个节点测真实代理延迟"
                      : "未启用：只测 TCP 连通性（能筛掉死节点，但不代表代理可用）"
                  }
                >
                  {busy === "test" ? (
                    <Loader2Icon className="size-3.5 animate-spin" />
                  ) : (
                    <ActivityIcon className="size-3.5" />
                  )}
                  测延迟
                </Button>
                {st?.active_name ? (
                  <Button
                    size="sm"
                    variant="ghost"
                    className="h-7 text-xs"
                    onClick={() => handleSwitch("")}
                    disabled={!running || !!busy}
                  >
                    取消手动固定
                  </Button>
                ) : null}
              </div>
            </div>
          </CardHeader>
          <CardContent className="p-0">
            {nodes.length === 0 ? (
              <div className="text-muted-foreground flex items-center justify-center py-16 text-sm">
                {kind === "gateway"
                  ? "还没有节点，先填网关账密并点「生成节点」。"
                  : "还没有节点，先在上方贴订阅地址并点「拉取」。"}
              </div>
            ) : (
              <ScrollArea className="h-[min(60vh,520px)]">
                <table className="w-full text-xs">
                  <thead className="bg-muted/40 sticky top-0 backdrop-blur">
                    <tr className="text-muted-foreground">
                      <th className="px-4 py-2 text-left font-medium">节点</th>
                      <th className="px-2 py-2 text-left font-medium">服务器</th>
                      <th className="px-2 py-2 text-right font-medium">延迟</th>
                      <th className="px-2 py-2 text-center font-medium">状态</th>
                      <th className="px-4 py-2 text-right font-medium">操作</th>
                    </tr>
                  </thead>
                  <tbody>
                    {nodes.map((n) => {
                      const isCur = st?.current_node === n.name;
                      return (
                        <tr
                          key={`${n.name}-${n.server}:${n.port}`}
                          className={
                            "border-t transition-colors hover:bg-muted/30 " +
                            (isCur ? "bg-emerald-500/5" : "")
                          }
                        >
                          <td className="max-w-[280px] px-4 py-2">
                            <div className="flex min-w-0 items-center gap-2">
                              {isCur ? (
                                <ZapIcon className="size-3 shrink-0 text-emerald-500" />
                              ) : (
                                <span className="size-3 shrink-0" />
                              )}
                              <span className="truncate font-medium" title={n.name}>
                                {n.name}
                              </span>
                            </div>
                          </td>
                          <td className="text-muted-foreground px-2 py-2 font-mono">
                            {n.server}:{n.port}
                          </td>
                          <td className={"px-2 py-2 text-right tabular-nums " + delayTone(n.delay)}>
                            {n.delay > 0 ? `${n.delay}ms` : n.delay < 0 ? "超时" : "—"}
                          </td>
                          <td className="px-2 py-2 text-center">
                            {n.alive ? (
                              <Badge variant="secondary" className="text-[10px]">
                                可用
                              </Badge>
                            ) : n.delay < 0 ? (
                              <Badge variant="destructive" className="text-[10px]">
                                不可用
                              </Badge>
                            ) : (
                              <span className="text-muted-foreground text-[10px]">未测</span>
                            )}
                          </td>
                          <td className="px-4 py-2 text-right">
                            <Button
                              size="sm"
                              variant="ghost"
                              className="h-6 px-2 text-[11px]"
                              disabled={!running || !!busy || isCur}
                              onClick={() => handleSwitch(n.name)}
                            >
                              {busy === `switch:${n.name}` ? "切换中" : "用这个"}
                            </Button>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </ScrollArea>
            )}
          </CardContent>
        </Card>
  );

  return (
    <div className="flex flex-col gap-4 p-4 lg:p-6">
      {/* 顶部：订阅 + 开关 */}
      <Card>
        <CardHeader className="pb-3">
          <CardTitle className="flex items-center gap-2 text-base">
            <NetworkIcon className="size-4" />
            IP 代理池
          </CardTitle>
          <CardDescription>
            贴机场订阅地址，解析出的节点由内置 mihomo 转成本地 SOCKS5。
            启用后 agent 的目标流量全部走代理池，遇到封禁自动换下一个节点。
          </CardDescription>
        </CardHeader>
        <CardContent className="flex flex-col gap-4">
          <Tabs
            value={kind}
            onValueChange={(v) => setKind(v as "subscription" | "gateway" | "static")}
            className="flex flex-col gap-3"
          >
            <TabsList className="w-fit">
              <TabsTrigger value="subscription">机场订阅</TabsTrigger>
              <TabsTrigger value="gateway">网关账密</TabsTrigger>
              <TabsTrigger value="static">静态代理</TabsTrigger>
            </TabsList>

            <TabsContent value="subscription" className="mt-0 flex flex-col gap-3">
              <div className="rounded-lg border bg-muted/20 px-3 py-2">
                <p className="text-sm font-medium">机场订阅</p>
                <p className="text-muted-foreground mt-0.5 text-xs">
                  贴订阅链接，解析出 vmess / ss / trojan / vless 节点。拉取只解析节点，点「启用」才生效。
                </p>
              </div>

            <div className="flex flex-col gap-2">
              <Label htmlFor="sub-url">
                订阅地址
                {st && st.kind === "gateway" ? (
                  <span className="text-muted-foreground ml-2 text-xs font-normal">
                    （当前池是网关类型，此地址未生效）
                  </span>
                ) : null}
              </Label>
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
              {/* 订阅 tab 只显示订阅来源的节点。当前池若是网关型，
                  这里给出明确提示，而不是把网关节点照搬过来 ——
                  否则「切了 tab 但列表没变」会让人以为切换没生效。 */}
              {st && st.kind === "gateway" ? (
                <div className="rounded-lg border border-dashed px-4 py-10 text-center">
                  <p className="text-muted-foreground text-sm">
                    当前代理池是「网关账密」类型，{nodes.length} 个节点都在网关页。
                  </p>
                  <p className="text-muted-foreground mt-1 text-xs">
                    重新贴订阅地址并点「拉取」，就会切回订阅模式并替换掉这些节点。
                  </p>
                </div>
              ) : (
                nodesCard
              )}
            </TabsContent>

            <TabsContent value="gateway" className="mt-0 flex flex-col gap-3">
              <div className="rounded-lg border bg-muted/20 px-3 py-2">
                <p className="text-sm font-medium">网关账密</p>
                <p className="text-muted-foreground mt-0.5 text-xs">
                  填服务商给的网关地址和账号密码（CLIProxy / IPIDEA 这类），每个 sid 对应一条独立出口 IP。
                  服务商拒绝大陆 IP 直连网关时，在「前置代理」里填一个能出国的本地代理。
                </p>
              </div>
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
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-account">账号</Label>
                  <Input
                    id="gw-account"
                    value={gwAccount}
                    onChange={(e) => setGwAccount(e.target.value)}
                    placeholder="acct123"
                    className="font-mono text-xs"
                  />
                </div>
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-region">国家/地区</Label>
                  <select
                    id="gw-region"
                    value={gwRegion}
                    onChange={(e) => setGwRegion(e.target.value)}
                    className="border-input bg-background h-9 rounded-md border px-2 text-xs"
                  >
                    {COMMON_REGIONS.map(([code, label]) => (
                      <option key={code} value={code}>
                        {label}（{code}）
                      </option>
                    ))}
                  </select>
                </div>
              </div>
              <div className="grid gap-2 sm:grid-cols-2">
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-session">会话类型</Label>
                  <select
                    id="gw-session"
                    value={gwSession}
                    onChange={(e) => setGwSession(e.target.value)}
                    className="border-input bg-background h-9 rounded-md border px-2 text-xs"
                  >
                    <option value="sticky">粘性 IP（每条固定，可切换）</option>
                    <option value="rotating">轮换 IP（每次请求自动换）</option>
                  </select>
                </div>
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-dur2">时长（分钟）</Label>
                  <Input
                    id="gw-dur2"
                    value={gwDur}
                    onChange={(e) => setGwDur(e.target.value)}
                    placeholder="15"
                    className="font-mono text-xs"
                    disabled={gwSession === "rotating"}
                  />
                </div>
              </div>
              <p className="text-muted-foreground text-xs">
                生成格式：<code>{gwAccount || "账号"}-region-{gwRegion}</code>
                {gwSession === "rotating"
                  ? "（轮换模式每次连接换 IP，只需 1 个节点）"
                  : `-sid-随机-t-${gwDur || 15}（每条 sid 一条独立 IP）`}
              </p>
              <div className="flex flex-col gap-1.5">
                <Label htmlFor="gw-pass">密码</Label>
                <Input
                  id="gw-pass"
                  type="password"
                  value={gwPass}
                  onChange={(e) => setGwPass(e.target.value)}
                  placeholder={st?.gateway?.host ? "已保存 · 留空表示不修改" : "网关密码"}
                  className="font-mono text-xs"
                />
              </div>
              <div className="grid gap-2 sm:grid-cols-3">
                <div className="flex flex-col gap-1.5">
                  <Label htmlFor="gw-nodes">节点数</Label>
                  <Input
                    id="gw-nodes"
                    value={gwSession === "rotating" ? "1" : gwNodes}
                    onChange={(e) => setGwNodes(e.target.value)}
                    placeholder="10"
                    className="font-mono text-xs"
                    disabled={gwSession === "rotating"}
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
                    <option value="https">HTTPS</option>
                    <option value="socks5">SOCKS5</option>
                  </select>
                </div>
              </div>
              <div className="flex flex-col gap-1.5">
                <Label htmlFor="up-hostport">前置代理（可选）</Label>
                {/* 拆成「协议 + IP:端口 + 用户名 + 密码」四栏。
                    长效静态 ISP 服务商（ClipProxy 之类）给的就是这四样，
                    直接照抄即可，不用自己拼 URL。 */}
                <div className="grid gap-2 sm:grid-cols-[100px_1fr]">
                  <select
                    value={upScheme}
                    onChange={(e) => setUpScheme(e.target.value)}
                    className="h-9 rounded-md border bg-background px-2 text-xs"
                    aria-label="前置代理协议"
                  >
                    <option value="http">HTTP</option>
                    <option value="socks5">SOCKS5</option>
                  </select>
                  <Input
                    id="up-hostport"
                    value={upHostPort}
                    onChange={(e) => setUpHostPort(e.target.value)}
                    placeholder="203.0.113.10:443"
                    className="font-mono text-xs"
                  />
                </div>
                <div className="grid gap-2 sm:grid-cols-2">
                  <Input
                    value={upUser}
                    onChange={(e) => setUpUser(e.target.value)}
                    placeholder="用户名（留空 = 不认证）"
                    className="font-mono text-xs"
                    autoComplete="off"
                  />
                  <Input
                    value={upPass}
                    onChange={(e) => setUpPass(e.target.value)}
                    placeholder="密码"
                    type="password"
                    className="font-mono text-xs"
                    autoComplete="new-password"
                  />
                </div>
                {composedUpstream && (
                  <code className="block truncate rounded bg-muted/40 px-2 py-1 font-mono text-[11px] text-muted-foreground">
                    将使用 {composedUpstream.replace(/:[^:@/]*@/, ":****@")}
                  </code>
                )}
                <p className="text-muted-foreground text-xs">
                  连网关之前先经它出去。<strong>CLIProxy 这类服务会拒绝大陆 IP 直连网关</strong>
                  （报 <code>forbidden ip=… not supported</code>），填一个能出国的代理即可绕开。
                  <br />
                  支持长效静态 ISP（账密模式）：把服务商给的 IP:端口、用户名、密码填上就行。
                  留空表示直连。
                </p>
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
              {/* 网关 tab 同理，只显示网关来源的节点 */}
              {st && st.kind === "subscription" ? (
                <div className="rounded-lg border border-dashed px-4 py-10 text-center">
                  <p className="text-muted-foreground text-sm">
                    当前代理池是「机场订阅」类型，{nodes.length} 个节点都在订阅页。
                  </p>
                  <p className="text-muted-foreground mt-1 text-xs">
                    填上面的表单并点「生成节点」，就会切到网关模式并替换掉这些节点。
                  </p>
                </div>
              ) : (
                nodesCard
              )}
            </TabsContent>

            <TabsContent value="static" className="mt-0 flex flex-col gap-3">
              <div className="rounded-md border border-border/60 bg-muted/30 px-3 py-2 text-xs text-muted-foreground">
                <strong>长效静态 ISP</strong>：服务商给的是「固定 IP:端口 + 账密」，
                一条一条买。粘贴清单即可，每行一条：
                <code className="ml-1">socks5://user:pass@1.2.3.4:443</code>
                　或　<code>1.2.3.4:8080|user|pass</code>
              </div>

              <div className="flex flex-col gap-1.5">
                <Label>代理清单</Label>
                <textarea
                  value={stLines}
                  onChange={(e) => setStLines(e.target.value)}
                  rows={8}
                  spellCheck={false}
                  className="w-full resize-y rounded-md border bg-background px-3 py-2 font-mono text-xs"
                  placeholder={"socks5://user:pass@203.0.113.10:443\n1.2.3.4:8080|user2|pass2"}
                />
                <p className="text-xs text-muted-foreground">
                  支持 <code>协议://用户:密码@IP:端口</code> 和 <code>IP:端口|用户|密码</code> 两种写法。
                  空行和 <code>#</code> 开头的注释行会被忽略。
                </p>
              </div>

              <div className="flex flex-col gap-1.5">
                <Label>默认协议（仅对 host:port|user|pass 那种写法生效）</Label>
                <select
                  value={upScheme}
                  onChange={(e) => setUpScheme(e.target.value)}
                  className="h-9 w-full rounded-md border bg-background px-2 text-xs sm:w-48"
                >
                  <option value="socks5">SOCKS5</option>
                  <option value="http">HTTP</option>
                  <option value="https">HTTPS</option>
                </select>
              </div>

              <div className="flex flex-col gap-1.5">
                <Label htmlFor="st-up-hostport">前置代理（强烈建议填）</Label>
                {/* ClipProxy 这类服务商的静态 IP 同样封大陆直连（403 Mainland China IP banned），
                    所以几乎必须挂一个能出国的前置。结构同网关模式。 */}
                <div className="grid gap-2 sm:grid-cols-[100px_1fr]">
                  <select
                    value="http"
                    disabled
                    className="h-9 rounded-md border bg-muted px-2 text-xs"
                    aria-label="静态池前置协议"
                  >
                    <option value="http">HTTP</option>
                  </select>
                  <Input
                    id="st-up-hostport"
                    value={upHostPort}
                    onChange={(e) => setUpHostPort(e.target.value)}
                    placeholder="127.0.0.1:7892"
                    className="font-mono text-xs"
                  />
                </div>
                <p className="text-xs text-muted-foreground">
                  留空 = 直连。这些静态 IP 大多拒绝大陆 IP，直连会 403 ——
                  填一个能出国的本地代理，每个节点都会自动挂 <code>dialer-proxy</code> 走它。
                </p>
              </div>

              <div className="flex flex-wrap gap-2">
                <Button onClick={handleSaveStatic} disabled={busy === "static"}>
                  {busy === "static" ? (
                    <Loader2Icon className="size-4 animate-spin" />
                  ) : (
                    <PlusIcon className="size-4" />
                  )}
                  导入节点
                </Button>
              </div>
            </TabsContent>
          </Tabs>

          {st?.last_error ? (
            <div className="rounded-md border border-destructive/40 bg-destructive/5 px-3 py-2 text-xs text-destructive">
              上次错误：{st.last_error}
            </div>
          ) : null}

          {/* 被自动剔除的坏节点：订阅里有一个配置不对的节点时，
              mihomo 会拒绝整份配置。平台剔掉它继续用其余的，
              这里把剔掉了什么告诉用户，否则他只会发现"节点少了一个"。 */}
          {st?.skipped?.length ? (
            <div className="rounded-md border border-amber-500/40 bg-amber-500/5 px-3 py-2 text-xs text-amber-700 dark:text-amber-400">
              已自动跳过 {st.skipped.length} 个无效节点：
              <ul className="mt-1 list-disc space-y-0.5 pl-4">
                {st.skipped.map((s) => (
                  <li key={s} className="break-all">{s}</li>
                ))}
              </ul>
            </div>
          ) : null}

          <div className="flex flex-wrap items-center gap-3 border-t pt-3">
            {enabled ? (
              <Button variant="destructive" onClick={handleDisable} disabled={busy === "disable"}>
                {busy === "disable" ? (
                  <Loader2Icon className="size-4 animate-spin" />
                ) : (
                  <SquareIcon className="size-4" />
                )}
                停用
              </Button>
            ) : (
              <Button onClick={handleEnable} disabled={busy === "enable" || nodes.length === 0}>
                {busy === "enable" ? (
                  <Loader2Icon className="size-4 animate-spin" />
                ) : (
                  <PlayIcon className="size-4" />
                )}
                启用
              </Button>
            )}
            <Button variant="outline" onClick={handleTest} disabled={!running || busy === "test"}>
              {busy === "test" ? (
                <Loader2Icon className="size-4 animate-spin" />
              ) : (
                <ActivityIcon className="size-4" />
              )}
              测速
            </Button>
            <Button variant="outline" onClick={handleRotate} disabled={!running || busy === "rotate"}>
              {busy === "rotate" ? (
                <Loader2Icon className="size-4 animate-spin" />
              ) : (
                <ShuffleIcon className="size-4" />
              )}
              换一个
            </Button>

            <div className="ml-auto flex items-center gap-4 text-xs">
              <span className="flex items-center gap-1.5">
                <CircleDotIcon
                  className={"size-3 " + (running ? "text-emerald-500" : "text-muted-foreground")}
                />
                {running ? "mihomo 运行中" : "mihomo 未启动"}
              </span>
              {running ? (
                <span className="text-muted-foreground font-mono">{st?.egress_url}</span>
              ) : null}
              <span className="text-muted-foreground">
                {alive}/{nodes.length} 可用
              </span>
            </div>
          </div>

          {st?.current_node ? (
            <div className="flex items-center gap-2 rounded-md bg-muted/50 px-3 py-2 text-xs">
              <ZapIcon className="size-3.5 text-emerald-500" />
              当前出口节点：
              <span className="font-medium">{st.current_node}</span>
              {st.active_name ? (
                <Badge variant="secondary" className="text-[10px]">
                  手动固定
                </Badge>
              ) : (
                <Badge variant="outline" className="text-[10px]">
                  自动选最快
                </Badge>
              )}
              <span className="text-muted-foreground ml-auto font-mono">
                global_proxy = {st.global_proxy || "(直连)"}
              </span>
            </div>
          ) : null}

          {/* 出口 IP：与顶栏「出口 IP」显示的是同一个值，两边必须对得上 */}
          {running ? (
            <div className="flex flex-wrap items-center gap-2 rounded-md border border-emerald-500/30 bg-emerald-500/5 px-3 py-2 text-xs">
              <Globe2Icon className="size-3.5 text-emerald-500" />
              <span className="text-muted-foreground">出口 IP</span>
              {st?.exit_ip ? (
                <span className="font-mono font-medium">{st.exit_ip}</span>
              ) : st?.exit_error ? (
                <span className="text-amber-600 dark:text-amber-400">
                  探测失败：{st.exit_error}
                </span>
              ) : (
                <span className="text-muted-foreground">探测中…</span>
              )}
              {st?.exit_checked_at ? (
                <span className="text-muted-foreground">
                  · {new Date(st.exit_checked_at).toLocaleTimeString("zh-CN")}
                </span>
              ) : null}
              <Button
                size="sm"
                variant="ghost"
                className="ml-auto h-6 px-2 text-[11px]"
                onClick={() => reload(true, true)}
                disabled={!!busy}
              >
                <RefreshCwIcon className="size-3" />
                重新探测
              </Button>
            </div>
          ) : null}
        </CardContent>
      </Card>

      {/* 日志（排错用） */}
      {running && st?.log_tail?.length ? (
        <Card>
          <CardHeader className="pb-2">
            <CardTitle className="text-sm">mihomo 日志</CardTitle>
          </CardHeader>
          <CardContent>
            <ScrollArea className="h-40">
              <pre className="whitespace-pre-wrap break-all font-mono text-[11px] leading-relaxed">
                {st.log_tail.slice(-60).join("\n")}
              </pre>
            </ScrollArea>
          </CardContent>
        </Card>
      ) : null}
    </div>
  );
}
