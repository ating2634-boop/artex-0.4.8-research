package server

// IP 代理池的 HTTP 接口。
//
// 路由（在 server.go 的 mux 里注册）：
//   GET  /api/proxy-pool              读配置 + 实时状态
//   POST /api/proxy-pool/fetch        贴订阅 URL，拉取并解析节点
//   POST /api/proxy-pool/enable       启用（拉起 mihomo + 写 global_proxy）
//   POST /api/proxy-pool/disable      停用（杀 mihomo + 清 global_proxy）
//   POST /api/proxy-pool/switch       手动切到指定节点
//   POST /api/proxy-pool/test         逐个测延迟
//
// 与 egress_proxies 的关系：
//   启用时会 upsert 一条名叫 db.ProxyPoolEggressName 的出口记录，url 指向
//   本地 mihomo（http://127.0.0.1:17890），并把它设为 active。
//   这样「设置 → 出口」页面里能看到"IP 代理池"这一项，也能和别的出口互相切换。

import (
	"io"
	"net/http"
	"strings"
	"time"

	"github.com/Autumn-27/artex/db"
	"net"
	"strconv"
)

// proxyPoolState 是 GET /api/proxy-pool 的响应体。
type proxyPoolState struct {
	db.ProxyPool
	MihomoRunning bool     `json:"mihomo_running"`
	CurrentNode   string   `json:"current_node"`   // 策略组实际在用的节点
	EgressURL     string   `json:"egress_url"`     // localhost 代理地址
	LogTail       []string `json:"log_tail"`       // 最近日志（排错）
	GlobalProxy   string   `json:"global_proxy"`   // 当前 settings.global_proxy
	// 经代理池出去时外界看到的 IP。顶栏显示的也是这个值（同一个出口），
	// 两边必须一致 —— 用户要的是"我以为在用哪个 IP"和"实际是哪个 IP"对得上。
	// 池类型：subscription / gateway。前端据此切换表单。
	Kind    string            `json:"kind"`
	Gateway *db.GatewayConfig `json:"gateway,omitempty"`
	ExitIP        string `json:"exit_ip"`
	ExitError     string `json:"exit_error"`
	ExitCheckedAt string `json:"exit_checked_at"`
}

func (s *Server) proxyPoolState(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	// 先在锁内把状态和日志拷出来，**立刻放锁**。
	// 不能像上一版那样持锁做健康检查和数据库写入 —— 那会在同一个 goroutine 里
	// 二次 Lock，自己锁自己，整个接口挂死（前端 5 秒轮询会迅速堆积）。
	poolMgr.mu.Lock()
	running := poolMgr.running
	logs := append([]string(nil), poolMgr.logTail...)
	poolMgr.mu.Unlock()

	// 健康自检：running 是内存标记，mihomo 崩了它不会自动变。
	// 不纠正的话界面一直显示"运行中"，用户以为在走代理、实际全直连 ——
	// 尤其跑任务时这个错误状态会误导决策。
	// 判据用 API 端口能否连上：进程活着一定在监听，进程死了连接被拒。
	if running && !portListening(db.ProxyPoolAPIPort) {
		poolMgr.mu.Lock()
		poolMgr.running = false
		poolMgr.mu.Unlock()
		running = false
		p.LastError = "mihomo 已退出（端口不再监听），代理池停止工作，请重新「启用」"
		_ = pg.SaveProxyPool(p)
	}

	k := p.Kind
	if k == "" {
		k = db.PoolKindSubscription
	}
	st := proxyPoolState{
		ProxyPool:     *p,
		Kind:          k,
		MihomoRunning: running,
		EgressURL:     db.ProxyPoolURL(),
		LogTail:       logs,
		GlobalProxy:   s.m.GlobalProxy(),
	}
	// 密码不回传给前端。前端保存时留空 = 沿用已保存的值 ——
	// 之前直接把 password 放进响应，等于每次打开页面都把凭据明文送到浏览器。
	if p.Gateway != nil {
		masked := *p.Gateway
		masked.Password = ""
		st.Gateway = &masked
	}
	if running {
		st.CurrentNode = poolCurrentNode()
		// 出口 IP：默认用 30 秒缓存；前端点刷新或刚切完节点时带 ?probe=1 强制探测。
		force := r.URL.Query().Get("probe") == "1"
		// 非 force 走异步：接口立即返回，探测在后台跑（否则一次轮询能挂几十秒）
		ip, at, perr := poolExitIPAsync(force)
		st.ExitIP = ip
		// 探测失败时补一句分级诊断：是前置代理挂了，还是服务商侧的问题。
		// 不给这个提示的话，"前置客户端忘了开"和"余额用完了"看起来一模一样。
		if perr != "" && ip == "" && p.Gateway != nil {
			if hint := diagnoseUpstream(p.Gateway.Upstream); hint != "" {
				perr = perr + " · " + hint
			}
		}
		st.ExitError = perr
		if !at.IsZero() {
			st.ExitCheckedAt = at.Format(time.RFC3339)
		}
	}
	writeJSON(w, 200, st)
}

