package index

import (
	"context"
	"errors"
	"fmt"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/sharedindex"
	"os"
	"sort"
	"strings"
	"unicode"
	"unicode/utf8"
)

// trigramTokens 将 >=3 字符的查询词拆成若干 3 字符单 trigram（适配 detail=none 不支持短语查询，避免长词展开过多词项）。
func trigramTokens(w string) []string {
	rs := []rune(w)
	if len(rs) < 3 {
		return nil
	}
	seen := map[string]bool{}
	var out []string
	add := func(i int) {
		if i < 0 || i+3 > len(rs) {
			return
		}
		tri := string(rs[i : i+3])
		if seen[tri] {
			return
		}
		seen[tri] = true
		out = append(out, `"`+strings.ReplaceAll(tri, `"`, `""`)+`"`)
	}
	// 步长 2 采样覆盖整词，并确保末尾 3 字纳入，最多取 6 个 trigram 做倒排交集粗筛
	for i := 0; i+3 <= len(rs) && len(out) < 5; i += 2 {
		add(i)
	}
	add(len(rs) - 3)
	return out
}

func Search(dbPath string, opts SearchOpts) (SearchResult, error) {
	res := SearchResult{Groups: []SearchGroup{}}
	terms := strings.FieldsFunc(strings.TrimSpace(opts.Query), unicode.IsSpace)
	if len(terms) == 0 {
		return res, nil
	}
	limit := opts.Limit
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	db, err := Open(dbPath, true)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return res, nil
		}
		return res, err
	}
	defer db.Close()
	_ = db.QueryRow(`SELECT v FROM meta WHERE k='updated'`).Scan(&res.Updated)

	var ftsTerms, where []string
	var args []any
	for _, w := range terms {
		if tris := trigramTokens(w); len(tris) > 0 {
			ftsTerms = append(ftsTerms, tris...)
		}
		// FTS5 detail=none 用单 trigram 交集粗筛，再用 LIKE 对极少数候选行做精确连续子串复核
		esc := strings.NewReplacer(`\`, `\\`, `%`, `\%`, `_`, `\_`).Replace(w)
		where, args = append(where, `l.text LIKE ? ESCAPE '\'`), append(args, "%"+esc+"%")
	}
	from := `lines l JOIN files f ON f.id = l.fid`
	if len(ftsTerms) > 0 {
		from = `fts JOIN lines l ON l.id = fts.rowid JOIN files f ON f.id = l.fid`
		where, args = append([]string{`fts MATCH ?`}, where...), append([]any{strings.Join(ftsTerms, " ")}, args...)
	}
	if opts.App != "" {
		where, args = append(where, `f.app = ?`), append(args, opts.App)
	}
	if opts.Computer != "" {
		where, args = append(where, `f.computer = ?`), append(args, opts.Computer)
	}
	if opts.From != "" {
		where, args = append(where, `l.ts >= ?`), append(args, opts.From)
	}
	if opts.Until != "" {
		where, args = append(where, `l.ts <= ?`), append(args, opts.Until)
	}

	q := fmt.Sprintf(`SELECT f.path, f.sid, f.title, f.app, f.computer, f.cwd, l.line, l.role, l.ts, l.text FROM %s WHERE %s ORDER BY l.ts DESC, l.line DESC LIMIT ?`,
		from, strings.Join(where, " AND "))
	rows, err := db.Query(q, append(args, limit+1)...)
	if err != nil {
		return res, err
	}
	defer rows.Close()

	groupIdx, count := map[string]int{}, 0
	for rows.Next() {
		var path, sid, title, app, comp, cwd, role, ts, text string
		var line int
		if rows.Scan(&path, &sid, &title, &app, &comp, &cwd, &line, &role, &ts, &text) != nil {
			continue
		}
		if count >= limit {
			res.Capped = true
			break
		}
		count++
		idx, exists := groupIdx[path]
		if !exists {
			idx = len(res.Groups)
			groupIdx[path] = idx
			res.Groups = append(res.Groups, SearchGroup{SessionPath: path, SessionID: sid, Title: title, App: app, Computer: comp, CWD: cwd})
		}
		res.Groups[idx].Hits = append(res.Groups[idx].Hits, SearchHit{
			Line: line, Role: NormalizeRole(role), TS: ts, Snippet: makeSnippet(text, terms[0], 140),
		})
	}
	res.Total = count
	return res, nil
}

