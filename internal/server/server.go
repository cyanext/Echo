// Package server 实现绑定在 127.0.0.1 的本地 HTTP + SSE 服务、鉴权中间件、缓存与静态资源路由。
package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/backup"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/stats"
	"io"
	"io/fs"
	"mime"
	"net"
	"net/http"
	"net/url"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const (
	DefaultCSP = "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; script-src 'self'; connect-src 'self'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'"
	SandboxCSP = "default-src 'none'; sandbox"
)

type Options struct {
	Token, Version, SupportDir, ConfigPath, SharedIndexPath, SkillContent string
	Registry                                                                    *provider.Registry
	WebFS                                                                       fs.FS
	OpenFunc                                                                    func(path string, reveal bool) error
	TrashFn                                                                     osutil.TrashFunc
	TrashRoots                                                                  []string
}

type sseEvent struct{ Name, Data string }
type sseClient struct{ ch chan sseEvent }

type Server struct {
	opts       Options
	token      string
	boundPort  string
	mux        *http.ServeMux
	httpServer *http.Server

	mu              sync.RWMutex
	cfg             config.Config
	cfgExists       bool
	running         bool
	progress        backup.Progress
	cacheGen        uint64
	sessionsCache   []provider.Session
	sessionsCached  bool
	cachedBackupDir string
	overviewCache   map[string]stats.OverviewData
	mediaCache      map[string]map[string]provider.Media
	mediaCacheBytes int64
	loadMu          sync.Mutex
	overviewMu      sync.Mutex

	ticketMu sync.Mutex
	tickets  map[string]time.Time

	schedWake  chan struct{}
	sseMu      sync.Mutex
	sseClients map[*sseClient]bool
}

func New(opts Options) (*Server, error) {
	if opts.SupportDir == "" {
		opts.SupportDir = config.DefaultSupportDir()
	}
	if opts.ConfigPath == "" {
		opts.ConfigPath = config.Path(opts.SupportDir)
	}
	if opts.Version == "" {
		opts.Version = "dev"
	}
	tok := strings.TrimSpace(opts.Token)
	if tok == "" {
		var b [32]byte
		if _, err := rand.Read(b[:]); err != nil {
			return nil, err
		}
		tok = hex.EncodeToString(b[:])
	}
	cfg, exists, err := config.Load(opts.ConfigPath)
	if err != nil {
		cfg, exists = config.Default(), false
	}
	s := &Server{
		opts:          opts,
		token:         tok,
		mux:           http.NewServeMux(),
		cfg:           cfg,
		cfgExists:     exists,
		overviewCache: map[string]stats.OverviewData{},
		mediaCache:    map[string]map[string]provider.Media{},
		tickets:       map[string]time.Time{},
		schedWake:     make(chan struct{}, 1),
		sseClients:    map[*sseClient]bool{},
	}
	s.routes()
	return s, nil
}

func (s *Server) Token() string         { return s.token }
func (s *Server) Handler() http.Handler { return s.securityMiddleware(s.mux) }
func (s *Server) indexDBPath() string   { return filepath.Join(s.opts.SupportDir, "索引.sqlite") }

func (s *Server) ListenAndServe(ctx context.Context, addr string, onReady func(listenAddr, token string)) error {
	if addr == "" {
		addr = "127.0.0.1:0"
	}
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return fmt.Errorf("无效监听地址：%w", err)
	}
	if host != "127.0.0.1" && host != "localhost" && host != "::1" {
		return fmt.Errorf("安全限制：仅允许绑定本机回环地址，拒绝 %q", addr)
	}
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	if _, port, pErr := net.SplitHostPort(ln.Addr().String()); pErr == nil {
		s.mu.Lock()
		s.boundPort = port
		s.mu.Unlock()
	}
	s.httpServer = &http.Server{Handler: s.Handler(), ReadHeaderTimeout: 10 * time.Second}
	if onReady != nil {
		onReady(ln.Addr().String(), s.token)
	}
	go s.runScheduler(ctx)
	go stats.RefreshPricesIfDue(s.opts.SupportDir)
	go func() {
		<-ctx.Done()
		shutCtx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		_ = s.httpServer.Shutdown(shutCtx)
	}()
	if err := s.httpServer.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
		return err
	}
	return nil
}

func (s *Server) notifyScheduleChange() {
	select {
	case s.schedWake <- struct{}{}:
	default:
	}
}

