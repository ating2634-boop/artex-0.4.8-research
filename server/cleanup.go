package server

import (
	"encoding/json"
	"io/fs"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

// 垃圾清理：任务/对话删除后残留的文件没有统一回收口，这里做一次“只删确定无主”
// 的扫描与清理。原则：
//   - 只碰 dataDir 下的 sessions / transcripts / tasks / archives / stage / tunnels；
//   - 每类都以数据库里的存活 id 为准，数据库查询失败时整体报错，绝不把“查不到”
//     当成“没有”去删；
//   - 清理时重新扫描一遍，而不是直接执行前端传来的路径。

const (
	junkOrphanSessions    = "orphan_sessions"
	junkOrphanTranscripts = "orphan_transcripts"
	junkOrphanTasks       = "orphan_task_dirs"
	junkOrphanArchives    = "orphan_archives"
	junkStaging           = "stale_staging"
	junkStage             = "stale_stage"
	junkTunnels           = "stale_tunnels"
	// 任务流量抓包（data/traffic-tasks/<taskID>）。
	// 之前完全不在清理清单里，2026-10-30 那次堆到 24 GB 把 50 GB 磁盘吃满，
	// PostgreSQL 写不进去，全站登录报「数据源暂时不可用」。
	// 分成两类：
	//   无主（任务已从 DB 删除）→ orphan_task_traffic，可整类清
	//   有主（任务还在）        → task_traffic:<id>，每任务一条，由用户自己挑
	junkOrphanTaskTraffic = "orphan_task_traffic"
	junkTaskTrafficPrefix = "task_traffic:"
)

// staleAfter 是临时目录允许留守的时长：正在跑的任务可能刚写进去，不能当场删。
const staleAfter = 24 * time.Hour

// cleanupChild 是一类垃圾里的单个可删项（一个会话目录 / 一个任务目录 / 一个文件）。
//
// 加它的原因：分类粒度太粗时用户没法「按需清理」—— 比如「孤儿任务流量 7 项 241 MB」
// 只能整类删，实际可能只想删其中 300 MB 的那个。现在每个子项带独立 Key，前端展开后
// 可以单独勾选，POST 时把这个 Key 传回来就只删它。
type cleanupChild struct {
	Key   string `json:"key"`   // 独立可删的 key，形如 "orphan_sessions:123"
	Name  string `json:"name"`  // 显示名（相对 dataDir 的路径，太长会截断）
	Bytes int64  `json:"bytes"` // 这一项占多少
	Kind  string `json:"kind"`  // "dir" | "file"，前端用来选图标
}

type cleanupEntry struct {
	Key      string         `json:"key"`
	Label    string         `json:"label"`
	Hint     string         `json:"hint"`
	Count    int            `json:"count"`
	Bytes    int64          `json:"bytes"`
	Sample   []string       `json:"sample,omitempty"`
	Children []cleanupChild `json:"children,omitempty"`
}

type cleanupReport struct {
	Items      []cleanupEntry `json:"items"`
	TotalCount int            `json:"total_count"`
	TotalBytes int64          `json:"total_bytes"`
	DataDir    string         `json:"data_dir"`
}

type cleanupTarget struct {
	entry cleanupEntry
	paths []string
	sizes []int64 // 与 paths 一一对应，避免展开子项时重复 walk 一遍
	// hidden 的子项只用于「按 key 精确删除」，不在扫描报告里单独列一行。
	// 父项把它们的摘要塞进 entry.Children，前端展开后逐个勾选，
	// POST 时把子项的 key 传回来 —— postCleanup 按 key 匹配到这里的 paths。
	hidden bool
}

// GET /api/maintenance/cleanup
func (s *Server) getCleanup(w http.ResponseWriter, r *http.Request) {
	report, err := s.scanCleanup()
	if err != nil {
		writeErr(w, 500, "扫描失败: "+err.Error())
		return
	}
	writeJSON(w, 200, report)
}

// POST /api/maintenance/cleanup  {"keys":["orphan_sessions", ...]}
func (s *Server) postCleanup(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Keys []string `json:"keys"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeErr(w, 400, "请求体不是合法 JSON")
		return
	}
	if len(req.Keys) == 0 {
		writeErr(w, 400, "没有选择要清理的类别")
		return
	}
	targets, err := s.cleanupTargets()
	if err != nil {
		writeErr(w, 500, "扫描失败: "+err.Error())
		return
	}
	want := map[string]bool{}
	for _, k := range req.Keys {
		want[k] = true
	}
	var (
		deleted int
		freed   int64
		failed  []string
	)
	for _, t := range targets {
		if !want[t.entry.Key] {
			continue
		}
		for _, p := range t.paths {
			size := pathSize(p)
			if err := os.RemoveAll(p); err != nil {
				failed = append(failed, filepath.Base(p)+": "+err.Error())
				continue
			}
			deleted++
			freed += size
		}
	}
	log.Printf("[cleanup] 删除 %d 项，释放 %.1f MB，失败 %d 项", deleted, float64(freed)/1048576, len(failed))
	writeJSON(w, 200, map[string]any{
		"deleted":     deleted,
		"freed_bytes": freed,
		"failed":      failed,
	})
}

func (s *Server) scanCleanup() (*cleanupReport, error) {
	targets, err := s.cleanupTargets()
	if err != nil {
		return nil, err
	}
	rep := &cleanupReport{DataDir: s.m.dir}
	for _, t := range targets {
		if t.hidden {
			continue // 子项不单独列，它的信息在父项的 Children 里
		}
		rep.Items = append(rep.Items, t.entry)
		rep.TotalCount += t.entry.Count
		rep.TotalBytes += t.entry.Bytes
	}
	return rep, nil
}

// cleanupTargets 汇总所有“无主”路径。调用方负责决定删哪些。
func (s *Server) cleanupTargets() ([]cleanupTarget, error) {
	if s.m == nil || strings.TrimSpace(s.m.dir) == "" {
		return nil, fs.ErrInvalid
	}
	convs, err := s.aliveConversationIDs()
	if err != nil {
		return nil, err
	}
	tasks, err := s.aliveTaskIDs()
	if err != nil {
		return nil, err
	}
	dataDir := s.m.dir
	out := []cleanupTarget{
		scanConvFiles(filepath.Join(dataDir, "sessions"), convs, ""),
		scanConvFiles(filepath.Join(dataDir, "transcripts"), convs, ".jsonl"),
		scanTaskDirs(filepath.Join(dataDir, "tasks"), tasks),
		scanArchives(filepath.Join(dataDir, "archives", "tasks"), tasks),
		scanStale(filepath.Join(dataDir, "archives", "tasks", ".staging"), junkStaging, "归档暂存残留", "归档失败的中间文件，超过 24 小时未动"),
		scanStale(filepath.Join(dataDir, "stage"), junkStage, "文件投递暂存", "上传/投递暂存，超过 24 小时未动"),
		scanStale(filepath.Join(dataDir, "tunnels"), junkTunnels, "隧道临时文件", "隧道运行残留，超过 24 小时未动"),
	}

	// 任务流量：每个任务一个独立抓包库，常年不清会把磁盘吃满。
	// 无主的（任务已删）单独归一类，可整类清；有主的按任务拆开，让用户自己挑。
	metas, merr := s.aliveTaskMeta()
	if merr == nil {
		// 资产摘要：每个任务挂了哪些目标（域名/IP），让用户在清理页能认出
		// 「这条流量是打哪个站的」。查不到就退化成不显示，不影响清理本身。
		assets, _ := s.taskAssetSummary()
		orphan, perTask := scanTaskTraffic(filepath.Join(dataDir, "traffic-tasks"), metas, assets)
		out = append(out, orphan)
		out = append(out, perTask...)
	}
	return expandChildren(out), nil
}

// expandChildren 给每个父项展开出可单独删除的子项。
//
// 前端点开一个分类后，要能看到「里面具体有哪些目录/文件、各占多少」，并且能
// 只删其中几个 —— 比如「孤儿任务流量 7 项」，实际可能只想删 300 MB 那个。
//
// 做法：父项 entry.Children 里塞每个子项的摘要（前端渲染），同时为每个子项
// 生成一条 hidden 的 cleanupTarget（key = 父key#子名），postCleanup 按 key
// 匹配到它就能精确删单条。父项自己的 key 仍然保留，前端勾父项 = 整类删。
//
// 上限 60 个子项：再多列表就没法看了，让用户干脆整类删。超出的子项仍然
// 会被父项整类操作覆盖到（父项的 paths 是全的）。
func expandChildren(targets []cleanupTarget) []cleanupTarget {
	const maxChildren = 60
	out := make([]cleanupTarget, 0, len(targets)*2)
	for _, t := range targets {
		if len(t.paths) == 0 {
			out = append(out, t)
			continue
		}
		// 按大小配对后排序，大的在前
		type pair struct {
			p string
			s int64
		}
		ps := make([]pair, 0, len(t.paths))
		for i, p := range t.paths {
			var sz int64
			if i < len(t.sizes) {
				sz = t.sizes[i]
			}
			ps = append(ps, pair{p, sz})
		}
		sort.SliceStable(ps, func(i, j int) bool { return ps[i].s > ps[j].s })

		children := make([]cleanupChild, 0, len(ps))
		limit := len(ps)
		if limit > maxChildren {
			limit = maxChildren
		}
		for _, one := range ps[:limit] {
			kind := "dir"
			if info, err := os.Stat(one.p); err == nil && !info.IsDir() {
				kind = "file"
			}
			name := filepath.Base(one.p)
			if len([]rune(name)) > 40 {
				name = string([]rune(name)[:40]) + "…"
			}
			ck := t.entry.Key + "#" + filepath.Base(one.p)
			children = append(children, cleanupChild{
				Key:   ck,
				Name:  name,
				Bytes: one.s,
				Kind:  kind,
			})
			out = append(out, cleanupTarget{
				entry:  cleanupEntry{Key: ck, Label: name, Bytes: one.s, Count: 1},
				paths:  []string{one.p},
				sizes:  []int64{one.s},
				hidden: true,
			})
		}
		t.entry.Children = children
		out = append(out, t)
	}
	return out
}

// taskMeta 是清理扫描需要的最小任务信息（状态 + 名字，用于给提示）。
type taskMeta struct {
	Status string
	Name   string
}

// taskAssetSummary 返回每个任务关联的目标摘要（域名/IP），形如
// "wejoyes.com +3"。只取前几个做主展示，避免 hint 太长撑破列表。
func (s *Server) taskAssetSummary() (map[int64]string, error) {
	rows, err := s.m.pg.Query(`
		SELECT l.task_id,
		       COALESCE(NULLIF(a.domain,''), NULLIF(a.root_domain,''), NULLIF(a.ip,''), NULLIF(a.url,''))
		FROM task_asset_links l
		JOIN assets a ON a.id = l.asset_id
		WHERE COALESCE(NULLIF(a.domain,''), NULLIF(a.root_domain,''), NULLIF(a.ip,''), NULLIF(a.url,'')) IS NOT NULL
		ORDER BY l.task_id, l.asset_id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	seen := map[int64][]string{}
	for rows.Next() {
		var tid int64
		var host string
		if err := rows.Scan(&tid, &host); err != nil {
			continue
		}
		seen[tid] = append(seen[tid], host)
	}
	out := make(map[int64]string, len(seen))
	for tid, hosts := range seen {
		head := hosts[0]
		if len(head) > 28 {
			head = head[:28] + "…"
		}
		if n := len(hosts) - 1; n > 0 {
			out[tid] = head + " +" + strconv.Itoa(n)
		} else {
			out[tid] = head
		}
	}
	return out, rows.Err()
}

// aliveTaskMeta 返回未删除任务的状态。查询失败时由调用方决定跳过（不删任何东西）。
func (s *Server) aliveTaskMeta() (map[int64]taskMeta, error) {
	rows, err := s.m.pg.Query(`SELECT id, status, coalesce(name,'') FROM tasks WHERE deleted_at IS NULL`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[int64]taskMeta{}
	for rows.Next() {
		var id int64
		var m taskMeta
		if err := rows.Scan(&id, &m.Status, &m.Name); err != nil {
			continue
		}
		out[id] = m
	}
	return out, rows.Err()
}

// scanTaskTraffic 扫 data/traffic-tasks 下的每个任务抓包库。
//
// 返回两项：
//   - 无主的那一类（任务已从 DB 删除，目录还在）—— 可以整类清
//   - 有主的每任务一条（key=task_traffic:<id>）—— 由用户按大小和状态自己挑
//
// 正在跑（running/created）的任务也列出来，但 hint 里明确写「正在使用，删了会中断」，
// 让用户知道风险，不自作主张替他过滤 —— 磁盘满了的时候他可能就是要中断它。
func scanTaskTraffic(dir string, metas map[int64]taskMeta, assets map[int64]string) (cleanupTarget, []cleanupTarget) {
	orphan := cleanupTarget{entry: cleanupEntry{
		Key:   junkOrphanTaskTraffic,
		Label: "孤儿任务流量",
		Hint:  "任务已删除，但 data/traffic-tasks 下的抓包索引还在",
	}}
	var perTask []cleanupTarget

	entries, err := os.ReadDir(dir)
	if err != nil {
		return orphan, nil
	}
	for _, e := range entries {
		if !e.IsDir() {
			continue
		}
		id, perr := strconv.ParseInt(e.Name(), 10, 64)
		if perr != nil {
			continue
		}
		p := filepath.Join(dir, e.Name())
		sz := pathSize(p)

		m, alive := metas[id]
		if !alive {
			orphan.paths = append(orphan.paths, p)
			orphan.sizes = append(orphan.sizes, sz)
			orphan.entry.Bytes += sz
			orphan.entry.Count++
			continue
		}

		statusNote := "任务进行中，删了会中断并丢失该任务的流量证据"
		switch m.Status {
		case "done", "stopped", "exhausted", "blocked":
			statusNote = "任务已结束，删除只影响该任务的流量回溯"
		}
		label := "任务流量 · #" + e.Name()
		if m.Name != "" {
			n := m.Name
			if len([]rune(n)) > 18 {
				n = string([]rune(n)[:18]) + "…"
			}
			label += " " + n
		}
		hint := "状态 " + m.Status
		if a := assets[id]; a != "" {
			hint += " · 目标 " + a
		}
		hint += " · " + statusNote
		perTask = append(perTask, cleanupTarget{
			entry: cleanupEntry{
				Key:   junkTaskTrafficPrefix + e.Name(),
				Label: label,
				Hint:  hint,
				Count: 1,
				Bytes: sz,
			},
			paths: []string{p},
			sizes: []int64{sz},
		})
	}
	sortSample(&orphan.entry, orphan.paths, 5)
	return orphan, perTask
}

func (s *Server) aliveConversationIDs() (map[int64]bool, error) {
	rows, err := s.m.pg.Query(`SELECT id FROM conversations`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[int64]bool{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out[id] = true
	}
	return out, rows.Err()
}

func (s *Server) aliveTaskIDs() (map[int64]bool, error) {
	rows, err := s.m.pg.Query(`SELECT id FROM tasks WHERE deleted_at IS NULL`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[int64]bool{}
	for rows.Next() {
		var id int64
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out[id] = true
	}
	return out, rows.Err()
}

// collectConvFiles 找 sessions/conv-<id>/ 或 transcripts/conv-<id>.jsonl 里
// 对话已不存在的条目。marker 为空表示目录，".jsonl" 表示文件名后缀。
func scanConvFiles(dir string, alive map[int64]bool, marker string) cleanupTarget {
	t := cleanupTarget{entry: cleanupEntry{Key: junkOrphanSessions, Label: "孤儿会话目录", Hint: "对话已删除，但 data/sessions 下的工作目录还在"}}
	if marker == ".jsonl" {
		t.entry.Key = junkOrphanTranscripts
		t.entry.Label = "孤儿对话记录"
		t.entry.Hint = "对话已删除，但 data/transcripts 下的 jsonl 记录还在"
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return t
	}
	for _, e := range entries {
		name := e.Name()
		if !strings.HasPrefix(name, "conv-") {
			continue
		}
		stripped := strings.TrimPrefix(name, "conv-")
		if marker == ".jsonl" {
			if !strings.HasSuffix(stripped, ".jsonl") {
				continue
			}
			stripped = strings.TrimSuffix(stripped, ".jsonl")
		}
		id, err := strconv.ParseInt(stripped, 10, 64)
		if err != nil || alive[id] {
			continue
		}
		t.paths = append(t.paths, filepath.Join(dir, name))
		t.entry.Bytes += pathSize(filepath.Join(dir, name))
		t.entry.Count++
	}
	sortSample(&t.entry, t.paths, 5)
	return t
}

// collectTaskDirs 找 data/tasks/<taskID> 里任务已不存在的目录。
func scanTaskDirs(dir string, alive map[int64]bool) cleanupTarget {
	t := cleanupTarget{entry: cleanupEntry{Key: junkOrphanTasks, Label: "孤儿任务目录", Hint: "任务已删除，但 data/tasks 下的工作区还在"}}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return t
	}
	for _, e := range entries {
		id, err := strconv.ParseInt(e.Name(), 10, 64)
		if err != nil || alive[id] {
			continue
		}
		p := filepath.Join(dir, e.Name())
		sz := pathSize(p)
		t.paths = append(t.paths, p)
		t.sizes = append(t.sizes, sz)
		t.entry.Bytes += sz
		t.entry.Count++
	}
	sortSample(&t.entry, t.paths, 5)
	return t
}

// collectArchives 找 task-<taskID>-<archiveID>.tar.zst 里任务已删除的归档。
func scanArchives(dir string, alive map[int64]bool) cleanupTarget {
	t := cleanupTarget{entry: cleanupEntry{Key: junkOrphanArchives, Label: "孤儿任务归档", Hint: "任务已删除，但 data/archives/tasks 下的归档包还在"}}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return t
	}
	for _, e := range entries {
		name := e.Name()
		if !strings.HasPrefix(name, "task-") || !strings.HasSuffix(name, ".tar.zst") {
			continue
		}
		body := strings.TrimSuffix(strings.TrimPrefix(name, "task-"), ".tar.zst")
		idx := strings.LastIndex(body, "-")
		if idx <= 0 {
			continue
		}
		id, err := strconv.ParseInt(body[:idx], 10, 64)
		if err != nil || alive[id] {
			continue
		}
		p := filepath.Join(dir, name)
		sz := pathSize(p)
		t.paths = append(t.paths, p)
		t.sizes = append(t.sizes, sz)
		t.entry.Bytes += sz
		t.entry.Count++
	}
	sortSample(&t.entry, t.paths, 5)
	return t
}

// collectStale 找超过 staleAfter 没动过的临时文件。
func scanStale(dir, key, label, hint string) cleanupTarget {
	t := cleanupTarget{entry: cleanupEntry{Key: key, Label: label, Hint: hint}}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return t
	}
	cutoff := time.Now().Add(-staleAfter)
	for _, e := range entries {
		p := filepath.Join(dir, e.Name())
		info, err := e.Info()
		if err != nil || info.ModTime().After(cutoff) {
			continue
		}
		sz := pathSize(p)
		t.paths = append(t.paths, p)
		t.sizes = append(t.sizes, sz)
		t.entry.Bytes += sz
		t.entry.Count++
	}
	sortSample(&t.entry, t.paths, 5)
	return t
}

func sortSample(e *cleanupEntry, paths []string, n int) {
	for _, p := range paths {
		if len(e.Sample) >= n {
			break
		}
		e.Sample = append(e.Sample, filepath.Base(p))
	}
}

// pathSize 递归统计大小；读不到的按 0 算（删除照样进行）。
func pathSize(p string) int64 {
	var total int64
	err := filepath.WalkDir(p, func(_ string, d fs.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			return nil
		}
		if info, err := d.Info(); err == nil {
			total += info.Size()
		}
		return nil
	})
	if err != nil {
		return 0
	}
	return total
}
