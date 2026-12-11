package server

import (
	"context"
	"fmt"
	"log"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Python 进程看门狗。
//
// 为什么要它：
//
//	Bash 工具（norma/tool/bash.go）在命令超时后**不杀进程**，而是转后台继续跑：
//	    if autoBackgroundAllowed(command) { tc.Tasks.Background(t.ID) }
//	而"不许转后台"的名单里只有 sleep 一条，python 不在其中。
//
//	于是：worker 起 python 跑 impacket/sqlmap/nxc 扫网段 → 2 分钟超时 → 转后台
//	→ agent 以为失败了重新起一个 → 又超时 → 又转后台 …… 实测见过一台机器堆到
//	14 个 python 同时跑，CPU 100%，而 ARTEX 自己完全不知道它们还活着。
//
//	后台任务没有数量上限，也没有总时长上限，所以只能靠外部盯。
//
// 这里做两件事，都是"兜底"而非"替代"（真正的修法在上游 norma）：
//
//	① 清孤儿：python 的父进程（cmd / bash）已经退出，说明它是超时转后台后被遗弃的
//	   子进程 —— 直接杀，包括它的子孙（taskkill /T）。
//	② 限总量：python 进程数超过上限时，杀最老的那几个。父进程还在也照杀 ——
//	   一台机器同时跑十几个扫描器本来就不合理，留着只会互相拖慢。
//
// 只认 python.exe / python3，不碰其它进程。

const (
	// pySitterInterval 扫描间隔。太频繁没必要（进程是持续累积的），
	// 太稀疏则 CPU 已经被打满了才反应过来。
	pySitterInterval = 45 * time.Second

	// pySitterMaxProc 允许同时存在的 python 进程数。正常干活的场景：
	// 一个 worker 跑一个 python 工具，全局 worker 上限一般 3~5，
	// 加上零星几个后台任务，6 已经够宽裕了 —— 超过这个数，机器基本扫不动了。
	pySitterMaxProc = 6
)

// pyProc 是一个被观测到的 python 进程。
type pyProc struct {
	PID     int
	PPID    int
	RSSKB   int64         // 内存占用（KB），用于日志
	Elapsed time.Duration // 已运行时长（拿不到时为 0）
	CmdLine string        // 截断后的命令行，便于定位是谁起的
}

// startPythonSitter 在后台跑看门狗。ctx 取消即退出。
func (s *Server) startPythonSitter(ctx context.Context) {
	if !pySitterEnabled() {
		log.Printf("[pysitter] 已禁用（ARTEX_PY_SITTER=off）")
		return
	}
	go func() {
		// 启动后先等一会，别和 schema 迁移、autobind 抢资源
		select {
		case <-ctx.Done():
			return
		case <-time.After(30 * time.Second):
		}
		tick := time.NewTicker(pySitterInterval)
		defer tick.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				s.sweepPython(ctx)
			}
		}
	}()
	log.Printf("[pysitter] 已启动（每 %s 扫一次，上限 %d 个）", pySitterInterval, pySitterMaxProc)
}

// sweepPython 扫一遍并处理。
func (s *Server) sweepPython(ctx context.Context) {
	procs, err := listPythonProcs()
	if err != nil {
		return // 拿不到就跳过这一轮，不刷日志
	}
	if len(procs) == 0 {
		return
	}

	alive := livePIDs()
	var orphans, keep []pyProc
	for _, p := range procs {
		if p.PPID > 0 && alive[p.PPID] {
			keep = append(keep, p)
		} else {
			orphans = append(orphans, p)
		}
	}

	// ① 孤儿一律杀
	if len(orphans) > 0 {
		log.Printf("[pysitter] 发现 %d 个孤儿 python（父进程已退出），清理", len(orphans))
		for _, p := range orphans {
			log.Printf("[pysitter] 杀孤儿 python%s", pyDesc(p))
			killTree(p.PID)
		}
	}

	// ② 总量仍超限 → 杀最老的（留着最新的，它们更可能是正在干活的）
	//
	// 注意：这里不能只靠"父进程活着就算正常"。Bash 工具超时转后台时，
	// 它启动的 cmd.exe 仍被后台任务管理器持有，python 的父进程一直活着，
	// 所以孤儿判定抓不到它们 —— 只能靠总量兜底。
	if len(keep) > pySitterMaxProc {
		// Windows 拿不到可靠 etime，用 PID 近似：PID 单调递增，小的更老。
		sort.Slice(keep, func(i, j int) bool {
			if keep[i].Elapsed != keep[j].Elapsed && keep[i].Elapsed > 0 && keep[j].Elapsed > 0 {
				return keep[i].Elapsed > keep[j].Elapsed
			}
			return keep[i].PID < keep[j].PID
		})
		excess := len(keep) - pySitterMaxProc
		log.Printf("[pysitter] python 进程 %d 个超过上限 %d，杀最老的 %d 个",
			len(keep), pySitterMaxProc, excess)
		for i := 0; i < excess && i < len(keep); i++ {
			p := keep[i]
			log.Printf("[pysitter] 杀超额 python%s", pyDesc(p))
			killTree(p.PID)
		}
	}
}

func pySitterEnabled() bool {
	v := strings.ToLower(strings.TrimSpace(os.Getenv("ARTEX_PY_SITTER")))
	return v != "off" && v != "0" && v != "false"
}

// shortDur 把时长压成 1m20s 这种短写法。
func shortDur(d time.Duration) string {
	if d <= 0 {
		return "?"
	}
	d = d.Round(time.Second)
	if d < time.Minute {
		return strconv.Itoa(int(d.Seconds())) + "s"
	}
	return fmt.Sprintf("%dm%ds", int(d.Minutes()), int(d.Seconds())%60)
}

// listPythonProcsFallback 在 wmic 不可用时的退化实现：只能拿到 PID，
// 判不了孤儿（PPID 未知即 0，会走"父进程不存在"分支被误杀）。
// 所以这里返回错误，宁可这一轮不处理，也不要乱杀。

// clipCmd 截断命令行，日志里够看是哪条命令就行。
func clipCmd(s string) string {
	s = strings.TrimSpace(s)
	if len(s) <= 180 {
		return s
	}
	return s[:180] + "…"
}

// pyDesc 拼日志里的进程描述。Windows 的 Toolhelp32 拿不到内存和命令行，
// 那些字段是零值，直接打印会变成"内存=0MB (取不到命令行)"，看着像出错。
// 这里按字段是否有值拼，缺什么就不写什么。
func pyDesc(p pyProc) string {
	s := " PID=" + strconv.Itoa(p.PID) + " 父=" + strconv.Itoa(p.PPID)
	if p.Elapsed > 0 {
		s += " 已跑=" + shortDur(p.Elapsed)
	}
	if p.RSSKB > 0 {
		s += " 内存=" + strconv.FormatInt(p.RSSKB/1024, 10) + "MB"
	}
	if p.CmdLine != "" {
		s += "  " + p.CmdLine
	}
	return s
}
