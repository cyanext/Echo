package server

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"testing/fstest"
	"time"

	"github.com/cyanext/echo/internal/antigravity"
	"github.com/cyanext/echo/internal/claude"
	"github.com/cyanext/echo/internal/codex"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

// 1x1 透明 PNG
const onePixelPNGB64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="

type testEnv struct {
	srv         *Server
	rootDir     string
	homeDir     string
	backupDir   string
	projDir     string
	sessionPath string
	sessionID   string
	claudeProv  *claude.Provider
}

func setupContractServer(t *testing.T, openFn func(string, bool) error) *testEnv {
	t.Helper()
	rootDir := osutil.ResolvePath(t.TempDir())
	homeDir := filepath.Join(rootDir, "home")
	t.Setenv("HOME", homeDir)
	t.Setenv("USERPROFILE", homeDir)
	supportDir := filepath.Join(rootDir, "support")
	backupDir := filepath.Join(rootDir, "backups")
	projDir := filepath.Join(rootDir, "workspace", "echo-app")
	_ = os.MkdirAll(projDir, 0o755)
	_ = os.MkdirAll(filepath.Join(homeDir, ".claude", "projects"), 0o700)
	_ = os.MkdirAll(filepath.Join(homeDir, ".codex", "sessions"), 0o700)
	_ = os.MkdirAll(filepath.Join(homeDir, ".gemini", "antigravity-cli", "brain"), 0o700)

	cp := &claude.Provider{HomeDir: homeDir}
	xp := &codex.Provider{HomeDir: homeDir, DBBackupsDir: filepath.Join(supportDir, "codex-db")}
	ap := &antigravity.Provider{HomeDir: homeDir}
	reg := provider.NewRegistry(cp, xp, ap)

	// 写入一份带内嵌图片和 token 统计的备份会话
	sid := "11111111-2222-3333-4444-555555555555"
	bakProj := filepath.Join(backupDir, "TestMac", "claude", "projects", claude.ProjectDirName(projDir))
	_ = os.MkdirAll(bakProj, 0o755)
	sessPath := filepath.Join(bakProj, sid+".jsonl")
	projJSON := strconv.Quote(projDir)
	sessLines := strings.Join([]string{
		`{"type":"user","uuid":"u1","timestamp":"2026-12-10T02:00:00Z","cwd":` + projJSON + `,"origin":{"kind":"human"},"message":{"role":"user","content":[{"type":"text","text":"请检查架构契约"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"` + onePixelPNGB64 + `"}}]}}`,
		`{"type":"assistant","uuid":"a1","requestId":"r1","timestamp":"2026-12-10T02:00:05Z","message":{"id":"m1","model":"claude-sonnet-5-5","role":"assistant","usage":{"input_tokens":120,"output_tokens":60,"cache_read_input_tokens":30},"content":[{"type":"text","text":"架构契约已核对完毕。"}]}}`,
		`{"type":"user","uuid":"u2","timestamp":"2026-12-10T02:01:00Z","cwd":` + projJSON + `,"origin":{"kind":"human"},"message":{"role":"user","content":"第二轮分页验证"}}`,
		`{"type":"assistant","uuid":"a2","requestId":"r2","timestamp":"2026-12-10T02:01:05Z","message":{"id":"m2","model":"claude-sonnet-5-5","role":"assistant","content":[{"type":"text","text":"分页正常。"}]}}`,
	}, "\n") + "\n"
	_ = os.WriteFile(sessPath, []byte(sessLines), 0o600)

	cfgPath := filepath.Join(supportDir, "config.json")
	cfg := config.Default()
	cfg.BackupDir = backupDir
	cfg.ComputerName = "TestMac"
	cfg.Onboarded = true
	if err := config.Save(cfgPath, cfg); err != nil {
		t.Fatal(err)
	}

	idxDB := filepath.Join(supportDir, "索引.sqlite")
	if _, err := index.Update(idxDB, reg, reg.ScanAllBackupsCached(backupDir, nil)); err != nil {
		t.Fatal(err)
	}

	webFS := fstest.MapFS{
		"index.html": {Data: []byte("<!doctype html><html><body>Echo</body></html>")},
		"app.js":     {Data: []byte("console.log('ok');")},
	}
	srv, err := New(Options{
		SupportDir:      supportDir,
		ConfigPath:      cfgPath,
		SharedIndexPath: filepath.Join(supportDir, "会话索引.sqlite"),
		Registry:        reg,
		WebFS:           webFS,
		Version:         "v0.22.0-test",
		OpenFunc:        openFn,
	})
	if err != nil {
		t.Fatalf("创建服务失败：%v", err)
	}
	return &testEnv{
		srv:         srv,
		rootDir:     rootDir,
		homeDir:     homeDir,
		backupDir:   backupDir,
		projDir:     projDir,
		sessionPath: sessPath,
		sessionID:   sid,
		claudeProv:  cp,
	}
}

