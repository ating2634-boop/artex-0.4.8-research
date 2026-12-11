import {
  Activity,
  Ban,
  BellRing,
  BookOpen,
  Bot,
  Brain,
  Bug,
  ClipboardList,
  FolderOpen,
  FolderSync,
  Globe2,
  LayoutDashboard,
  LifeBuoy,
  type LucideIcon,
  MessageSquare,
  Network,
  Plug,
  Radar,
  Radio,
  RadioTower,
  ScrollText,
  Settings2,
  ShieldAlert,
    SwordIcon,
  Sparkles,
  SquareTerminal,
  Target,
  Terminal,
  Trash2,
  Wrench,
} from "lucide-react";

import { GunIcon } from "@/components/icons/gun-icon";

// color 是每个菜单项的主色，驱动：图标着色、选中态淡色底、左侧色条。
// 亮色主题下这些霓虹色对比度不足，所以渲染时不直接写死 item.color，
// 而是写进 --navc 这个 CSS 变量，由 globals.css 按主题模式压深/提亮。

export type NavBadge = "new" | "soon";

export interface NavSubItem {
  id: string;
  title: string;
  url: string;
  icon?: LucideIcon;
  badge?: NavBadge;
  disabled?: boolean;
  newTab?: boolean;
}

interface NavItemBase {
  id: string;
  title: string;
  /** 该项专属色（hex）。侧栏图标、选中态左侧色条与文字都取这个值。 */
  color?: string;
  icon?: LucideIcon;
  badge?: NavBadge;
  disabled?: boolean;
  newTab?: boolean;
}

export interface NavMainLinkItem extends NavItemBase {
  url: string;
  subItems?: never;
}

export interface NavMainParentItem extends NavItemBase {
  subItems: NavSubItem[];
}

export type NavMainItem = NavMainLinkItem | NavMainParentItem;

export interface NavGroup {
  id: number;
  label?: string;
  items: NavMainItem[];
}

export const sidebarItems: NavGroup[] = [
  // ── 按使用场景分组，而不是"功能/系统"这种笼统划分 ──
  // 原来两组各 14 项平铺，扫一眼找不到东西；现在每组 3~4 项，
  // 心智模型是「我现在要干什么」而不是「这个功能属于哪一类」。
  //
  // 配色规则：**每个分组一个色相带**，组内用同色相的高低明度做区分。
  //   工作台 青 187-199 · 作战 红橙 350-25 · 情报 蓝 217-239
  //   执行 黄绿 38-84   · 知识库 紫 258-292 · 智能 青绿 172-174
  //   安全 红橙 0-27    · 运维 灰阶        · 帮助 绿 142
  //
  // 关键约束：**不同组的色相带不重叠**。曾经出现过「漏洞发现」和「武器库」
  // 配色已于 2026-11-05 统一：所有菜单项用同一个 --primary 强调色（Claude Warm 主题），
  // 不再按分组给不同颜色。原先按组分配霓虹色的做法在米白底上对比度也不够，
  // 而且 29 个颜色里撞色严重（情报组和知识库组一眼分不开）。
  // color 字段保留（nav-main.tsx 靠它决定走不走彩色选中态分支），值统一。
  {
    id: 1,
    label: "工作台",
    items: [
      { id: "dashboard", color: "#cc785c", title: "仪表盘", url: "/dashboard", icon: LayoutDashboard },
      { id: "chat", color: "#cc785c", title: "对话", url: "/chat", icon: MessageSquare },
    ],
  },
  {
    id: 2,
    label: "作战",
    items: [
      { id: "tasks", color: "#cc785c", title: "外网打点", url: "/function/tasks", icon: Target },
      { id: "intranet", color: "#cc785c", title: "内网横向", url: "/intranet", icon: Radar },
      { id: "c2", color: "#cc785c", title: "C2后门", url: "/c2", icon: RadioTower },
      { id: "webshell", color: "#cc785c", title: "Shell 管理", url: "/webshell", icon: SquareTerminal },
    ],
  },
  {
    id: 3,
    label: "情报",
    items: [
      { id: "assets", color: "#cc785c", title: "资产", url: "/function/assets", icon: Network },
      { id: "sync", color: "#cc785c", title: "资产同步", url: "/function/sync", icon: FolderSync },
      { id: "findings", color: "#cc785c", title: "漏洞发现", url: "/function/findings", icon: Bug },
      { id: "traffic", color: "#cc785c", title: "流量", url: "/function/traffic", icon: Activity },
    ],
  },
  {
    id: 4,
    label: "执行",
    items: [
      { id: "commands", color: "#cc785c", title: "工具执行", url: "/function/commands", icon: Terminal },
      { id: "llm-records", color: "#cc785c", title: "LLM 录制", url: "/function/llm-records", icon: Radio },
      { id: "workspace", color: "#cc785c", title: "工作空间", url: "/function/workspace", icon: FolderOpen },
      { id: "proxy-pool", color: "#cc785c", title: "IP 代理池", url: "/proxy-pool", icon: Globe2 },
    ],
  },
  {
    id: 5,
    label: "知识库",
    items: [
      { id: "kb", color: "#cc785c", title: "武器库（知识库）", url: "/system/kb", icon: GunIcon },
      { id: "cve", color: "#cc785c", title: "CVE 语料", url: "/system/cve", icon: BookOpen },
      { id: "skills", color: "#cc785c", title: "技能库", url: "/system/skills", icon: Sparkles },
      { id: "tools", color: "#cc785c", title: "工具", url: "/system/tools", icon: Wrench },
    ],
  },
  {
    id: 6,
    label: "智能",
    items: [
      { id: "llm", color: "#cc785c", title: "API KEY 配置", url: "/system/llm", icon: Brain },
      { id: "agents", color: "#cc785c", title: "Agent", url: "/system/agents", icon: Bot },
      { id: "mcp", color: "#cc785c", title: "MCP", url: "/system/mcp", icon: Plug },
    ],
  },
  {
    id: 7,
    label: "安全",
    items: [
      { id: "armor", color: "#cc785c", title: "破甲模式", url: "/armor", icon: SwordIcon },
      { id: "intercept", color: "#cc785c", title: "拦截规则", url: "/system/intercept", icon: ShieldAlert },
      { id: "asset-intercept", color: "#cc785c", title: "资产拦截", url: "/system/intercept/assets", icon: Ban },
      { id: "approvals", color: "#cc785c", title: "审批记录", url: "/system/intercept/approvals", icon: ClipboardList },
    ],
  },
  {
    id: 8,
    label: "运维",
    items: [
      { id: "logs", color: "#cc785c", title: "日志", url: "/system/logs", icon: ScrollText },
      { id: "cleanup", color: "#cc785c", title: "垃圾清理", url: "/system/cleanup", icon: Trash2 },
      { id: "notify", color: "#cc785c", title: "通知推送", url: "/system/notify", icon: BellRing },
      { id: "settings", color: "#cc785c", title: "系统配置", url: "/system/settings", icon: Settings2 },
    ],
  },
  // 无 label 的收尾组：nav-main 用 `group.label &&` 判断，不渲染组标题，
  // 于是「上手说明」会以一条独立入口落在侧栏最底部。
  {
    id: 9,
    items: [
      { id: "help", color: "#cc785c", title: "上手说明", url: "/help", icon: LifeBuoy },
    ],
  },
];