func (s *Server) runScheduler(ctx context.Context) {
	var ticker *time.Ticker
	var tickCh <-chan time.Time
	reset := func() {
		if ticker != nil {
			ticker.Stop()
			ticker, tickCh = nil, nil
		}
		cfg, exists, _, _ := s.snapshotConfig()
		if (exists || cfg.Onboarded) && cfg.BackupHours > 0 {
			ticker = time.NewTicker(time.Duration(cfg.BackupHours) * time.Hour)
			tickCh = ticker.C
		}
	}
	reset()
	defer func() {
		if ticker != nil {
			ticker.Stop()
		}
	}()
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.schedWake:
			reset()
		case <-tickCh:
			s.startBackupAsync()
		}
	}
}

func (s *Server) invalidateCache() {
	s.mu.Lock()
	s.cacheGen++
	s.sessionsCached = false
	s.sessionsCache = nil
	s.overviewCache = map[string]stats.OverviewData{}
	s.mediaCache = map[string]map[string]provider.Media{}
	s.mediaCacheBytes = 0
	s.mu.Unlock()
}

func (s *Server) loadSessions(cfg config.Config) []provider.Session {
	if s.opts.Registry == nil {
		return nil
	}
	readCached := func() ([]provider.Session, bool) {
		s.mu.RLock()
		defer s.mu.RUnlock()
		if s.sessionsCached && s.cachedBackupDir == cfg.BackupDir {
			out := make([]provider.Session, len(s.sessionsCache))
			copy(out, s.sessionsCache)
			return out, true
		}
		return nil, false
	}
	if out, ok := readCached(); ok {
		return out
	}

	s.loadMu.Lock()
	defer s.loadMu.Unlock()
	if out, ok := readCached(); ok {
		return out
	}
	s.mu.RLock()
	gen := s.cacheGen
	s.mu.RUnlock()

	dbPath := s.indexDBPath()
	// 优先只读打开读取 meta 缓存（WAL 模式零写锁阻塞，后台建索引时绝不击穿缓存触发全盘冷扫）
	var metaCache provider.MetaCache
	if roDB, rErr := index.Open(dbPath, true); rErr == nil {
		preloaded := index.CacheAll(roDB, "meta")
		_ = roDB.Close()
		metaCache = asyncMetaCache{dbPath: dbPath, preloaded: preloaded}
	} else if rwDB, wErr := index.Open(dbPath, false); wErr == nil {
		preloaded := index.CacheAll(rwDB, "meta")
		_ = rwDB.Close()
		metaCache = asyncMetaCache{dbPath: dbPath, preloaded: preloaded}
	}
	list := s.opts.Registry.ScanAllBackupsCached(cfg.BackupDir, metaCache)

	s.mu.Lock()
	if s.cacheGen == gen && s.cfg.BackupDir == cfg.BackupDir {
		s.sessionsCache = make([]provider.Session, len(list))
		copy(s.sessionsCache, list)
		s.cachedBackupDir = cfg.BackupDir
		s.sessionsCached = true
	}
	s.mu.Unlock()
	return list
}

type asyncMetaCache struct {
	dbPath    string
	preloaded map[string]string
}

func (c asyncMetaCache) LoadMetaCache() map[string]string { return c.preloaded }
func (c asyncMetaCache) SaveMetaCache(dirty map[string]string) {
	if len(dirty) == 0 || c.dbPath == "" {
		return
	}
	cp := make(map[string]string, len(dirty))
	for k, v := range dirty {
		cp[k] = v
	}
	go func() {
		if db, err := index.Open(c.dbPath, false); err == nil {
			_ = index.CacheUpsertBatch(db, "meta", cp)
			_ = db.Close()
		}
	}()
}

