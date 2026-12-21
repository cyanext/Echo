package index

import (
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode/utf8"
)

// --- 对话提取、提交识别、版本号与分段 ---

func ExtractRows(turns []provider.Turn) []Row {
	var out []Row
	add := func(line int, role, ts, text string) {
		if t := strings.TrimSpace(text); t != "" {
			if r := []rune(t); len(r) > MaxIndexedText {
				t = string(r[:MaxIndexedText])
			}
			out = append(out, Row{Line: line, Role: role, TS: ts, Text: t})
		}
	}
	for _, t := range turns {
		switch t.Role {
		case provider.RoleUser:
			add(t.Line, "我", t.TS, t.Text)
		case provider.RoleSummary:
			add(t.Line, "总结", t.TS, t.Text)
		case provider.RoleRecap:
			add(t.Line, "回顾", t.TS, t.Text)
		case provider.RoleCommand:
			add(t.Line, "命令", t.TS, t.Text)
		case provider.RoleAssistant:
			for _, b := range t.Blocks {
				if b.Kind == provider.BlockText {
					add(b.Line, "AI", t.TS, b.Text)
				}
			}
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Line < out[j].Line })
	return out
}

func ToolCommand(input any) string {
	m, ok := input.(map[string]any)
	if !ok {
		return ""
	}
	for _, k := range []string{"command", "cmd", "CommandLine"} {
		if s, ok := m[k].(string); ok && s != "" {
			return s
		}
		if a, ok := m[k].([]any); ok {
			var parts []string
			for _, it := range a {
				if s, ok := it.(string); ok {
					parts = append(parts, s)
				}
			}
			if len(parts) > 0 {
				return strings.Join(parts, " ")
			}
		}
	}
	return ""
}

func ToolLine(name string, input any) string {
	if cmd := ToolCommand(input); cmd != "" {
		return name + " " + cmd
	}
	if m, ok := input.(map[string]any); ok {
		for _, k := range []string{"description", "toolSummary", "file_path", "Path", "TargetFile", "AbsolutePath", "path", "pattern", "Query", "query", "url", "Url", "prompt", "Prompt", "Role", "skill"} {
			if s, ok := m[k].(string); ok && s != "" {
				return name + " " + provider.PrefixRunes(s, 400)
			}
		}
	}
	return name
}

var (
	reCommitLine = regexp.MustCompile(`(?m)^\[[^\]\n]{1,120} ([0-9a-f]{7,40})\] (.*)$`)
	reLogLine    = regexp.MustCompile(`(?m)^([0-9a-f]{7,40}) (.+)$`)
	reCommitCmd  = regexp.MustCompile(`(?:^|&&|\|\||;|\||\n|\\n|["'` + "`" + `(])\s*git\b(?:\s+-[cC]\s+(?:"[^"\n]*"|'[^'\n]*'|\S+))*\s+commit\b`)
	reCmdEnd     = regexp.MustCompile(`&&|\|\||;|\n`)
	reMsgArg     = regexp.MustCompile(`\s-[a-zA-Z]*m\s*(?:"((?:[^"\\]|\\.)*)"|'([^']*)')`)
	reDirChange  = regexp.MustCompile(`(?:^|&&|;|\n|\|)\s*(\(\s*)?cd\s+("[^"\n]+"|'[^'\n]+'|[^\s;&|()]+)|\bgit\s+-C\s+("[^"\n]+"|'[^'\n]+'|[^\s;&|()]+)`)
	reHeadVer    = regexp.MustCompile(`(?i)^\s*(?:([^\s:：]{1,6})[:：]\s*)?([\p{L}\p{N}_ -]{0,12}?)\s*(?:(v?)(\d+\.\d+\.\d+)|v(\d+\.\d+))(?:[^\d.]|$)`)
	reBranchRef  = regexp.MustCompile(`(?:ech\s+context|从这里分支|fork(?:ed)?\s+from)[^\n]{0,40}?([0-9a-zA-Z_-]{8,64})(?:\s+(?:--until\s+)?(\d+))?`)
	reHeredocTag = regexp.MustCompile(`<<-?\s*['"]?([A-Za-z0-9_]+)['"]?`)
	verVerbs     = []string{"改记", "改指", "改为", "改成", "改叫", "改号", "换成", "挪到", "升为", "升到", "增加", "新增", "记录", "补记", "撤回", "更新", "发布", "上线", "补", "改", "record", "update", "release", "bump", "add"}
	bjZone       = time.FixedZone("CST", 8*3600)
)

