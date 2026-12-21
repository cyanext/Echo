package cli

import (
	"encoding/json"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/index"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sharedindex"
	"github.com/cyanext/echo/internal/stats"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

func (app *App) callerLimits() map[string]int {
	if app.Registry == nil {
		return nil
	}
	for _, p := range app.Registry.All() {
		if key := p.Caps().EnvSessionIDKey; key != "" {
			if sid := strings.TrimSpace(os.Getenv(key)); sid != "" {
				if lim := index.CallerBranchLimits(app.indexDBPath(), sid); len(lim) > 0 {
					return lim
				}
				// 未备份的新分支会话实时直读本机原会话首轮分支标记，防止泄密父会话未来轮次
				if orig := p.FindOriginSession(sid); orig != "" {
					if tr, err := p.ParseConversation(orig, ""); err == nil {
						if parentID, forkTurn, forkLn := index.DetectBranchParent(tr.Turns, sid); parentID != "" {
							fullParent, maxLn := index.ResolveParentForkLine(app.indexDBPath(), parentID, forkTurn, forkLn)
							if maxLn > 0 {
								return map[string]int{fullParent: maxLn}
							}
						}
					}
				}
			}
		}
	}
	return nil
}

// parseBJDate 解析 2026-11-16 / 2026/11/16 / 11-16 / 7d 为北京时间日期 YYYY-MM-DD 与起止 UTC RFC3339。
func parseBJDate(raw string, isEnd bool, now time.Time) (day, isoUTC string, ok bool) {
	s := strings.TrimSpace(raw)
	if s == "" {
		return "", "", false
	}
	nowBJ := now.In(bjZone)
	var t time.Time
	if strings.HasSuffix(strings.ToLower(s), "d") {
		if n, err := strconv.Atoi(s[:len(s)-1]); err == nil && n > 0 {
			d := nowBJ.AddDate(0, 0, -(n - 1))
			t = time.Date(d.Year(), d.Month(), d.Day(), 0, 0, 0, 0, bjZone)
		} else {
			return "", "", false
		}
	} else {
		norm := strings.ReplaceAll(s, "/", "-")
		if len(strings.Split(norm, "-")) == 2 {
			norm = fmt.Sprintf("%04d-%s", nowBJ.Year(), norm)
		}
		if len(norm) >= 10 {
			if pt, ok2 := provider.ParseTime(s); ok2 && strings.Contains(s, "T") {
				if isEnd {
					return pt.In(bjZone).Format("2006-01-02"), pt.UTC().Format(time.RFC3339), true
				}
				return pt.In(bjZone).Format("2006-01-02"), pt.UTC().Format(time.RFC3339), true
			}
		}
		dt, err := time.ParseInLocation("2006-1-2", norm, bjZone)
		if err != nil {
			return "", "", false
		}
		t = dt
	}
	day = t.Format("2006-01-02")
	if isEnd {
		t = time.Date(t.Year(), t.Month(), t.Day(), 23, 59, 59, 0, bjZone)
	}
	return day, t.UTC().Format(time.RFC3339), true
}

func matchProject(cwd, proj string) bool {
	if proj == "" {
		return true
	}
	lowP := strings.ToLower(proj)
	return strings.Contains(strings.ToLower(cwd), lowP) || strings.Contains(strings.ToLower(filepath.Base(cwd)), lowP)
}

func (app *App) resolveSession(cfg config.Config, ref string) (provider.Session, error) {
	baseRef, _, _ := strings.Cut(ref, "#")
	sessions := app.loadSessions(cfg)
	var matches []provider.Session
	for _, s := range sessions {
		if s.Path == baseRef || s.SessionID == baseRef || strings.HasPrefix(s.SessionID, baseRef) {
			matches = append(matches, s)
		}
	}
	if len(matches) == 0 && app.Registry != nil {
		// 回退查找本机刚聊尚未备份的原会话
		for _, p := range app.Registry.All() {
			entries, _ := p.ScanSharedFiles()
			for sid, e := range entries {
				if sid == baseRef || strings.HasPrefix(sid, baseRef) {
					meta, _ := p.ReadMeta(e.Path)
					st, _ := provider.FileStampOf(e.Path)
					matches = append(matches, provider.Session{
						Path: e.Path, SessionID: sid, Computer: cfg.ComputerName, App: p.Source(), Size: st.Size, Mtime: st.Mtime, Meta: meta,
					})
				}
			}
		}
	}
	if len(matches) == 0 {
		return provider.Session{}, fmt.Errorf("找不到会话：%s", baseRef)
	}
	for _, m := range matches {
		if m.SessionID == baseRef || m.Path == baseRef {
			return m, nil
		}
	}
	return matches[0], nil
}

func (app *App) cmdSearch(a parsedArgs) (string, error) {
	query := strings.TrimSpace(strings.Join(a.pos, " "))
	if query == "" {
		return "", errors.New("用法：ech search <关键词> [--agent/--app ...] [--computer ...] [--since/--from ...] [--until ...] [--project ...] [--session ...]")
	}
	cfg := app.loadConfig()
	sessions := app.loadSessions(cfg)
	fApp := a.firstOpt("agent", "app")
	fProj := a.firstOpt("project", "dir")
	fSess := strings.TrimSpace(a.opt["session"])
	_, fromUTC, _ := parseBJDate(a.firstOpt("since", "from"), false, app.now())
	_, untilUTC, _ := parseBJDate(a.opt["until"], true, app.now())
	if fromUTC == "" {
		fromUTC = a.firstOpt("since", "from")
	}
	if untilUTC == "" {
		untilUTC = a.opt["until"]
	}
	limit, _ := strconv.Atoi(a.opt["limit"])
	if limit <= 0 {
		limit = 200
	}

	sh := sharedindex.NewFromRegistry(app.SharedIndexPath, app.Registry.SharedMetaRoot(), app.Registry)
	res, err := index.SearchCombined(app.indexDBPath(), sh, app.Registry, cfg.ComputerName, sessions, index.SearchOpts{
		Query: query, App: fApp, Computer: a.opt["computer"], From: fromUTC, Until: untilUTC, Limit: limit,
	})
	if err != nil {
		return "", err
	}
	limits := app.callerLimits()
	var keptGroups []index.SearchGroup
	total := 0
	for _, g := range res.Groups {
		if fProj != "" && !matchProject(g.CWD, fProj) {
			continue
		}
		if fSess != "" && g.SessionID != fSess && !strings.HasPrefix(g.SessionID, fSess) {
			continue
		}
		maxLn := limits[g.SessionID]
		var hits []index.SearchHit
		for _, h := range g.Hits {
			if maxLn > 0 && h.Line > maxLn {
				continue
			}
			hits = append(hits, h)
		}
		if len(hits) > 0 {
			g.Hits = hits
			keptGroups = append(keptGroups, g)
			total += len(hits)
		}
	}
	res.Groups, res.Total = keptGroups, total

	if a.flags["json"] {
		b, _ := json.MarshalIndent(res, "", "  ")
		return string(b), nil
	}
	if len(res.Groups) == 0 {
		return "未找到匹配的对话记录", nil
	}
	var b strings.Builder
	updNote := ""
	if res.Updated != "" {
		updNote = "（索引更新于 " + shortTime(res.Updated) + "）"
	}
	fmt.Fprintf(&b, "共命中 %d 条（%d 个会话）%s\n", res.Total, len(res.Groups), updNote)
	for _, g := range res.Groups {
		short := shortSID(app.Registry, provider.Source(g.App), g.SessionID)
		segs := index.GetSegments(app.indexDBPath(), g.SessionPath)
		fmt.Fprintf(&b, "\n[%s] %s (%s · %s · %s)\n", short, g.Title, g.App, g.Computer, filepath.Base(g.CWD))
		for _, h := range g.Hits {
			ref := fmt.Sprintf("%s#L%d", short, h.Line)
			for _, sg := range segs {
				if h.Line >= sg.L0 && h.Line <= sg.L1 {
					ref = fmt.Sprintf("%s#%d", short, sg.N)
					break
				}
			}
			fmt.Fprintf(&b, "  %s L%d [%s] %s: %s\n", ref, h.Line, h.Role, shortTime(h.TS), strings.ReplaceAll(h.Snippet, "\n", " "))
		}
	}
	return paginate(b.String(), a.page()), nil
}

func (app *App) cmdList(a parsedArgs) (string, error) {
	cfg := app.loadConfig()
	all := app.loadSessions(cfg)
	fApp := a.firstOpt("agent", "app")
	fComp := a.opt["computer"]
	fProj := a.firstOpt("project", "dir")
	sinceDay, _, hasSince := parseBJDate(a.firstOpt("since", "from"), false, app.now())
	untilDay, _, hasUntil := parseBJDate(a.opt["until"], true, app.now())

	db, _ := index.Open(app.indexDBPath(), false)
	commitsBySession := index.SessionCommits(app.indexDBPath())
	ov := stats.BuildOverviewWithCache(db, cfg.BackupDir, app.SupportDir, app.Registry, all, commitsBySession, "")
	if db != nil {
		_ = db.Close()
	}

	ovByPath := map[string]stats.OverviewSession{}
	for _, osess := range ov.Sessions {
		ovByPath[osess.ID] = osess
	}
	commitsByOwner := map[string][]stats.OverviewCommit{}
	for _, c := range ov.Commits {
		cDay := ""
		if t, ok := provider.ParseTime(c.D); ok {
			cDay = t.In(bjZone).Format("2006-01-02")
		} else if len(c.D) >= 10 {
			cDay = c.D[:10]
		}
		if (hasSince && cDay != "" && cDay < sinceDay) || (hasUntil && cDay != "" && cDay > untilDay) {
			continue
		}
		if c.O != "" {
			commitsByOwner[c.O] = append(commitsByOwner[c.O], c)
		}
	}

	type listItem struct {
		Ref      string       `json:"ref"`
		ID       string       `json:"sessionId"`
		Title    string       `json:"title"`
		App      string       `json:"app"`
		Computer string       `json:"computer"`
		CWD      string       `json:"cwd"`
		Project  string       `json:"project"`
		Start    string       `json:"start"`
		End      string       `json:"end"`
		Messages int          `json:"messages"`
		Tokens   int64        `json:"tokens"`
		Commits  []commitItem `json:"commits"`
		Versions []string     `json:"versions"`
		Segments []index.Seg  `json:"segments,omitempty"`
		path     string
	}

	var items []listItem
	var totalMsgs int
	var totalTokens int64
	var totalCommits int

	for _, s := range all {
		if (fApp != "" && string(s.App) != fApp) || (fComp != "" && s.Computer != fComp) || !matchProject(s.ProjectPath(), fProj) {
			continue
		}
		osess := ovByPath[s.Path]
		msgs := 0
		var toks float64
		hasActiveDay := false
		for day, ds := range osess.Days {
			if (hasSince && day < sinceDay) || (hasUntil && day > untilDay) {
				continue
			}
			hasActiveDay = true
			msgs += ds.M
			for _, arr := range ds.K {
				for i := 0; i < min(3, len(arr)); i++ {
					toks += arr[i]
				}
			}
		}
		if !hasActiveDay && (hasSince || hasUntil) {
			endBJ := bjDayStr(s.Meta.End)
			startBJ := bjDayStr(s.Meta.Start)
			if (hasSince && endBJ != "" && endBJ < sinceDay) || (hasUntil && startBJ != "" && startBJ > untilDay) {
				continue
			}
		}

		var cList []commitItem
		verSet := map[string]bool{}
		var vers []string
		addVer := func(subj string) {
			if vk := index.VersionKey(subj); vk != "" && !verSet[vk] {
				verSet[vk] = true
				vers = append(vers, vk)
			}
		}
		seenHash := map[string]bool{}
		for _, oc := range commitsByOwner[s.Path] {
			seenHash[oc.H] = true
			if len(oc.H) >= 7 {
				seenHash[oc.H[:7]] = true
			}
			cList = append(cList, commitItem{Hash: shortHash(oc.H), Time: toBJISO(oc.D), Subject: oc.S, Repo: oc.P, Added: oc.A, Removed: oc.R})
			addVer(oc.S)
		}
		for _, ic := range commitsBySession[s.Path] {
			if ic.Hash != "" && seenHash[ic.Hash] {
				continue
			}
			cDay := bjDayStr(ic.TS)
			if (hasSince && cDay != "" && cDay < sinceDay) || (hasUntil && cDay != "" && cDay > untilDay) {
				continue
			}
			repo := filepath.Base(ic.Dir)
			if repo == "" || repo == "." {
				repo = filepath.Base(s.ProjectPath())
			}
			cList = append(cList, commitItem{Hash: ic.Hash, Time: toBJISO(ic.TS), Subject: ic.Subject, Repo: repo})
			addVer(ic.Subject)
		}
		if msgs == 0 && s.Meta.Turns > 0 && !hasSince && !hasUntil {
			msgs = s.Meta.Turns
		}
		it := listItem{
			Ref: shortSID(app.Registry, s.App, s.SessionID), ID: s.SessionID, Title: s.DisplayTitle(),
			App: string(s.App), Computer: s.Computer, CWD: s.ProjectPath(), Project: filepath.Base(s.ProjectPath()),
			Start: toBJISO(s.Meta.Start), End: toBJISO(s.Meta.End), Messages: msgs, Tokens: int64(toks),
			Commits: cList, Versions: vers, path: s.Path,
		}
		if it.Commits == nil {
			it.Commits = []commitItem{}
		}
		if it.Versions == nil {
			it.Versions = []string{}
		}
		if a.flags["detail"] {
			segs := app.segmentsFor(s)
			for _, sg := range segs {
				d0, d1 := bjDayStr(sg.T0), bjDayStr(sg.T1)
				if (hasSince && d1 != "" && d1 < sinceDay) || (hasUntil && d0 != "" && d0 > untilDay) {
					continue
				}
				it.Segments = append(it.Segments, sg)
			}
		}
		items = append(items, it)
		totalMsgs += it.Messages
		totalTokens += it.Tokens
		totalCommits += len(it.Commits)
	}

	if a.flags["json"] {
		b, _ := json.MarshalIndent(map[string]any{
			"updated": toBJISO(ov.Updated), "total": len(items), "messages": totalMsgs,
			"tokens": totalTokens, "commits": totalCommits, "sessions": items,
		}, "", "  ")
		return string(b), nil
	}
	if len(items) == 0 {
		return "没有符合条件的会话", nil
	}
	var b strings.Builder
	fmt.Fprintf(&b, "共 %d 个会话，%d 条提问，%s Token，%d 次提交（更新于 %s）\n",
		len(items), totalMsgs, formatCompactTokens(totalTokens), totalCommits, shortTime(ov.Updated))
	for _, it := range items {
		metaParts := []string{fmt.Sprintf("%d 问", it.Messages)}
		if it.Tokens > 0 {
			metaParts = append(metaParts, formatCompactTokens(it.Tokens)+" tok")
		}
		if len(it.Commits) > 0 {
			repos := uniqueRepos(it.Commits)
			metaParts = append(metaParts, fmt.Sprintf("%d 提交(%s)", len(it.Commits), strings.Join(repos, "/")))
		}
		if len(it.Versions) > 0 {
			metaParts = append(metaParts, "版本 "+strings.Join(it.Versions, "、"))
		}
		fmt.Fprintf(&b, "\n%s  [%s · %s] %s  (%s)\n  %s · %s\n",
			it.Ref, it.App, it.Computer, it.Title, shortTime(it.End), it.Project, strings.Join(metaParts, " · "))
		if a.flags["detail"] {
			for _, sg := range it.Segments {
				verTag := ""
				if len(sg.Vers) > 0 {
					verTag = " [" + strings.Join(sg.Vers, "、") + "]"
				}
				fmt.Fprintf(&b, "    %s#%d [%s] L%d-%d %s%s: %s\n", it.Ref, sg.N, sg.Kind, sg.L0, sg.L1, shortTime(sg.T0), verTag, sg.Head)
			}
		}
	}
	return paginate(b.String(), a.page()), nil
}

func (app *App) segmentsFor(sess provider.Session) []index.Seg {
	if p, ok := app.Registry.Get(sess.App); ok {
		if tr, err := p.ParseConversation(sess.Path, sess.Computer); err == nil {
			return index.ExtractSegments(tr.Turns)
		}
	}
	return index.GetSegments(app.indexDBPath(), sess.Path)
}

func (app *App) cmdSegments(a parsedArgs) (string, error) {
	if len(a.pos) == 0 {
		return "", errors.New("用法：ech segments <会话>")
	}
	cfg := app.loadConfig()
	sess, err := app.resolveSession(cfg, a.pos[0])
	if err != nil {
		return "", err
	}
	maxLn := app.callerLimits()[sess.SessionID]
	segs := app.segmentsFor(sess)
	if maxLn > 0 {
		var cut []index.Seg
		for _, sg := range segs {
			if sg.L0 <= maxLn {
				if sg.L1 > maxLn {
					sg.L1 = maxLn
				}
				cut = append(cut, sg)
			}
		}
		segs = cut
	}
	if a.flags["json"] {
		b, _ := json.MarshalIndent(segs, "", "  ")
		return string(b), nil
	}
	short := shortSID(app.Registry, sess.App, sess.SessionID)
	var b strings.Builder
	fmt.Fprintf(&b, "%s (%s · %s)\n", sess.DisplayTitle(), short, sess.ProjectPath())
	for _, sg := range segs {
		verStr := ""
		if len(sg.Vers) > 0 {
			verStr = " [" + strings.Join(sg.Vers, "、") + "]"
		}
		fmt.Fprintf(&b, "%s#%d [%s] L%d-%d %s%s: %s\n", short, sg.N, sg.Kind, sg.L0, sg.L1, shortTime(sg.T0), verStr, sg.Head)
	}
	return b.String(), nil
}

var reLineSpan = regexp.MustCompile(`(?i)^L(\d+)(?:-L?(\d+))?$`)

func (app *App) loadClippedSession(rawRef string) (provider.Session, provider.Transcript, error) {
	cfg := app.loadConfig()
	sess, err := app.resolveSession(cfg, rawRef)
	if err != nil {
		return provider.Session{}, provider.Transcript{}, err
	}
	p, ok := app.Registry.Get(sess.App)
	if !ok {
		return provider.Session{}, provider.Transcript{}, fmt.Errorf("未知应用：%s", sess.App)
	}
	tr, err := p.ParseConversation(sess.Path, sess.Computer)
	if err != nil {
		return provider.Session{}, provider.Transcript{}, err
	}
	if maxLn := app.callerLimits()[sess.SessionID]; maxLn > 0 {
		tr.Turns = clipTurnsByLine(tr.Turns, maxLn)
	}
	return sess, tr, nil
}

func (app *App) cmdRead(a parsedArgs) (string, error) {
	if len(a.pos) == 0 {
		return "", errors.New("用法：ech read <会话>[#段号|#L起-止] [--from 行号] [--to 行号] [--tools]")
	}
	rawRef := a.pos[0]
	_, frag, hasFrag := strings.Cut(rawRef, "#")
	sess, tr, err := app.loadClippedSession(rawRef)
	if err != nil {
		return "", err
	}

	fromLine, _ := strconv.Atoi(a.opt["from"])
	toLine, _ := strconv.Atoi(a.opt["to"])
	segHeader := ""

	if hasFrag && frag != "" {
		if m := reLineSpan.FindStringSubmatch(frag); len(m) >= 2 {
			fromLine, _ = strconv.Atoi(m[1])
			if m[2] != "" {
				toLine, _ = strconv.Atoi(m[2])
			} else {
				toLine = fromLine + 200
			}
		} else if segN, err := strconv.Atoi(frag); err == nil && segN >= 1 {
			segs := index.ExtractSegments(tr.Turns)
			found := false
			for _, sg := range segs {
				if sg.N == segN {
					fromLine, toLine = sg.L0, sg.L1
					segHeader = fmt.Sprintf("（第 %d/%d 段：%s）", sg.N, len(segs), sg.Head)
					found = true
					break
				}
			}
			if !found {
				return "", fmt.Errorf("会话共有 %d 段，不存在第 %d 段", len(segs), segN)
			}
		} else {
			return "", fmt.Errorf("无效的读取引用片段：#%s", frag)
		}
	} else if fromLine == 0 && toLine == 0 {
		// 未指定段号与行号时默认读最后一段（对齐 SKILL.md）
		if segs := index.ExtractSegments(tr.Turns); len(segs) > 0 {
			last := segs[len(segs)-1]
			fromLine, toLine = last.L0, last.L1
			segHeader = fmt.Sprintf("（最后一段 #%d/%d：%s）", last.N, len(segs), last.Head)
		}
	}

	var filtered []provider.Turn
	for _, t := range tr.Turns {
		endLn := turnMaxLine(t)
		if (fromLine > 0 && endLn < fromLine) || (toLine > 0 && t.Line > toLine) {
			continue
		}
		filtered = append(filtered, t)
	}
	if a.flags["json"] {
		b, _ := json.MarshalIndent(provider.Transcript{Meta: tr.Meta, Turns: filtered}, "", "  ")
		return string(b), nil
	}
	var b strings.Builder
	fmt.Fprintf(&b, "# %s (%s · %s)%s\n", sess.DisplayTitle(), sess.App, sess.Computer, segHeader)
	writeTurnsText(&b, filtered, a.flags["tools"])
	return paginate(b.String(), a.page()), nil
}

func (app *App) cmdContext(a parsedArgs) (string, error) {
	if len(a.pos) == 0 {
		return "", errors.New("用法：ech context <会话> [<轮次>]")
	}
	sess, tr, err := app.loadClippedSession(a.pos[0])
	if err != nil {
		return "", err
	}

	var targetTurn int
	turnArg := strings.TrimSpace(a.opt["until"])
	if turnArg == "" && len(a.pos) >= 2 {
		turnArg = strings.TrimSpace(a.pos[1])
	}
	if turnArg != "" {
		n, err := strconv.Atoi(turnArg)
		if err != nil || n < 1 {
			return "", fmt.Errorf("无效的分支轮次：%q（须为正整数）", turnArg)
		}
		targetTurn = n
	}

	turns := tr.Turns

	userTurns := 0
	cutIdx := len(turns)
	if targetTurn > 0 {
		found := false
		for i, t := range turns {
			if t.Role == provider.RoleUser || t.Role == provider.RoleCommand {
				userTurns++
				if userTurns == targetTurn {
					found = true
				} else if userTurns > targetTurn {
					cutIdx = i
					break
				}
			}
		}
		if !found {
			return "", fmt.Errorf("会话仅有 %d 轮提问，不存在第 %d 轮", userTurns, targetTurn)
		}
		turns = turns[:cutIdx]
	}

	// 找到最后一个压缩总结（若有），输出该总结及之后的全部真实对话原文
	startIdx := 0
	for i := len(turns) - 1; i >= 0; i-- {
		if turns[i].Role == provider.RoleSummary {
			startIdx = i
			break
		}
	}
	activeTurns := turns[startIdx:]
	commits := index.ExtractCommits(turns, sess.ProjectPath())
	touchedFiles := collectTouchedFiles(turns)
	var lastCommit *index.CommitRow
	if len(commits) > 0 {
		c := commits[len(commits)-1]
		lastCommit = &c
	}

	if a.flags["json"] {
		payload := map[string]any{
			"meta":         tr.Meta,
			"cwd":          sess.ProjectPath(),
			"branchTurn":   targetTurn,
			"touchedFiles": touchedFiles,
			"commits":      commits,
			"lastCommit":   lastCommit,
			"turns":        activeTurns,
		}
		b, _ := json.MarshalIndent(payload, "", "  ")
		return string(b), nil
	}

	var head, foot strings.Builder
	if targetTurn > 0 {
		fmt.Fprintf(&head, "# 分支续接：%s（截至第 %d 轮）\n", sess.DisplayTitle(), targetTurn)
	} else {
		fmt.Fprintf(&head, "# 会话续接：%s\n", sess.DisplayTitle())
	}
	fmt.Fprintf(&head, "会话：%s (%s · %s)\n目录：%s\n", sess.SessionID, sess.App, sess.Computer, sess.ProjectPath())
	if len(touchedFiles) > 0 {
		fmt.Fprintf(&head, "涉及文件：%s\n", strings.Join(touchedFiles, "、"))
	}
	if len(commits) > 0 {
		fmt.Fprintf(&head, "历史提交（共 %d 次）：\n", len(commits))
		for _, c := range commits[max(0, len(commits)-5):] {
			fmt.Fprintf(&head, "  - %s %s (%s)\n", c.Hash, c.Subject, shortTime(c.TS))
		}
	}
	head.WriteString("\n--- 对话原文 ---\n")
	if lastCommit != nil && lastCommit.Hash != "" {
		fmt.Fprintf(&foot, "\n---\n当时最后一次提交：%s %s（目录：%s）\n", lastCommit.Hash, lastCommit.Subject, lastCommit.Dir)
	}
	// 倒序预算裁剪：优先保留紧邻分支点的最新问答与最后提交号，超出第 1 页预算的较早轮次省略
	const contextBudget = 7600
	var chunks []string
	for _, t := range activeTurns {
		var tb strings.Builder
		writeTurnsText(&tb, []provider.Turn{t}, false)
		chunks = append(chunks, tb.String())
	}
	if a.page() <= 1 {
		used := utf8.RuneCountInString(head.String()) + utf8.RuneCountInString(foot.String())
		keepFrom := len(chunks)
		for i := len(chunks) - 1; i >= 0; i-- {
			n := utf8.RuneCountInString(chunks[i])
			if used+n > contextBudget && keepFrom < len(chunks) {
				break
			}
			used += n
			keepFrom = i
		}
		var out strings.Builder
		out.WriteString(head.String())
		if keepFrom > 0 {
			fmt.Fprintf(&out, "\n[已省略前面 %d 条较早记录，保留紧邻续接点的最新对话；可用 ech read %s 查看全文]\n", keepFrom, sess.SessionID)
		}
		for i := keepFrom; i < len(chunks); i++ {
			out.WriteString(chunks[i])
		}
		out.WriteString(foot.String())
		return out.String(), nil
	}
	var b strings.Builder
	b.WriteString(head.String())
	for _, c := range chunks {
		b.WriteString(c)
	}
	b.WriteString(foot.String())
	return paginate(b.String(), a.page()), nil
}

func clipTurnsByLine(turns []provider.Turn, maxLine int) []provider.Turn {
	var out []provider.Turn
	for _, t := range turns {
		if t.Line > maxLine {
			break
		}
		if t.Role == provider.RoleAssistant {
			var blks []provider.Block
			for _, b := range t.Blocks {
				if b.Line <= maxLine {
					blks = append(blks, b)
				}
			}
			if len(blks) == 0 {
				continue
			}
			t.Blocks = blks
		}
		out = append(out, t)
	}
	return out
}

func turnMaxLine(t provider.Turn) int {
	m := t.Line
	for _, b := range t.Blocks {
		if b.Line > m {
			m = b.Line
		}
	}
	return m
}

func collectTouchedFiles(turns []provider.Turn) []string {
	seen := map[string]bool{}
	var out []string
	for _, t := range turns {
		for _, blk := range t.Blocks {
			if blk.Kind != provider.BlockTool {
				continue
			}
			if m, ok := blk.Input.(map[string]any); ok {
				for _, k := range []string{"file_path", "Path", "TargetFile", "AbsolutePath", "path"} {
					if p, ok := m[k].(string); ok && strings.TrimSpace(p) != "" {
						base := filepath.Base(p)
						if !seen[base] && base != "." && base != "/" {
							seen[base] = true
							out = append(out, base)
						}
					}
				}
			}
		}
	}
	if len(out) > 20 {
		out = out[len(out)-20:]
	}
	return out
}

func writeTurnsText(b *strings.Builder, turns []provider.Turn, withTools bool) {
	for _, t := range turns {
		switch t.Role {
		case provider.RoleAssistant:
			fmt.Fprintf(b, "\n[AI L%d %s]\n", t.Line, shortTime(t.TS))
			for _, blk := range t.Blocks {
				switch blk.Kind {
				case provider.BlockText:
					b.WriteString(blk.Text + "\n")
				case provider.BlockTool:
					if withTools {
						fmt.Fprintf(b, "  > %s\n", index.ToolLine(blk.Name, blk.Input))
						if blk.Result != nil && strings.TrimSpace(*blk.Result) != "" {
							res := provider.PrefixRunes(*blk.Result, 2000)
							fmt.Fprintf(b, "    %s\n", strings.ReplaceAll(res, "\n", "\n    "))
						}
					} else if blk.Commit != "" {
						fmt.Fprintf(b, "  [提交] %s\n", blk.Commit)
					}
				}
			}
		case provider.RoleSummary:
			fmt.Fprintf(b, "\n[阶段总结 L%d %s]\n%s\n", t.Line, shortTime(t.TS), t.Text)
		case provider.RoleRecap:
			fmt.Fprintf(b, "\n[回顾 L%d %s] %s\n", t.Line, shortTime(t.TS), t.Text)
		default:
			fmt.Fprintf(b, "\n[%s L%d %s]\n%s\n", t.Role, t.Line, shortTime(t.TS), t.Text)
		}
	}
}