func (s *Server) loadOverview(cfg config.Config, week string) stats.OverviewData {
	readCached := func() (stats.OverviewData, bool) {
		s.mu.RLock()
		defer s.mu.RUnlock()
		if s.sessionsCached && s.cachedBackupDir == cfg.BackupDir {
			if ov, ok := s.overviewCache[week]; ok {
				return ov, true
			}
		}
		return stats.OverviewData{}, false
	}
	if ov, ok := readCached(); ok {
		return ov
	}

	s.overviewMu.Lock()
	defer s.overviewMu.Unlock()
	if ov, ok := readCached(); ok {
		return ov
	}
	s.mu.RLock()
	gen := s.cacheGen
	s.mu.RUnlock()

	sessions := s.loadSessions(cfg)
	dbPath := s.indexDBPath()
	commits := index.SessionCommits(dbPath)
	// 先以只读打开拿全量 stats 缓存，彻底避免被后台 index.Update 写锁打爆导致全盘冷扫；新增统计异步回写
	db, err := index.Open(dbPath, true)
	if err != nil {
		db, _ = index.Open(dbPath, false)
	}
	saveStats := func(dirty map[string]string) {
		if len(dirty) == 0 || dbPath == "" {
			return
		}
		cp := make(map[string]string, len(dirty))
		for k, v := range dirty {
			cp[k] = v
		}
		go func() {
			if wdb, wErr := index.Open(dbPath, false); wErr == nil {
				_ = index.CacheUpsertBatch(wdb, "stats", cp)
				_ = wdb.Close()
			}
		}()
	}
	ov := stats.BuildOverviewWithCacheFn(db, saveStats, cfg.BackupDir, s.opts.SupportDir, s.opts.Registry, sessions, commits, week)
	if db != nil {
		_ = db.Close()
	}

	s.mu.Lock()
	if s.cacheGen == gen && s.cachedBackupDir == cfg.BackupDir {
		if s.overviewCache == nil {
			s.overviewCache = map[string]stats.OverviewData{}
		}
		s.overviewCache[week] = ov
	}
	s.mu.Unlock()
	return ov
}

func (s *Server) routes() {
	s.mux.HandleFunc("POST /api/ticket", s.handleIssueTicket)
	s.mux.HandleFunc("GET /api/bootstrap", s.handleBootstrap)
	s.mux.HandleFunc("GET /api/sessions", s.handleSessions)
	s.mux.HandleFunc("GET /api/session", s.handleSession)
	s.mux.HandleFunc("GET /api/search", s.handleSearch)
	s.mux.HandleFunc("GET /api/overview", s.handleOverview)
	s.mux.HandleFunc("GET /api/storage", s.handleStorage)
	s.mux.HandleFunc("GET /api/settings", s.handleGetSettings)
	s.mux.HandleFunc("PUT /api/settings", s.handlePutSettings)
	s.mux.HandleFunc("POST /api/onboard/finish", s.handleOnboardFinish)
	s.mux.HandleFunc("POST /api/backup", s.handleBackup)
	s.mux.HandleFunc("POST /api/clean", s.handleClean)
	s.mux.HandleFunc("POST /api/session/rename", s.handleSessionRename)
	s.mux.HandleFunc("POST /api/session/restore", s.handleSessionRestore)
	s.mux.HandleFunc("POST /api/session/delete", s.handleSessionDelete)
	s.mux.HandleFunc("POST /api/session/move", s.handleSessionMove)
	s.mux.HandleFunc("GET /api/trash", s.handleGetTrash)
	s.mux.HandleFunc("POST /api/trash/restore", s.handleTrashRestore)
	s.mux.HandleFunc("POST /api/trash/purge", s.handleTrashPurge)
	s.mux.HandleFunc("POST /api/stats/forget", s.handleStatsForget)
	s.mux.HandleFunc("POST /api/dir/move", s.handleDirMove)
	s.mux.HandleFunc("POST /api/dir/guess", s.handleDirGuess)
	s.mux.HandleFunc("POST /api/cli/install", s.handleCLIInstall)
	s.mux.HandleFunc("GET /api/update/check", s.handleUpdateCheck)
	s.mux.HandleFunc("POST /api/update/install", s.handleUpdateInstall)
	s.mux.HandleFunc("POST /api/open-file", s.handleOpenFile)
	s.mux.HandleFunc("GET /api/media", s.handleMedia)
	s.mux.HandleFunc("GET /api/file-img", s.handleFileImg)
	s.mux.HandleFunc("GET /api/events", s.handleEvents)
	s.mux.HandleFunc("/", s.handleStatic)
}

// --- 安全与鉴权中间件 ---

func (s *Server) tokenMatch(cand string) bool {
	return len(cand) == len(s.token) && subtle.ConstantTimeCompare([]byte(cand), []byte(s.token)) == 1
}