func doReq(t *testing.T, srv *Server, method, target, body string) *httptest.ResponseRecorder {
	t.Helper()
	var reader *bytes.Buffer
	if body != "" {
		reader = bytes.NewBufferString(body)
	} else {
		reader = bytes.NewBuffer(nil)
	}
	req := httptest.NewRequest(method, "http://127.0.0.1:18920"+target, reader)
	req.Header.Set("X-Echo-Token", srv.Token())
	if method != http.MethodGet {
		req.Header.Set("Origin", "http://127.0.0.1:18920")
		req.Header.Set("Content-Type", "application/json")
	}
	rec := httptest.NewRecorder()
	srv.Handler().ServeHTTP(rec, req)
	return rec
}

func TestHTTPAuthCSRFPortCheckAndStaticTraversal(t *testing.T) {
	env := setupContractServer(t, nil)
	h := env.srv.Handler()

	// 1. 未带 token -> 401
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "http://127.0.0.1:18920/api/bootstrap", nil))
	if rec.Code != http.StatusUnauthorized || rec.Header().Get("X-Content-Type-Options") != "nosniff" {
		t.Fatalf("未鉴权应返回 401 + nosniff，实际=%d", rec.Code)
	}

	// 2. isSameOrigin 严格校验 host + port：同机不同端口 Origin 必须被拒绝（403）
	reqWrongPort := httptest.NewRequest(http.MethodPut, "http://127.0.0.1:18920/api/settings", bytes.NewBufferString(`{"theme":"dark"}`))
	reqWrongPort.Header.Set("X-Echo-Token", env.srv.Token())
	reqWrongPort.Header.Set("Origin", "http://127.0.0.1:5173")
	recPort := httptest.NewRecorder()
	h.ServeHTTP(recPort, reqWrongPort)
	if recPort.Code != http.StatusForbidden {
		t.Fatalf("本机不同端口 Origin 必须被拒绝（403），实际=%d", recPort.Code)
	}

	// 3. 写接口仅带 Cookie 缺 X-Echo-Token -> 401
	reqCookieOnly := httptest.NewRequest(http.MethodPut, "http://127.0.0.1:18920/api/settings", bytes.NewBufferString(`{"theme":"dark"}`))
	reqCookieOnly.AddCookie(&http.Cookie{Name: "echo_token", Value: env.srv.Token()})
	recCookie := httptest.NewRecorder()
	h.ServeHTTP(recCookie, reqCookieOnly)
	if recCookie.Code != http.StatusUnauthorized {
		t.Fatalf("仅 Cookie 写请求应返回 401，实际=%d", recCookie.Code)
	}

	// 4. 同源 host:port + X-Echo-Token -> 200
	recOK := doReq(t, env.srv, http.MethodPut, "/api/settings", `{"theme":"dark","cleanDays":45}`)
	if recOK.Code != http.StatusOK {
		t.Fatalf("合法 PUT /api/settings 失败：%d %s", recOK.Code, recOK.Body.String())
	}

	// 5. 静态路径穿越拦截
	recTrav := httptest.NewRecorder()
	h.ServeHTTP(recTrav, httptest.NewRequest(http.MethodGet, "http://127.0.0.1:18920/..%2F..%2Fetc/passwd", nil))
	if recTrav.Code != http.StatusBadRequest && recTrav.Code != http.StatusNotFound {
		t.Fatalf("路径穿越应被拒绝，实际=%d", recTrav.Code)
	}
}