// proxyPoolFetch 拉订阅并解析，只存节点，不启动 mihomo。
//
// 分两步是刻意的：先让用户看到"解析出多少节点、都是什么"，确认无误再启用。
// 直接启用的话，订阅写错会静默失败。
func (s *Server) proxyPoolFetch(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	var body struct {
		URL string `json:"url"`
	}
	if err := decode(r, &body); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	body.URL = strings.TrimSpace(body.URL)
	if body.URL == "" {
		writeErr(w, 400, "订阅地址不能为空")
		return
	}
	if !strings.HasPrefix(body.URL, "http://") && !strings.HasPrefix(body.URL, "https://") {
		writeErr(w, 400, "订阅地址必须是 http(s)://")
		return
	}

	cli := &http.Client{Timeout: 30 * time.Second}
	req, err := http.NewRequest("GET", body.URL, nil)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	// 订阅站常按 UA 区分返回格式；用 Shadowrocket 拿通用 base64 列表
	req.Header.Set("User-Agent", "Shadowrocket/2.2.17")
	resp, err := cli.Do(req)
	if err != nil {
		writeErr(w, 400, "拉取订阅失败: "+err.Error())
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		writeErr(w, 400, "订阅返回 HTTP "+resp.Status)
		return
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		writeErr(w, 400, "读取订阅失败: "+err.Error())
		return
	}

	nodes, err := parseSubscription(raw)
	if err != nil {
		writeErr(w, 400, err.Error())
		return
	}

	// 保留原有的启用/自动切换开关，只更新订阅与节点
	p, _ := pg.GetProxyPool()
	if p == nil {
		p = &db.ProxyPool{}
	}
	// 拉订阅 = 明确切回订阅模式。不重置 Kind 的话，从网关切回来会变成
	// "kind=gateway 但节点是订阅的"这种错乱状态，界面上两个 tab 都显示不对。
	p.Kind = db.PoolKindSubscription
	p.Gateway = nil
	p.Skipped = nil
	p.SubscriptionURL = body.URL
	p.Nodes = nodes
	p.ActiveName = "" // 重新拉订阅后回到自动选择
	p.LastFetchAt = time.Now()
	p.LastError = ""
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}

	// 如果代理池正在跑，热重载节点
	if poolMgr.running {
		if err := s.startMihomo(p); err != nil {
			p.LastError = err.Error()
			_ = pg.SaveProxyPool(p)
		}
	}

	writeJSON(w, 200, map[string]any{
		"ok":    true,
		"count": len(nodes),
		"nodes": nodes,
	})
}