// IssueTicket 签发 30 秒内有效的一次性短效浏览器握手票据，避免外部浏览器 URL 历史留存长期主 Token。
func (s *Server) IssueTicket() string {
	var b [24]byte
	if _, err := rand.Read(b[:]); err != nil {
		return ""
	}
	t := hex.EncodeToString(b[:])
	now := time.Now()
	s.ticketMu.Lock()
	for k, exp := range s.tickets {
		if now.After(exp) {
			delete(s.tickets, k)
		}
	}
	if len(s.tickets) >= 32 {
		s.tickets = map[string]time.Time{}
	}
	s.tickets[t] = now.Add(30 * time.Second)
	s.ticketMu.Unlock()
	return t
}

func (s *Server) redeemTicket(cand string) bool {
	if cand == "" {
		return false
	}
	now := time.Now()
	s.ticketMu.Lock()
	defer s.ticketMu.Unlock()
	exp, ok := s.tickets[cand]
	if ok {
		delete(s.tickets, cand)
	}
	return ok && !now.After(exp)
}

func (s *Server) handleIssueTicket(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"ticket": s.IssueTicket()})
}

func (s *Server) listenPort() string {
	s.mu.RLock()
	p := s.boundPort
	s.mu.RUnlock()
	return p
}

func (s *Server) allowedHost(reqHost string) bool {
	if reqHost == "" {
		return false
	}
	bound := s.listenPort()
	host, port, err := net.SplitHostPort(reqHost)
	if err != nil {
		if bound != "" {
			return false
		}
		h := strings.Trim(strings.ToLower(reqHost), "[]")
		return h == "127.0.0.1" || h == "localhost" || h == "::1"
	}
	h := strings.ToLower(host)
	if h != "127.0.0.1" && h != "localhost" && h != "::1" {
		return false
	}
	return bound == "" || port == bound
}

func (s *Server) cookieName(reqHost string) string {
	port := s.listenPort()
	if port == "" {
		if _, p, err := net.SplitHostPort(reqHost); err == nil {
			port = p
		}
	}
	if port != "" {
		return "echo_token_" + port
	}
	return "echo_token"
}

func (s *Server) setAuthCookie(w http.ResponseWriter, reqHost string) {
	http.SetCookie(w, &http.Cookie{
		Name: s.cookieName(reqHost), Value: s.token, Path: "/", HttpOnly: true, SameSite: http.SameSiteStrictMode,
	})
}

func (s *Server) hasAuthCookie(r *http.Request) bool {
	c, err := r.Cookie(s.cookieName(r.Host))
	return err == nil && s.tokenMatch(c.Value)
}

// isSameOrigin 严格校验 Origin 为已核验的本机回环权威 host:port（禁止拿未验 Host 自证）。
func (s *Server) isSameOrigin(origin, reqHost string) bool {
	if origin == "" {
		return true
	}
	u, err := url.Parse(origin)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") {
		return false
	}
	return s.allowedHost(u.Host) && s.allowedHost(reqHost) && strings.EqualFold(u.Host, reqHost)
}

func (s *Server) securityMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", DefaultCSP)

		if !s.allowedHost(r.Host) {
			writeError(w, http.StatusForbidden, "FORBIDDEN", "拒绝非本机回环 Host 请求")
			return
		}

		if strings.HasPrefix(r.URL.Path, "/api/") {
			isWrite := r.Method == http.MethodPost || r.Method == http.MethodPut || r.Method == http.MethodDelete || r.Method == http.MethodPatch
			if isWrite {
				if origin := r.Header.Get("Origin"); origin != "" && !s.isSameOrigin(origin, r.Host) {
					writeError(w, http.StatusForbidden, "FORBIDDEN", "拒绝跨站写请求")
					return
				}
				if !s.tokenMatch(r.Header.Get("X-Echo-Token")) {
					writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "缺少或无效的 X-Echo-Token")
					return
				}
			} else {
				hdrOK := s.tokenMatch(r.Header.Get("X-Echo-Token"))
				cookieOK := s.hasAuthCookie(r)
				ok := hdrOK || cookieOK || s.tokenMatch(r.URL.Query().Get("token"))
				if !ok {
					writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "未授权的访问请求")
					return
				}
				if hdrOK && !cookieOK {
					s.setAuthCookie(w, r.Host)
				}
			}
		} else if qTicket := r.URL.Query().Get("ticket"); qTicket != "" {
			if !s.redeemTicket(qTicket) {
				writeError(w, http.StatusUnauthorized, "UNAUTHORIZED", "握手票据无效或已过期")
				return
			}
			s.setAuthCookie(w, r.Host)
			q := r.URL.Query()
			q.Del("ticket")
			dest := r.URL.Path
			if dest == "" {
				dest = "/"
			}
			if enc := q.Encode(); enc != "" {
				dest += "?" + enc
			}
			http.Redirect(w, r, dest, http.StatusFound)
			return
		} else if qTok := r.URL.Query().Get("token"); qTok != "" && s.tokenMatch(qTok) {
			s.setAuthCookie(w, r.Host)
		}
		next.ServeHTTP(w, r)
	})
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func writeError(w http.ResponseWriter, status int, code, msg string) {
	writeJSON(w, status, map[string]string{"error": msg, "code": code})
}