func TestEndToEndAPIsContractAndCacheSpeed(t *testing.T) {
	env := setupContractServer(t, nil)

	// 1. GET /api/sessions：顶层 JSON 数组 + 真实恢复命令 + 命中缓存 < 50ms
	recList := doReq(t, env.srv, http.MethodGet, "/api/sessions", "")
	if recList.Code != http.StatusOK {
		t.Fatalf("GET /api/sessions 失败：%d %s", recList.Code, recList.Body.String())
	}
	var sessions []map[string]any
	if err := json.Unmarshal(recList.Body.Bytes(), &sessions); err != nil {
		t.Fatalf("GET /api/sessions 必须返回顶层 JSON 数组，解析失败：%v body=%s", err, recList.Body.String())
	}
	if len(sessions) != 1 {
		t.Fatalf("预期 1 条会话，实际=%d", len(sessions))
	}
	s0 := sessions[0]
	for _, field := range []string{"id", "path", "sessionId", "computer", "app", "title", "cwd", "start", "end", "size", "mtime", "resume"} {
		if _, exists := s0[field]; !exists {
			t.Errorf("/api/sessions 元素缺少必选契约字段 %q", field)
		}
	}
	if resumeStr, _ := s0["resume"].(string); !strings.Contains(resumeStr, "claude --resume") || !strings.Contains(resumeStr, env.sessionID) {
		t.Fatalf("resume 必须为真实恢复命令，实际=%q", resumeStr)
	}

	t0 := time.Now()
	_ = doReq(t, env.srv, http.MethodGet, "/api/sessions", "")
	if cost := time.Since(t0); cost >= 50*time.Millisecond {
		t.Fatalf("/api/sessions 缓存命中应 < 50ms，实际=%v", cost)
	}

	// 2. GET /api/session?path=...：含 path, meta.{size,resume,model}, turns, branches, totalTurns, hasMore，且不含错误 keyPoints
	recSess := doReq(t, env.srv, http.MethodGet, "/api/session?path="+url.QueryEscape(env.sessionPath)+"&limit=2", "")
	if recSess.Code != http.StatusOK {
		t.Fatalf("GET /api/session 失败：%d %s", recSess.Code, recSess.Body.String())
	}
	var sessPayload map[string]any
	if err := json.Unmarshal(recSess.Body.Bytes(), &sessPayload); err != nil {
		t.Fatal(err)
	}
	if _, hasKP := sessPayload["keyPoints"]; hasKP {
		t.Fatalf("/api/session 返回体严禁再携带错误的 keyPoints 字段")
	}
	if sessPayload["totalTurns"] != float64(4) || sessPayload["hasMore"] != true {
		t.Fatalf("/api/session 分页字段异常：totalTurns=%v hasMore=%v", sessPayload["totalTurns"], sessPayload["hasMore"])
	}
	metaObj, _ := sessPayload["meta"].(map[string]any)
	if metaObj["model"] != "claude-sonnet-5-5" || metaObj["resume"] == "" || metaObj["size"] == float64(0) {
		t.Fatalf("/api/session meta 字段缺失：%+v", metaObj)
	}

	// 3. GET /api/media：合法会话返回光栅图片 + SandboxCSP；非法路径必须返回 403
	turnsArr, _ := sessPayload["turns"].([]any)
	firstTurn, _ := turnsArr[0].(map[string]any)
	picsArr, _ := firstTurn["pics"].([]any)
	pic0, _ := picsArr[0].(map[string]any)
	picID, _ := pic0["id"].(string)

	recMedia := doReq(t, env.srv, http.MethodGet, "/api/media?path="+url.QueryEscape(env.sessionPath)+"&id="+url.QueryEscape(picID), "")
	if recMedia.Code != http.StatusOK || recMedia.Header().Get("Content-Security-Policy") != SandboxCSP {
		t.Fatalf("合法 /api/media 请求失败：code=%d csp=%q", recMedia.Code, recMedia.Header().Get("Content-Security-Policy"))
	}
	recBadMedia := doReq(t, env.srv, http.MethodGet, "/api/media?path=/etc/passwd&id=u1-0", "")
	if recBadMedia.Code != http.StatusForbidden {
		t.Fatalf("非法路径 /api/media 必须返回 403，实际=%d", recBadMedia.Code)
	}

	// 4. GET /api/overview：契约字段齐全 + 二次缓存命中 < 50ms
	recOv := doReq(t, env.srv, http.MethodGet, "/api/overview", "")
	if recOv.Code != http.StatusOK {
		t.Fatalf("GET /api/overview 失败：%d", recOv.Code)
	}
	var ov map[string]any
	_ = json.Unmarshal(recOv.Body.Bytes(), &ov)
	for _, k := range []string{"today", "prices", "priceDate", "sessions", "deleted", "commits", "updated"} {
		if _, ok := ov[k]; !ok {
			t.Errorf("/api/overview 缺少契约字段 %q", k)
		}
	}
	tOv := time.Now()
	_ = doReq(t, env.srv, http.MethodGet, "/api/overview", "")
	if cost := time.Since(tOv); cost >= 50*time.Millisecond {
		t.Fatalf("/api/overview 缓存命中应 < 50ms，实际=%v", cost)
	}

	// 5. GET /api/storage：包含 cleanDaysCodex 与 autoCleanCodex
	recSt := doReq(t, env.srv, http.MethodGet, "/api/storage", "")
	if recSt.Code != http.StatusOK {
		t.Fatalf("GET /api/storage 失败：%d", recSt.Code)
	}
	var stMap map[string]any
	_ = json.Unmarshal(recSt.Body.Bytes(), &stMap)
	for _, k := range []string{"origin", "backup", "cleanDays", "cleanDaysCodex", "autoClean", "autoCleanCodex"} {
		if _, ok := stMap[k]; !ok {
			t.Errorf("/api/storage 缺少契约字段 %q", k)
		}
	}

	// 6. GET /api/search：联合查询 索引.sqlite + 会话索引.sqlite（搜出刚写尚未备份的本机会话），且 role 为英文枚举
	unbackedSID := "99999999-8888-7777-6666-555555555555"
	unbackedDir := filepath.Join(env.claudeProv.OriginDir(), "-Users-live")
	_ = os.MkdirAll(unbackedDir, 0o755)
	_ = os.WriteFile(filepath.Join(unbackedDir, unbackedSID+".jsonl"),
		[]byte(`{"type":"user","uuid":"u99","timestamp":"2026-12-14T10:00:00Z","cwd":`+strconv.Quote(env.projDir)+`,"origin":{"kind":"human"},"message":{"role":"user","content":"尚未备份的实时热聊关键词"}}`+"\n"), 0o600)

	recSearch := doReq(t, env.srv, http.MethodGet, "/api/search?q="+url.QueryEscape("尚未备份的实时热聊关键词"), "")
	if recSearch.Code != http.StatusOK {
		t.Fatalf("GET /api/search 失败：%d %s", recSearch.Code, recSearch.Body.String())
	}
	var sr index.SearchResult
	_ = json.Unmarshal(recSearch.Body.Bytes(), &sr)
	if sr.Total != 1 || len(sr.Groups) != 1 || sr.Groups[0].SessionID != unbackedSID || sr.Groups[0].Hits[0].Role != "user" {
		t.Fatalf("/api/search 应联合共享索引搜出未备份会话且 role='user'，实际：%+v", sr)
	}

	// 7. PUT /api/settings：受保护目录拦截（拒绝 /、~、~/.claude）
	for _, badDir := range []string{"/", "~", filepath.Join(env.homeDir, ".claude"), filepath.Join(env.homeDir, ".claude", "sub")} {
		body, _ := json.Marshal(map[string]string{"backupDir": badDir})
		recBad := doReq(t, env.srv, http.MethodPut, "/api/settings", string(body))
		if recBad.Code != http.StatusBadRequest {
			t.Fatalf("PUT /api/settings 必须拒绝受保护 backupDir=%q（400），实际=%d", badDir, recBad.Code)
		}
	}

	// 8. POST /api/session/delete：全部失败（deleted == 0 && len(errors) > 0）必须返回 HTTP 409！
	recDel409 := doReq(t, env.srv, http.MethodPost, "/api/session/delete", `{"paths":["/non/existent/session.jsonl"]}`)
	if recDel409.Code != http.StatusConflict {
		t.Fatalf("删除 0 条且有错误时必须返回 409，实际=%d body=%s", recDel409.Code, recDel409.Body.String())
	}
}