// proxyPoolEnable 启用代理池：拉起 mihomo、把 localhost 地址写进 global_proxy。
func (s *Server) proxyPoolEnable(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if len(p.Nodes) == 0 {
		writeErr(w, 400, "还没有节点，先贴订阅地址并拉取")
		return
	}

	if err := s.startMihomo(p); err != nil {
		p.LastError = err.Error()
		_ = pg.SaveProxyPool(p)
		writeErr(w, 500, err.Error())
		return
	}

	// 记住启用前的 global_proxy —— 停用时恢复它。
	// 用户本来可能配着自建 SS / 机场客户端（127.0.0.1:7892 之类），
	// 被代理池覆盖后停用不该退化成直连。
	if cur := s.m.GlobalProxy(); cur != db.ProxyPoolURL() {
		p.PrevProxy = cur
	}

	// 写 global_proxy：所有既有流量路径（agent bash env / WebFetch / MITM 上游）自动跟着变
	if err := s.m.SetGlobalProxy(db.ProxyPoolURL()); err != nil {
		s.stopMihomo()
		writeErr(w, 500, "设置全局代理失败: "+err.Error())
		return
	}

	p.Enabled = true
	resetBanRotate() // 局面变了，旧的耗尽判定作废
	// 启用代理池的目的就是"被封了换 IP"，所以默认把自动切换打开。
	// 之前这个字段从创建起就是 false（Go 零值），前端也没有开关 ——
	// 等于封禁检测那条链路永远走不到，功能形同虚设。
	p.AutoSwitch = true
	p.LastError = ""   // 清错误；Skipped 保留（剔除坏节点是正常降级，要展示给用户）
	p.FailCount = 0
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}

	invalidatePoolExit()  // 出口变了，缓存作废
	s.refreshBanHandler() // 开关变了，guard 的判定逻辑要跟着变
	writeJSON(w, 200, map[string]any{
		"ok":           true,
		"global_proxy": db.ProxyPoolURL(),
		"current_node": poolCurrentNode(),
	})
}

// proxyPoolDisable 停用：杀进程、清 global_proxy、清活跃标记。
func (s *Server) proxyPoolDisable(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	s.stopMihomo()

	// 恢复启用前的代理。若当前 global_proxy 已不是代理池地址（用户手动改过），
	// 尊重用户的改动，不覆盖。
	restored := ""
	if cur := s.m.GlobalProxy(); cur == db.ProxyPoolURL() {
		p0, _ := pg.GetProxyPool()
		restored = ""
		if p0 != nil {
			restored = p0.PrevProxy
		}
		if err := s.m.SetGlobalProxy(restored); err != nil {
			writeErr(w, 500, err.Error())
			return
		}
	}

	p, _ := pg.GetProxyPool()
	if p != nil {
		p.Enabled = false
		p.FailCount = 0
		resetBanRotate()
		p.PrevProxy = "" // 已恢复，清掉备忘
		_ = pg.SaveProxyPool(p)
	}
	invalidatePoolExit()
	s.refreshBanHandler()
	writeJSON(w, 200, map[string]any{"ok": true, "restored_proxy": restored})
}