type heredocBlock struct {
	start, end int
	text       string
}
type commitMatch struct {
	at   int
	text string
}

func findHeredocs(cmd string) []heredocBlock {
	if !strings.Contains(cmd, "<<") {
		return nil
	}
	var out []heredocBlock
	lines, off := strings.Split(cmd, "\n"), 0
	for i := 0; i < len(lines); i++ {
		if m := reHeredocTag.FindStringSubmatch(lines[i]); len(m) == 2 {
			bodyStart := off + len(lines[i]) + 1
			cur, found := bodyStart, false
			var body []string
			for j := i + 1; j < len(lines); j++ {
				if strings.TrimSpace(lines[j]) == m[1] {
					out = append(out, heredocBlock{start: bodyStart, end: cur, text: strings.Join(body, "\n")})
					off, i, found = cur+len(lines[j])+1, j, true
					break
				}
				body, cur = append(body, lines[j]), cur+len(lines[j])+1
			}
			if found {
				continue
			}
		}
		off += len(lines[i]) + 1
	}
	return out
}

func CommitMatches(cmd string) []commitMatch {
	if !strings.Contains(cmd, "commit") {
		return nil
	}
	docs, bareBytes := findHeredocs(cmd), []byte(cmd)
	for _, d := range docs {
		for k := d.start; k < d.end && k < len(bareBytes); k++ {
			bareBytes[k] = ' '
		}
	}
	bare := string(bareBytes)
	var out []commitMatch
	for _, loc := range reCommitCmd.FindAllStringIndex(bare, -1) {
		from, end := loc[1], len(bare)
		if eLoc := reCmdEnd.FindStringIndex(bare[from:]); eLoc != nil {
			end = from + eLoc[0]
		}
		var doc *heredocBlock
		for i := range docs {
			if docs[i].start >= from {
				doc = &docs[i]
				break
			}
		}
		if mLoc := reMsgArg.FindStringSubmatchIndex(bare[from:]); mLoc != nil && from+mLoc[0] < end {
			var raw string
			if mLoc[2] >= 0 {
				raw = strings.ReplaceAll(cmd[from+mLoc[2]:from+mLoc[3]], `\"`, `"`)
			} else if mLoc[4] >= 0 {
				raw = cmd[from+mLoc[4] : from+mLoc[5]]
			}
			if strings.HasPrefix(raw, "$(cat") && doc != nil {
				out = append(out, commitMatch{at: doc.end, text: doc.text})
			} else if !strings.HasPrefix(raw, "$") {
				out = append(out, commitMatch{at: from + mLoc[1], text: raw})
			}
		} else if strings.Contains(bare[from:end], "<<") && doc != nil {
			out = append(out, commitMatch{at: doc.end, text: doc.text})
		}
	}
	return out
}

func CommitKey(msg string) string {
	first, _, _ := strings.Cut(msg, "\n")
	return provider.PrefixRunes(first, 30)
}