func decodeJSON(r *http.Request, dst any) error {
	defer r.Body.Close()
	return json.NewDecoder(io.LimitReader(r.Body, 4<<20)).Decode(dst)
}

// --- SSE 事件广播 ---

func (s *Server) broadcast(event, payload string) {
	ev := sseEvent{Name: event, Data: payload}
	critical := event != "progress"
	s.sseMu.Lock()
	defer s.sseMu.Unlock()
	for c := range s.sseClients {
		select {
		case c.ch <- ev:
		default:
			if critical {
				select {
				case <-c.ch:
				default:
				}
				select {
				case c.ch <- ev:
				default:
				}
			}
		}
	}
}

func (s *Server) broadcastJSON(event string, v any) {
	if b, err := json.Marshal(v); err == nil {
		s.broadcast(event, string(b))
	}
}

func (s *Server) handleEvents(w http.ResponseWriter, r *http.Request) {
	flusher, ok := w.(http.Flusher)
	if !ok {
		writeError(w, http.StatusInternalServerError, "INTERNAL", "当前连接不支持事件流")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("Connection", "keep-alive")
	w.WriteHeader(http.StatusOK)
	flusher.Flush()

	client := &sseClient{ch: make(chan sseEvent, 32)}
	s.sseMu.Lock()
	s.sseClients[client] = true
	s.sseMu.Unlock()
	defer func() {
		s.sseMu.Lock()
		delete(s.sseClients, client)
		s.sseMu.Unlock()
	}()

	keepalive := time.NewTicker(25 * time.Second)
	defer keepalive.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case ev := <-client.ch:
			fmt.Fprintf(w, "event: %s\ndata: %s\n\n", ev.Name, ev.Data)
			flusher.Flush()
		case <-keepalive.C:
			_, _ = io.WriteString(w, ": ping\n\n")
			flusher.Flush()
		}
	}
}

// --- 静态网页白名单路由 ---

var staticAllowedExts = map[string]bool{
	".html": true, ".js": true, ".mjs": true, ".css": true, ".svg": true, ".png": true,
	".jpg": true, ".jpeg": true, ".webp": true, ".ico": true, ".json": true, ".woff2": true, ".txt": true,
}

func (s *Server) handleStatic(w http.ResponseWriter, r *http.Request) {
	if s.opts.WebFS == nil {
		http.NotFound(w, r)
		return
	}
	rawPath := r.URL.Path
	if rawPath == "/" || rawPath == "" {
		rawPath = "/index.html"
	}
	if strings.Contains(rawPath, "..") || strings.ContainsRune(rawPath, '\\') || strings.ContainsRune(rawPath, '\x00') {
		writeError(w, http.StatusBadRequest, "BAD_REQUEST", "非法静态资源路径")
		return
	}
	clean := strings.TrimPrefix(path.Clean("/"+rawPath), "/")
	if clean == "" || clean == "." {
		clean = "index.html"
	}
	for _, seg := range strings.Split(clean, "/") {
		if strings.HasPrefix(seg, ".") {
			http.NotFound(w, r)
			return
		}
	}
	ext := strings.ToLower(path.Ext(clean))
	if !staticAllowedExts[ext] {
		http.NotFound(w, r)
		return
	}
	data, err := fs.ReadFile(s.opts.WebFS, clean)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	ct := mime.TypeByExtension(ext)
	if ext == ".js" || ext == ".mjs" {
		ct = "text/javascript; charset=utf-8"
	} else if ct == "" {
		ct = "application/octet-stream"
	}
	sum := sha256.Sum256(data)
	etag := `"` + hex.EncodeToString(sum[:8]) + `"`
	w.Header().Set("Content-Type", ct)
	w.Header().Set("ETag", etag)
	w.Header().Set("Cache-Control", "no-cache")
	if strings.TrimSpace(r.Header.Get("If-None-Match")) == etag {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(data)
}