// SearchCombined 先触发 sharedindex.CatchUp，下推过滤并联合归并排序（TS DESC）后再按 limit 截断。
func SearchCombined(dbPath string, sh *sharedindex.Index, reg *provider.Registry, myComputer string, sessions []provider.Session, opts SearchOpts) (SearchResult, error) {
	if sh != nil {
		_, _ = sh.CatchUp(context.Background())
	}
	res, err := Search(dbPath, opts)
	if err != nil || sh == nil || strings.TrimSpace(opts.Query) == "" || (opts.Computer != "" && opts.Computer != myComputer) {
		return res, err
	}
	limit := opts.Limit
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	shHits, shErr := sh.SearchFiltered(context.Background(), opts.Query, limit, sharedindex.SearchFilter{
		App: opts.App, From: opts.From, Until: opts.Until,
	})
	if shErr != nil || len(shHits) == 0 {
		return res, nil
	}
	bySID := map[string]provider.Session{}
	for _, s := range sessions {
		bySID[s.SessionID] = s
	}
	type mergedHit struct {
		sid, path, title, app, computer, cwd string
		hit                                  SearchHit
	}
	seenLine := map[string]bool{}
	var all []mergedHit
	for _, g := range res.Groups {
		for _, h := range g.Hits {
			k := fmt.Sprintf("%s:%d", g.SessionID, h.Line)
			if seenLine[k] {
				continue
			}
			seenLine[k] = true
			all = append(all, mergedHit{
				sid: g.SessionID, path: g.SessionPath, title: g.Title, app: g.App, computer: g.Computer, cwd: g.CWD, hit: h,
			})
		}
	}
	metaCache := map[string]struct{ path, title, computer, cwd string }{}
	for _, h := range shHits {
		k := fmt.Sprintf("%s:%d", h.Sid, h.Line)
		if seenLine[k] {
			continue
		}
		if (opts.From != "" && h.TS < opts.From) || (opts.Until != "" && h.TS > opts.Until) {
			continue
		}
		app := h.App
		if bs, ok := bySID[h.Sid]; ok && app == "" {
			app = string(bs.App)
		}
		if app == "" && reg != nil {
			if p, dErr := reg.Detect(h.Path); dErr == nil {
				app = string(p.Source())
			}
		}
		if opts.App != "" && app != opts.App {
			continue
		}
		seenLine[k] = true
		info, ok := metaCache[h.Sid]
		if !ok {
			info.path, info.title, info.computer = h.Path, provider.DisplayTitle("", h.Sid), myComputer
			if bs, has := bySID[h.Sid]; has {
				info.path, info.title, info.computer, info.cwd = bs.Path, bs.DisplayTitle(), bs.Computer, bs.ProjectPath()
			} else if reg != nil {
				if p, has := reg.Get(provider.Source(app)); has {
					if meta, mErr := p.ReadMeta(h.Path); mErr == nil {
						info.title, info.cwd = provider.DisplayTitle(meta.Title, h.Sid), meta.CWD
					}
				}
			}
			metaCache[h.Sid] = info
		}
		all = append(all, mergedHit{
			sid: h.Sid, path: info.path, title: info.title, app: app, computer: info.computer, cwd: info.cwd,
			hit: SearchHit{Line: h.Line, Role: NormalizeRole(h.Kind), TS: h.TS, Snippet: h.Snip},
		})
	}
	sort.SliceStable(all, func(i, j int) bool {
		if all[i].hit.TS != all[j].hit.TS {
			return all[i].hit.TS > all[j].hit.TS
		}
		return all[i].hit.Line > all[j].hit.Line
	})
	if len(all) > limit {
		all = all[:limit]
		res.Capped = true
	}
	groups := make([]SearchGroup, 0)
	groupBySID := map[string]int{}
	for _, m := range all {
		gi, ok := groupBySID[m.sid]
		if !ok {
			gi = len(groups)
			groupBySID[m.sid] = gi
			groups = append(groups, SearchGroup{
				SessionPath: m.path, SessionID: m.sid, Title: m.title, App: m.app, Computer: m.computer, CWD: m.cwd,
			})
		}
		groups[gi].Hits = append(groups[gi].Hits, m.hit)
	}
	res.Groups = groups
	res.Total = len(all)
	return res, nil
}

func makeSnippet(text, firstTerm string, maxRunes int) string {
	runes := []rune(text)
	if len(runes) <= maxRunes {
		return text
	}
	start := 0
	if byteIdx := strings.Index(strings.ToLower(text), strings.ToLower(firstTerm)); byteIdx >= 0 {
		start = max(0, utf8.RuneCountInString(strings.ToLower(text)[:byteIdx])-40)
	}
	end := min(len(runes), start+maxRunes)
	out := string(runes[start:end])
	if start > 0 {
		out = "…" + out
	}
	if end < len(runes) {
		out += "…"
	}
	return out
}