func ExtractCommits(turns []provider.Turn, cwd string) []CommitRow {
	var out []CommitRow
	dir := cwd
	resolveDir := func(p, base string) string {
		if strings.HasPrefix(p, "~") {
			p = osutil.ExpandTilde(p)
		}
		if !filepath.IsAbs(p) && base != "" {
			p = filepath.Join(base, p)
		}
		return filepath.Clean(p)
	}
	for _, t := range turns {
		if t.Role != provider.RoleAssistant {
			continue
		}
		for _, b := range t.Blocks {
			if b.Kind != provider.BlockTool {
				continue
			}
			cmd := ToolCommand(b.Input)
			if cmd == "" {
				continue
			}
			made := CommitMatches(cmd)
			type ev struct {
				at, kind int
				text     string
			}
			var events []ev
			for _, m := range made {
				events = append(events, ev{at: m.at, kind: 3, text: m.text})
			}
			for _, m := range reDirChange.FindAllStringSubmatchIndex(cmd, -1) {
				isCd := m[4] >= 0
				var raw string
				if isCd {
					raw = cmd[m[4]:m[5]]
				} else if m[6] >= 0 {
					raw = cmd[m[6]:m[7]]
				}
				if raw = strings.Trim(raw, `"'`); raw == "" || strings.ContainsAny(raw, "$`") {
					continue
				}
				k := 2
				if isCd {
					k = map[bool]int{true: 1, false: 0}[m[2] >= 0]
				}
				events = append(events, ev{at: m[0], kind: k, text: raw})
			}
			sort.Slice(events, func(i, j int) bool {
				if events[i].at != events[j].at {
					return events[i].at < events[j].at
				}
				return events[i].kind < events[j].kind
			})
			var sub, once string
			var dirs []string
			for _, e := range events {
				switch e.kind {
				case 0:
					dir, sub = resolveDir(e.text, dir), ""
				case 1:
					sub = resolveDir(e.text, dir)
				case 2:
					base := dir
					if sub != "" {
						base = sub
					}
					once = resolveDir(e.text, base)
				case 3:
					d := dir
					if sub != "" {
						d = sub
					}
					if once != "" {
						d, once = once, ""
					}
					dirs = append(dirs, d)
				}
			}
			if len(made) == 0 {
				continue
			}
			res := ""
			if b.Result != nil {
				res = *b.Result
			}
			if hits := reCommitLine.FindAllStringSubmatch(res, -1); len(hits) > 0 {
				for i, h := range hits {
					hash, d := h[1], dir
					if len(hash) > 7 {
						hash = hash[:7]
					}
					if i < len(dirs) {
						d = dirs[i]
					} else if len(dirs) > 0 {
						d = dirs[len(dirs)-1]
					}
					out = append(out, CommitRow{Line: b.Line, TS: t.TS, Hash: hash, Subject: strings.TrimSpace(h[2]), Dir: d})
				}
			} else if !b.IsError && !hasCommitFailure(res) {
				logged := map[string]string{}
				for _, m := range reLogLine.FindAllStringSubmatch(res, -1) {
					h := m[1]
					if len(h) > 7 {
						h = h[:7]
					}
					logged[CommitKey(m[2])] = h
				}
				for i, m := range made {
					subj, _, _ := strings.Cut(m.text, "\n")
					if subj = strings.TrimSpace(subj); subj != "" {
						d := dir
						if i < len(dirs) {
							d = dirs[i]
						}
						out = append(out, CommitRow{Line: b.Line, TS: t.TS, Hash: logged[CommitKey(subj)], Subject: subj, Dir: d})
					}
				}
			}
		}
	}
	return out
}

func hasCommitFailure(res string) bool {
	for _, bad := range []string{"nothing to commit", "nothing added to commit", "no changes added to commit", "fatal:", "error:"} {
		if strings.Contains(res, bad) {
			return true
		}
	}
	return false
}

func CommitKeys(rows []CommitRow) []string {
	set := map[string]bool{}
	for _, r := range rows {
		if r.Hash != "" {
			set[r.Hash] = true
		}
		if k := CommitKey(r.Subject); k != "" {
			set["m:"+k] = true
		}
	}
	out := make([]string, 0, len(set))
	for k := range set {
		out = append(out, k)
	}
	sort.Strings(out)
	return out
}

type Version struct {
	Mod, Num string
}

func (v Version) Key() string { return strings.TrimSpace(v.Mod + " " + v.Num) }

func HeadVersion(label string) (Version, bool) {
	if strings.HasPrefix(label, "Merge") || strings.HasPrefix(label, "合并") {
		return Version{}, false
	}
	m := reHeadVer.FindStringSubmatch(label)
	if len(m) < 6 {
		return Version{}, false
	}
	prefix := strings.TrimSpace(m[1])
	if prefix != "" && strings.HasPrefix(strings.ToLower(prefix), "v") && len(prefix) > 1 && prefix[1] >= '0' && prefix[1] <= '9' {
		return Version{}, false
	}
	mod := strings.TrimRight(strings.TrimSpace(m[2]), " _-")
	if strings.HasSuffix(strings.ToLower(mod), "v") {
		mod = strings.TrimSpace(mod[:len(mod)-1])
	}
	for {
		cut, low := false, strings.ToLower(mod)
		for _, v := range verVerbs {
			if strings.HasSuffix(low, v) {
				mod, cut = strings.TrimSpace(mod[:len(mod)-len(v)]), true
				break
			}
		}
		if !cut {
			break
		}
	}
	num := m[4]
	if num == "" {
		num = m[5]
	}
	return Version{Mod: mod, Num: num}, true
}

