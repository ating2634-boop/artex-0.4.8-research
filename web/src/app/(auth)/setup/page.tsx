"use client";

import { useEffect, useState } from "react";

import { useRouter } from "next/navigation";

import { AuthPanel, AuthRain, AuthVisual } from "@/components/auth-visual";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { api } from "@/lib/api";
import { auth } from "@/lib/auth";

export default function SetupPage() {
  const router = useRouter();
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(false);
  const [checking, setChecking] = useState(true);
  // 查不到初始化状态时不能默认当成"未初始化"——那样会把初始化表单摆给一个
  // 其实已经设过密码的实例，用户照着填就会覆盖掉原密码。此时关闭入口。
  const [unavailable, setUnavailable] = useState(false);

  useEffect(() => {
    api
      .authStatus()
      .then(({ initialized }) => {
        if (initialized) router.replace("/login");
      })
      .catch((err) => {
        setError(err instanceof Error ? err.message : "无法连接到后端服务");
        setUnavailable(true);
      })
      .finally(() => setChecking(false));
  }, [router]);

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    if (password !== confirm) {
      setError("两次输入的密码不一致");
      return;
    }
    if (password.length < 8) {
      setError("密码长度至少 8 位");
      return;
    }
    setLoading(true);
    setError("");
    try {
      const { token } = await api.initPassword(password);
      auth.setToken(token);
      router.replace("/function/tasks");
    } catch (err) {
      setError(err instanceof Error ? err.message : "初始化失败");
    } finally {
      setLoading(false);
    }
  }

  if (checking) return null;

  return (
    <div className="flex h-dvh">
      {/* Left panel */}
      <AuthPanel>
        <AuthVisual />
      </AuthPanel>

      {/* Right panel：与左侧同一套深底 */}
      <div
        className="relative flex w-full items-center justify-center bg-[#181715] p-8 text-foreground lg:w-2/3"
        style={
          {
            "--background": "#181715",
            "--foreground": "#faf9f5",
            "--card": "#252320",
            "--card-foreground": "#faf9f5",
            "--popover": "#252320",
            "--popover-foreground": "#faf9f5",
            "--muted": "rgba(255,255,255,0.07)",
            "--muted-foreground": "#a09d96",
            "--secondary": "rgba(255,255,255,0.09)",
            "--secondary-foreground": "#faf9f5",
            "--accent": "rgba(255,255,255,0.11)",
            "--accent-foreground": "#faf9f5",
            "--border": "rgba(255,255,255,0.18)",
            "--input": "rgba(255,255,255,0.20)",
          } as React.CSSProperties
        }
      >
        <div
          className="pointer-events-none absolute inset-0"
          style={{
            background: [
              "radial-gradient(circle at 82% 12%, rgba(168,85,247,0.14), transparent 46%)",
              "radial-gradient(circle at 12% 88%, rgba(56,189,248,0.11), transparent 48%)",
            ].join(", "),
          }}
        />
        {/* 雾色矩阵雨：中心挖空避开表单，只有四周有 */}
        <AuthRain variant="mist" className="lg:block" />
        <div className="relative w-full max-w-md space-y-10 py-24 lg:py-32">
          <div className="space-y-4 text-center">
            <h2 className="text-2xl font-medium tracking-tight">{unavailable ? "无法确认初始化状态" : "初始化密码"}</h2>
            <p className="mx-auto max-w-xl text-muted-foreground">
              {unavailable
                ? "后端或数据库暂时不可用。为避免覆盖实例上已有的密码，初始化入口已临时关闭——请恢复服务后重试。"
                : "首次使用 王志宇二改菠菜专武 ARTEX，请为账户设置一个登录密码（至少 8 位）"}
            </p>
          </div>
          {unavailable ? (
            <div className="flex flex-col gap-4">
              {error && <p className="text-center text-sm text-destructive">{error}</p>}
              <Button type="button" className="w-full" onClick={() => window.location.reload()}>
                重试
              </Button>
            </div>
          ) : (
            <form onSubmit={handleSubmit} className="flex flex-col gap-4">
              <div className="space-y-1.5">
                <Label htmlFor="password">新密码</Label>
                <Input
                  id="password"
                  type="password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  placeholder="至少 8 位"
                  autoFocus
                  autoComplete="new-password"
                />
              </div>
              <div className="space-y-1.5">
                <Label htmlFor="confirm">确认密码</Label>
                <Input
                  id="confirm"
                  type="password"
                  value={confirm}
                  onChange={(e) => setConfirm(e.target.value)}
                  placeholder="再次输入密码"
                  autoComplete="new-password"
                />
              </div>
              {error && <p className="text-sm text-destructive">{error}</p>}
              <Button type="submit" className="w-full" disabled={loading || !password || !confirm}>
                {loading ? "保存中..." : "设置密码并登录"}
              </Button>
            </form>
          )}
        </div>
      </div>
    </div>
  );
}