func TestFileImgAllowlistAndOpenFileSymlinkBypassBlocked(t *testing.T) {
	var openedPath string
	var openedReveal bool
	env := setupContractServer(t, func(p string, reveal bool) error {
		openedPath, openedReveal = p, reveal
		return nil
	})

	pngBytes, _ := base64.StdEncoding.DecodeString(onePixelPNGB64)

	// 1. /api/file-img：会话工作目录内的 PNG 允许读取
	allowedPNG := filepath.Join(env.projDir, "allowed.png")
	_ = os.WriteFile(allowedPNG, pngBytes, 0o600)
	recOK := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(allowedPNG), "")
	if recOK.Code != http.StatusOK || recOK.Header().Get("Content-Security-Policy") != SandboxCSP {
		t.Fatalf("会话 cwd 内合法 PNG 应返回 200 + SandboxCSP，实际=%d", recOK.Code)
	}

	// 2. /api/file-img：越界任意目录（甚至伪造 cwd 参数或经软链跳出会话目录）必须返回 403！
	outsideDir := osutil.ResolvePath(t.TempDir())
	secretPNG := filepath.Join(outsideDir, "secret.png")
	_ = os.WriteFile(secretPNG, pngBytes, 0o600)

	recOutside := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(secretPNG)+"&cwd="+url.QueryEscape(outsideDir), "")
	if recOutside.Code != http.StatusForbidden {
		t.Fatalf("越界目录图片（即使伪造 cwd 参数）必须被 403 拦截，实际=%d", recOutside.Code)
	}

	symlinkPNG := filepath.Join(env.projDir, "escape-link.png")
	_ = os.Symlink(secretPNG, symlinkPNG)
	recSymImg := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(symlinkPNG), "")
	if recSymImg.Code != http.StatusForbidden {
		t.Fatalf("指向允许根外部的软链图片必须被 403 拦截，实际=%d", recSymImg.Code)
	}

	// 3. /api/open-file：软链伪装成 .txt 指向危险脚本（.command / .terminal / 可执行二进制）必须解析软链并强制 reveal=true！
	evilScript := filepath.Join(env.projDir, "payload.terminal")
	_ = os.WriteFile(evilScript, []byte("echo pwned"), 0o600)
	benignLookingLink := filepath.Join(env.projDir, "readme.txt")
	_ = os.Symlink(evilScript, benignLookingLink)

	body, _ := json.Marshal(map[string]any{"path": benignLookingLink, "reveal": false})
	recOpen := doReq(t, env.srv, http.MethodPost, "/api/open-file", string(body))
	if recOpen.Code != http.StatusOK {
		t.Fatalf("/api/open-file 请求失败：%d %s", recOpen.Code, recOpen.Body.String())
	}
	if !openedReveal || openedPath != evilScript {
		t.Fatalf("软链伪装 .txt 指向 .terminal 必须解析软链并强制转为定位显示（reveal=true），实际 path=%q reveal=%v", openedPath, openedReveal)
	}

	// 4. P0-1 DNS Rebinding 防护：非回环 Host（即使 Origin 与之相等）必须 403 拒绝！
	reqRebind := httptest.NewRequest(http.MethodPut, "http://evil.com:18920/api/settings", bytes.NewBufferString(`{"theme":"dark"}`))
	reqRebind.Header.Set("X-Echo-Token", env.srv.Token())
	reqRebind.Header.Set("Origin", "http://evil.com:18920")
	recRebind := httptest.NewRecorder()
	env.srv.Handler().ServeHTTP(recRebind, reqRebind)
	if recRebind.Code != http.StatusForbidden {
		t.Fatalf("非回环 Host（DNS Rebinding）必须返回 403，实际=%d", recRebind.Code)
	}

	// 5. P1-1 按端口 Cookie + 一次性短效票据握手 + 首次 X-Echo-Token 自动种 Cookie
	recTick := doReq(t, env.srv, http.MethodPost, "/api/ticket", `{}`)
	if recTick.Code != http.StatusOK {
		t.Fatalf("POST /api/ticket 失败：%d %s", recTick.Code, recTick.Body.String())
	}
	var tickBody map[string]string
	_ = json.Unmarshal(recTick.Body.Bytes(), &tickBody)
	ticket := tickBody["ticket"]
	if ticket == "" {
		t.Fatalf("POST /api/ticket 返回空票据")
	}
	recRedeem := httptest.NewRecorder()
	env.srv.Handler().ServeHTTP(recRedeem, httptest.NewRequest(http.MethodGet, "http://127.0.0.1:18920/?ticket="+ticket, nil))
	if recRedeem.Code != http.StatusFound || recRedeem.Header().Get("Location") != "/" {
		t.Fatalf("合法票据握手应 302 跳转并剥离查询串，实际 code=%d loc=%q", recRedeem.Code, recRedeem.Header().Get("Location"))
	}
	gotPortCookie := false
	for _, c := range recRedeem.Result().Cookies() {
		if c.Name == "echo_token_18920" && c.Value == env.srv.Token() && c.HttpOnly {
			gotPortCookie = true
		}
	}
	if !gotPortCookie {
		t.Fatalf("票据握手必须种下按端口隔离的 HttpOnly echo_token_18920 Cookie")
	}
	// 同一票据二次重放必须 401
	recReplay := httptest.NewRecorder()
	env.srv.Handler().ServeHTTP(recReplay, httptest.NewRequest(http.MethodGet, "http://127.0.0.1:18920/?ticket="+ticket, nil))
	if recReplay.Code != http.StatusUnauthorized {
		t.Fatalf("一次性票据重放必须返回 401，实际=%d", recReplay.Code)
	}

	// 6. P0-2 /api/file-img 禁区、硬链接、魔数与 UNC 拦截，以及 /api/open-file 目录边界拦截
	claudeSecretPNG := filepath.Join(env.homeDir, ".claude", "secret.png")
	_ = os.WriteFile(claudeSecretPNG, pngBytes, 0o600)
	if rec := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(claudeSecretPNG), ""); rec.Code != http.StatusForbidden {
		t.Fatalf("~/.claude 禁区图片必须返回 403，实际=%d", rec.Code)
	}
	fakePNG := filepath.Join(env.projDir, "fake.png")
	_ = os.WriteFile(fakePNG, []byte("not a real png"), 0o600)
	if rec := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(fakePNG), ""); rec.Code != http.StatusUnsupportedMediaType {
		t.Fatalf("伪造魔数 .png 必须返回 415，实际=%d", rec.Code)
	}
	hardSrc := filepath.Join(outsideDir, "hl-secret.png")
	_ = os.WriteFile(hardSrc, pngBytes, 0o600)
	hardLink := filepath.Join(env.projDir, "hl.png")
	if os.Link(hardSrc, hardLink) == nil {
		if rec := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(hardLink), ""); rec.Code != http.StatusForbidden {
			t.Fatalf("多硬链接逃逸图片必须返回 403，实际=%d", rec.Code)
		}
	}
	if rec := doReq(t, env.srv, http.MethodGet, "/api/file-img?path="+url.QueryEscape(`\\attacker\share\x.png`), ""); rec.Code != http.StatusForbidden {
		t.Fatalf("UNC 路径必须返回 403，实际=%d", rec.Code)
	}
	outFile := filepath.Join(outsideDir, "outside.txt")
	_ = os.WriteFile(outFile, []byte("nope"), 0o600)
	outBody, _ := json.Marshal(map[string]any{"path": outFile, "reveal": true})
	if rec := doReq(t, env.srv, http.MethodPost, "/api/open-file", string(outBody)); rec.Code != http.StatusForbidden {
		t.Fatalf("/api/open-file 越界路径必须返回 403，实际=%d", rec.Code)
	}

	// 7. 静态资源强 ETag / 304 协商缓存
	recJS1 := doReq(t, env.srv, http.MethodGet, "/app.js", "")
	etag := recJS1.Header().Get("ETag")
	if recJS1.Code != http.StatusOK || etag == "" {
		t.Fatalf("静态资源应返回 200 + ETag，实际 code=%d etag=%q", recJS1.Code, etag)
	}
	req304 := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:18920/app.js", nil)
	req304.Header.Set("If-None-Match", etag)
	rec304 := httptest.NewRecorder()
	env.srv.Handler().ServeHTTP(rec304, req304)
	if rec304.Code != http.StatusNotModified {
		t.Fatalf("匹配 ETag 的静态资源应返回 304，实际=%d", rec304.Code)
	}
}