func VersionKey(label string) string {
	v, ok := HeadVersion(label)
	if !ok {
		return ""
	}
	return v.Key()
}

func bjDay(ts string) string {
	if t, ok := provider.ParseTime(ts); ok {
		return t.In(bjZone).Format("2006-01-02")
	}
	return ""
}

func firstSentence(s string, limit int) string {
	line, _, _ := strings.Cut(s, "\n")
	var b strings.Builder
	cnt := 0
	for _, ch := range line {
		b.WriteRune(ch)
		if cnt++; strings.ContainsRune("。！？!?", ch) || cnt >= limit {
			break
		}
	}
	return strings.TrimSpace(b.String())
}

func ExtractSegments(turns []provider.Turn) []Seg {
	return extractSegmentsFromRows(ExtractRows(turns), ExtractCommits(turns, ""))
}

func extractSegmentsFromRows(rs []Row, commits []CommitRow) []Seg {
	type verPoint struct {
		line int
		ver  string
	}
	lastOf := map[string]int{}
	var verPoints []verPoint
	for _, c := range commits {
		if vk := VersionKey(c.Subject); vk != "" {
			if c.Line > lastOf[vk] {
				lastOf[vk] = c.Line
			}
			verPoints = append(verPoints, verPoint{line: c.Line, ver: vk})
		}
	}
	sort.Slice(verPoints, func(i, j int) bool { return verPoints[i].line < verPoints[j].line })
	endLines := make([]int, 0, len(lastOf))
	for _, ln := range lastOf {
		endLines = append(endLines, ln)
	}
	sort.Ints(endLines)

	var segs []Seg
	var cur *Seg
	vpIdx, endIdx := 0, 0
	attachVer := func(v string) {
		if cur == nil {
			return
		}
		for _, ex := range cur.Vers {
			if ex == v {
				return
			}
		}
		cur.Vers = append(cur.Vers, v)
	}
	flushVersUpTo := func(maxLine int) {
		for vpIdx < len(verPoints) && verPoints[vpIdx].line <= maxLine {
			attachVer(verPoints[vpIdx].ver)
			if cur != nil && verPoints[vpIdx].line > cur.L1 {
				cur.L1 = verPoints[vpIdx].line
			}
			vpIdx++
		}
	}
	closeSeg := func(c Seg) Seg {
		if c.recap != "" {
			c.Head = firstSentence(c.recap, 120)
		} else if utf8.RuneCountInString(c.Head) < 6 && c.reply != "" {
			c.Head = firstSentence(c.reply, 120)
		}
		return c
	}
	startSeg := func(r Row, kind string) {
		if cur != nil {
			segs = append(segs, closeSeg(*cur))
		}
		cur = &Seg{N: len(segs) + 1, L0: r.Line, L1: r.Line, T0: r.TS, T1: r.TS, Kind: kind}
	}
	for _, r := range rs {
		versionBoundary := false
		if cur != nil {
			for endIdx < len(endLines) && endLines[endIdx] < r.Line {
				flushVersUpTo(endLines[endIdx])
				versionBoundary = true
				endIdx++
			}
		}
		switch {
		case cur == nil:
			startSeg(r, "开头")
		case r.Role == "总结":
			startSeg(r, "压缩")
		case versionBoundary:
			startSeg(r, "版本后")
		case r.Role == "我" && r.TS != "" && cur.T1 != "" && bjDay(r.TS) != bjDay(cur.T1):
			startSeg(r, "跨天")
		}
		cur.L1 = r.Line
		if r.TS != "" {
			cur.T1 = r.TS
			if cur.T0 == "" {
				cur.T0 = r.TS
			}
		}
		if cur.Head == "" && (r.Role == "我" || (r.Role == "总结" && !strings.HasPrefix(r.Text, "This session is being continued"))) {
			cur.Head = firstSentence(r.Text, 60)
		}
		if r.Role == "回顾" {
			cur.recap = r.Text
		}
		if r.Role == "AI" && !strings.HasPrefix(r.Text, "No response requested") {
			cur.reply = r.Text
		}
		flushVersUpTo(r.Line)
	}
	if cur != nil {
		for vpIdx < len(verPoints) {
			attachVer(verPoints[vpIdx].ver)
			if verPoints[vpIdx].line > cur.L1 {
				cur.L1 = verPoints[vpIdx].line
			}
			vpIdx++
		}
		segs = append(segs, closeSeg(*cur))
	}
	return segs
}