// proxyPoolSwitch 手动切节点。
//
// name 传空表示清除手动选择、回到按延迟自动选。
func (s *Server) proxyPoolSwitch(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	var body struct {
		Name string `json:"name"`
	}
	if err := decode(r, &body); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if !poolMgr.running {
		writeErr(w, 400, "代理池未启用")
		return
	}

	body.Name = strings.TrimSpace(body.Name)
	if body.Name != "" {
		// 校验节点存在
		found := false
		for _, n := range p.Nodes {
			if n.Name == body.Name {
				found = true
				break
			}
		}
		if !found {
			writeErr(w, 404, "节点不存在")
			return
		}
		if err := poolSwitchTo(body.Name); err != nil {
			writeErr(w, 500, err.Error())
			return
		}
	}

	p.ActiveName = body.Name
	resetBanRotate()
	p.FailCount = 0
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	// 手动切换后要让 mihomo 重新生成配置（select 组 vs url-test 组不同）
	if err := s.startMihomo(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	invalidatePoolExit() // 换了节点，出口 IP 变了
	writeJSON(w, 200, map[string]any{"ok": true, "current_node": poolCurrentNode()})
}

// proxyPoolTest 逐个测延迟，结果写回节点列表。
func (s *Server) proxyPoolTest(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	// 未启用时没有 mihomo，测不了真实代理延迟，但可以测 TCP 连通性 ——
	// 拉完订阅先筛一遍死节点，比"必须启用了才能测"实用得多。
	// 注意 TCP 通不代表代理能连（还有认证/协议/SNI），所以返回 mode 让前端说明。
	mode := "proxy"
	if !poolMgr.running {
		mode = "tcp"
		for i := range p.Nodes {
			ms := tcpProbe(p.Nodes[i].Server, p.Nodes[i].Port, 3*time.Second)
			p.Nodes[i].Delay = ms
			p.Nodes[i].Alive = ms > 0
		}
	} else {
		for i := range p.Nodes {
			d := poolNodeDelay(p.Nodes[i].Name, 4000)
			p.Nodes[i].Delay = d
			p.Nodes[i].Alive = d > 0
		}
	}
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}

	alive := 0
	for _, n := range p.Nodes {
		if n.Alive {
			alive++
		}
	}
	writeJSON(w, 200, map[string]any{
		"ok":    true,
		"alive": alive,
		"total": len(p.Nodes),
		"nodes": p.Nodes,
		"mode":  mode, // proxy = 真实代理延迟；tcp = 仅连通性（未启用）
		"current_node": poolCurrentNode(),
	})
}

// proxyPoolRotateNow 立刻切到下一个可用节点（给 agent 封禁检测调用，也可手动点）。
func (s *Server) proxyPoolRotateNow(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	if !poolMgr.running {
		writeErr(w, 400, "代理池未启用")
		return
	}
	name, err := s.poolRotate(p)
	if err != nil {
		p.FailCount++
		p.LastError = err.Error()
		_ = pg.SaveProxyPool(p)
		writeErr(w, 500, err.Error())
		return
	}
	p.FailCount = 0
	p.LastError = ""
	_ = pg.SaveProxyPool(p)
	invalidatePoolExit() // 换了节点，出口 IP 变了
	writeJSON(w, 200, map[string]any{"ok": true, "switched_to": name})
}

// tcpProbe 测到 host:port 的 TCP 握手耗时（毫秒），失败返回 0。
//
// 用途：代理池未启用（没有 mihomo）时给节点做个连通性粗筛。
// 它不验证代理协议本身能不能用，只是排除"地址根本连不上"的死节点。
func tcpProbe(host string, port int, timeout time.Duration) int {
	if host == "" || port <= 0 {
		return 0
	}
	start := time.Now()
	conn, err := net.DialTimeout("tcp", net.JoinHostPort(host, strconv.Itoa(port)), timeout)
	if err != nil {
		return 0
	}
	_ = conn.Close()
	return int(time.Since(start).Milliseconds())
}


// proxyPoolSetAutoSwitch 开关「命中封禁自动换节点」。
//
// 这个开关此前没有任何 API 也没有界面，AutoSwitch 恒为 false，
// 封禁检测那条链路（guard.banCheck → makeBanHandler）走不到，
// 用户会以为"配了就会自动换"，实际封了也不动。
func (s *Server) proxyPoolSetAutoSwitch(w http.ResponseWriter, r *http.Request) {
	pg := s.pg(w)
	if pg == nil {
		return
	}
	var body struct {
		Enabled bool `json:"enabled"`
	}
	if err := decode(r, &body); err != nil {
		writeErr(w, 400, err.Error())
		return
	}
	p, err := pg.GetProxyPool()
	if err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	p.AutoSwitch = body.Enabled
	if err := pg.SaveProxyPool(p); err != nil {
		writeErr(w, 500, err.Error())
		return
	}
	s.refreshBanHandler()
	writeJSON(w, 200, map[string]any{"ok": true, "auto_switch": p.AutoSwitch})
}