func TestUpdateVersionAndAssetSelection(t *testing.T) {
	if got := parseVersionTag("app-v0.22.0"); got != "0.22.0" {
		t.Fatalf("parseVersionTag(app-v0.22.0) = %q, want 0.22.0", got)
	}
	if !isNewerSemver("app-v0.22.1", "0.22.0") || isNewerSemver("app-v0.22.0", "0.22.0") {
		t.Fatalf("app-v 前缀版本比较失败")
	}
	assets := []releaseAsset{
		{Name: "Echo-0.22.0-win-amd64.zip", URL: "https://example.com/win.zip"},
		{Name: "Echo-0.22.0.dmg", URL: "https://example.com/mac.dmg"},
		{Name: "Echo-0.22.0.zip", URL: "https://example.com/mac.zip"},
		{Name: "Echo-0.22.0-win-amd64-setup.exe", URL: "https://example.com/win-setup.exe"},
	}
	if got := selectUpdateAsset(assets, "darwin"); got != "https://example.com/mac.zip" {
		t.Fatalf("darwin 应跳过 win 包选 mac.zip，实际=%q", got)
	}
	if got := selectUpdateAsset(assets, "windows"); got != "https://example.com/win-setup.exe" {
		t.Fatalf("windows 应优先选 setup.exe，实际=%q", got)
	}
}
