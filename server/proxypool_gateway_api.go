package server

// 网关型代理池的 HTTP 接口。
//
// 与现有订阅型接口的分工：
//   POST /api/proxy-pool/fetch    订阅型：拉订阅 → 解析节点
//   POST /api/proxy-pool/gateway  网关型：存配置 → 生成 N 个 sid 节点
//
// 两者写入同一份配置，靠 Kind 区分。启用/停用/测速/切换/自动换 IP 全部共用，
// 因为对 mihomo 来说它们都只是"一组节点"。

import (
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/Autumn-27/artex/db"
)

// proxyPoolSetGateway 保存网关配置并生成 sid 节点（不启用）。
func (s *Server) proxyPoolSetGateway(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	var body struct {
		Host        string `json:"host"`
		Port        any    `json:"port"`
		Username    string `json:"username"`
		Password    string `json:"password"`
		Duration    any    `json:"duration"`
		NodeCount   any    `json:"node_count"`
		Scheme      string `json:"scheme"`
		Upstream    string `json:"upstream"`
		Account     string `json:"account"`
		Region      string `json:"region"`
		SessionType string `json:"session_type"`
	}
	if err := decode(r, &body); err != nil {
		writeErr(w, 400, err.Error())
		return
	}

	// 密码留空 = 沿用已保存的。前端拿不到明文密码（后端不返回），
	// 所以「只改地区/节点数」时用户不需要重新输一遍密码。
	prev, _ := pg.GetProxyPool()
	password := body.Password
	if strings.TrimSpace(password) == "" && prev != nil && prev.Gateway != nil {
		password = prev.Gateway.Password
	}

	gw := &db.GatewayConfig{
		Host: body.Host, Username: body.Username, Password: password,
		Scheme: body.Scheme, Upstream: body.Upstream,
		Account: body.Account, Region: body.Region, SessionType: body.SessionType,
		Port: toIntAny(body.Port), Duration: toIntAny(body.Duration),
		NodeCount: toIntAny(body.NodeCount),
	}
	if err := normalizeGateway(gw); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	nodes := buildGatewayNodes(gw)
	if len(nodes) == 0 {
		writeErr(w, 400, "没有生成任何节点")
		return
	}
	// 静态节点保留：网关是兜底池，改它不该把主出口（静态 IP）弄丢。
	if prev != nil {
		var kept []db.ProxyPoolNode
		for _, n := range prev.Nodes {
			if strings.HasPrefix(n.Name, staticNodePrefix) {
				kept = append(kept, n)
			}
		}
		nodes = append(kept, nodes...)
	}

	p, _ := pg.GetProxyPool()
	if p == nil {
		p = &db.ProxyPool{}
	}
	switching := poolKind(p) != db.PoolKindGateway
	p.Kind = db.PoolKindGateway
	p.Gateway = gw
	p.Nodes = nodes
	resetBanRotate()
	p.Skipped = nil
	p.LastError = ""
	p.LastFetchAt = time.Now()
	if switching {
		// 从订阅型切过来：订阅地址留着没意义，清掉避免界面混乱
		p.SubscriptionURL = ""
		p.ActiveName = ""
	}
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	// 网关配置变了，正在跑的话要重建 mihomo 配置
	if poolMgr.running {
		if err := s.startMihomo(p); err != nil {
			p.LastError = err.Error()
			_ = pg.SaveProxyPool(p)
			writeErr(w, 500, err.Error())
			return
		}
		invalidatePoolExit()
	}
	// 回包里的 gateway 同样要脱敏 —— 这条是和 state 并行的第二条泄露路径，
	// 漏了的话每次「生成节点」都会把明文密码回给浏览器。
	safeGW := *gw
	safeGW.Password = ""
	writeJSON(w, 200, map[string]any{"ok": true, "count": len(nodes), "nodes": nodes, "gateway": safeGW})
}

// proxyPoolRefreshGateway 换一批 IP：重建全部 sid。
//
// 用途：整个池子的 IP 都被目标拉黑了，一次性换掉所有出口。
func (s *Server) proxyPoolRefreshGateway(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if poolKind(p) != db.PoolKindGateway {
		writeErr(w, 400, "当前不是网关型代理池")
		return
	}
	if err := refreshGatewayNodes(p); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	invalidatePoolExit()
	if poolMgr.running {
		// 节点数量不变，只是换了 sid —— 热重载就够
		if err := s.reloadPoolConfig(p); err != nil {
			if err2 := s.startMihomo(p); err2 != nil {
				p.LastError = fmt.Sprintf("重载失败(%v)，重启也失败(%v)", err, err2)
				_ = pg.SaveProxyPool(p)
				writeErr(w, 500, p.LastError)
				return
			}
		}
	}
	writeJSON(w, 200, map[string]any{"ok": true, "count": len(p.Nodes), "nodes": p.Nodes})
}

// proxyPoolRotateSID 只换当前节点的 sid（换它的出口 IP，不换节点）。
//
// 为什么需要它：某个 IP 被封了，但节点本身（延迟、地区）是好的。
// 换 sid 比"换到另一个节点"更快 —— 不用等测速，也不用丢掉一个好的线路。
func (s *Server) proxyPoolRotateSID(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if poolKind(p) != db.PoolKindGateway {
		writeErr(w, 400, "当前不是网关型代理池")
		return
	}
	if !poolMgr.running {
		writeErr(w, 400, "代理池未启用")
		return
	}
	cur := poolCurrentNode()
	if cur == "" {
		writeErr(w, 500, "读不到 mihomo 当前节点")
		return
	}
	gw := p.Gateway
	if gw == nil {
		writeErr(w, 500, "网关配置缺失")
		return
	}
	base := stripSessionParams(gw.Username)
	dur := gw.Duration
	if dur <= 0 {
		dur = gatewayDefaultDuration
	}
	newUser := fmt.Sprintf("%s-sid-%s-t-%d", base, randSID(), dur)

	changed := false
	for i := range p.Nodes {
		if p.Nodes[i].Name != cur {
			continue
		}
		if p.Nodes[i].Raw != nil {
			p.Nodes[i].Raw["username"] = newUser
		}
		changed = true
		break
	}
	if !changed {
		writeErr(w, 404, "当前节点不在池里")
		return
	}
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	// 只改了一条凭据，用热重载即可 —— 不重启进程，端口不断。
	// 重载失败才回退到完整重启（那种情况多半是 mihomo 已经不在跑了）。
	if err := s.reloadPoolConfig(p); err != nil {
		if err2 := s.startMihomo(p); err2 != nil {
			writeErr(w, 500, fmt.Sprintf("重载失败(%v)，重启也失败(%v)", err, err2))
			return
		}
	}
	invalidatePoolExit()
	writeJSON(w, 200, map[string]any{"ok": true, "node": cur, "username": newUser})
}

// ── 小工具 ──

// toIntAny 把 JSON 里可能是数字也可能是字符串的值转成 int。
// 前端 input 有时传 "3010" 字符串，有时传 3010 数字，两种都要吃。
func toIntAny(v any) int {
	switch x := v.(type) {
	case int:
		return x
	case int64:
		return int(x)
	case float64:
		return int(x)
	case string:
		n, _ := strconv.Atoi(strings.TrimSpace(x))
		return n
	case nil:
		return 0
	}
	return 0
}
