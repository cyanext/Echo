package antigravity

import (
	"bytes"
	"encoding/json"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/slim"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// --- /rewind 过滤、解析、瘦身钩子与共享索引 ---

var (
	agyPrefix         = []byte(`{"step_index":`)
	reMetaTags        = regexp.MustCompile(`<ADDITIONAL_METADATA>[\s\S]*?</ADDITIONAL_METADATA>|<USER_SETTINGS_CHANGE>[\s\S]*?</USER_SETTINGS_CHANGE>`)
	reSubagent        = regexp.MustCompile(`\[Message\][^\n]*?\bsender=([0-9a-zA-Z_-]{6,64})[ \t][^\n]*?\bcontent=([\s\S]+)$`)
	reGenericHeader   = regexp.MustCompile(`^(?:(?:Created At|Completed At|Duration):[^\n]*(?:\n|$))+`)
	reGitCommit       = regexp.MustCompile(`(?:^|&&|\|\||;|\n)\s*git\b(?:\s+-c\s+\S+)*\s+(?:commit|merge)\b`)
	agySharedNeedles  = [][]byte{[]byte(`"type":"USER_INPUT"`), []byte(`"type": "USER_INPUT"`), []byte(`"type":"PLANNER_RESPONSE"`), []byte(`"type": "PLANNER_RESPONSE"`), []byte(`"type":"CHECKPOINT"`), []byte(`"type": "CHECKPOINT"`), []byte(`"type":"SYSTEM_MESSAGE"`), []byte(`"type": "SYSTEM_MESSAGE"`)}
	agyGenericNeedles = [][]byte{[]byte(`"type":"GENERIC"`), []byte(`"type": "GENERIC"`)}
)

func IsLine(b []byte) bool { return bytes.HasPrefix(b, agyPrefix) }

func FastStepIndex(b []byte) (int, bool) {
	if !IsLine(b) {
		return 0, false
	}
	i := len(agyPrefix)
	for i < len(b) && (b[i] == ' ' || b[i] == '\t') {
		i++
	}
	if i >= len(b) || b[i] < '0' || b[i] > '9' {
		return 0, false
	}
	v := 0
	for i < len(b) && b[i] >= '0' && b[i] <= '9' {
		v = v*10 + int(b[i]-'0')
		i++
	}
	return v, true
}

type stepLine struct {
	off        int64
	step, line int
	raw        []byte
	dict       map[string]any
}

func dropRewound(entries []stepLine) []stepLine {
	kept, minSeen := make([]stepLine, 0, len(entries)), math.MaxInt
	for i := len(entries) - 1; i >= 0; i-- {
		if entries[i].step < minSeen {
			kept, minSeen = append(kept, entries[i]), entries[i].step
		}
	}
	for i, j := 0, len(kept)-1; i < j; i, j = i+1, j-1 {
		kept[i], kept[j] = kept[j], kept[i]
	}
	return kept
}

func loadSteps(path string) ([]stepLine, error) {
	var raw []stepLine
	ln := 0
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		ln++
		b := jsonl.TrimLine(line)
		if step, ok := FastStepIndex(b); ok {
			var d map[string]any
			if json.Unmarshal(b, &d) == nil && d != nil {
				raw = append(raw, stepLine{step: step, line: ln, dict: d})
			}
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	return dropRewound(raw), nil
}

func ExtractUserRequest(raw string) string {
	const openTag, closeTag = "<USER_REQUEST>", "</USER_REQUEST>"
	if start := strings.Index(raw, openTag); start >= 0 {
		rest := raw[start+len(openTag):]
		if end := strings.LastIndex(rest, closeTag); end >= 0 {
			return strings.TrimSpace(rest[:end])
		}
	}
	return strings.TrimSpace(reMetaTags.ReplaceAllString(raw, ""))
}

func ParseSubagentMessage(raw string) (sender, body string, ok bool) {
	if !strings.Contains(raw, "[Message]") || !strings.Contains(raw, "sender=") || !strings.Contains(raw, "content=") {
		return "", "", false
	}
	text := strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(raw), "</SYSTEM_MESSAGE>"))
	m := reSubagent.FindStringSubmatch(text)
	if len(m) != 3 {
		return "", "", false
	}
	sender, body = strings.TrimSpace(m[1]), strings.TrimSpace(m[2])
	if sender == "" || body == "" || strings.ContainsRune(sender, '/') {
		return "", "", false
	}
	return sender, body, true
}

func (p *Provider) IsOwnFile(path string) (bool, error) {
	matched := false
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if len(b) == 0 {
			return nil
		}
		matched = IsLine(b)
		return jsonl.ErrStop
	})
	return matched, err
}

func (p *Provider) ReadMeta(path string) (provider.SessionMeta, error) {
	steps, err := loadSteps(path)
	if err != nil {
		return provider.SessionMeta{}, err
	}
	m := provider.SessionMeta{SID: p.SessionIDFromPath(path)}
	var firstUser string
	var hasAI bool
	for _, s := range steps {
		ts := provider.StrVal(s.dict["created_at"])
		switch provider.StrVal(s.dict["type"]) {
		case "USER_INPUT":
			text := ExtractUserRequest(provider.StrVal(s.dict["content"]))
			media, _ := s.dict["media"].([]any)
			if text != "" || len(media) > 0 {
				m.Turns++
				if m.Start == "" {
					m.Start = ts
				}
				if ts != "" {
					m.End = ts
				}
				if firstUser == "" && text != "" {
					firstUser = provider.PrefixRunes(text, 40)
				}
			}
		case "PLANNER_RESPONSE":
			hasAI = true
			if m.Start == "" {
				m.Start = ts
			}
			if ts != "" {
				m.End = ts
			}
		default:
			if ts != "" && m.Start != "" {
				m.End = ts
			}
		}
	}
	provider.FinalizeMeta(&m, firstUser, hasAI)
	return m, nil
}

func (p *Provider) ParseConversation(path, computer string) (provider.Transcript, error) {
	sid := p.SessionIDFromPath(path)
	meta := provider.TranscriptMeta{ID: sid, Computer: computer, App: "antigravity"}
	if st, err := os.Stat(path); err == nil {
		meta.Size = st.Size()
	}
	if ext, ok := lookupSessionIndex(path, sid); ok {
		if ext.Title != "" {
			meta.Title = ext.Title
		}
		if ext.CWD != "" {
			meta.CWD = ext.CWD
		}
	}
	steps, err := loadSteps(path)
	if err != nil {
		return provider.Transcript{}, err
	}
	var turns []provider.Turn
	type toolRef struct{ turn, block int }
	tools := map[string]toolRef{}
	cur := -1
	reply := func(ts string, ln int) int {
		if cur >= 0 {
			return cur
		}
		turns = append(turns, provider.Turn{Role: provider.RoleAssistant, TS: ts, Line: ln})
		cur = len(turns) - 1
		return cur
	}
	for _, s := range steps {
		d, ts := s.dict, provider.StrVal(s.dict["created_at"])
		if ts != "" {
			if meta.Start == "" {
				meta.Start = ts
			}
			meta.End = ts
		}
		if m := provider.StrVal(d["model"]); m != "" && meta.Model == "" {
			meta.Model = m
		}
		switch provider.StrVal(d["type"]) {
		case "USER_INPUT":
			text := ExtractUserRequest(provider.StrVal(d["content"]))
			if media, ok := d["media"].([]any); ok && len(media) > 0 {
				note := map[bool]string{true: fmt.Sprintf("[附件 ×%d]", len(media)), false: "[附件]"}[len(media) > 1]
				if text == "" {
					text = note
				} else {
					text += "\n" + note
				}
			}
			if text != "" {
				turns = append(turns, provider.Turn{Role: provider.RoleUser, TS: ts, Text: text, Line: s.line})
				cur = -1
			}
		case "PLANNER_RESPONSE":
			thinking, content := provider.StrVal(d["thinking"]), provider.StrVal(d["content"])
			toolCalls, _ := d["tool_calls"].([]any)
			if strings.TrimSpace(thinking) == "" && strings.TrimSpace(content) == "" && len(toolCalls) == 0 {
				continue
			}
			ti := reply(ts, s.line)
			if strings.TrimSpace(thinking) != "" {
				if sz, ok := provider.ThinkingCleaned(strings.TrimSpace(thinking)); ok {
					turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Cleaned: sz, Line: s.line})
				} else {
					turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Text: thinking, Line: s.line})
				}
			}
			if strings.TrimSpace(content) != "" {
				turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockText, Text: content, Line: s.line})
			}
			for k, item := range toolCalls {
				if tc, ok := item.(map[string]any); ok {
					tools[fmt.Sprintf("s%d", s.step+1+k)] = toolRef{turn: ti, block: len(turns[ti].Blocks)}
					turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{
						Kind: provider.BlockTool, Name: provider.StrVal(tc["name"]), Input: provider.DecodeToolInput(tc["args"]), Line: s.line,
					})
				}
			}
		case "GENERIC":
			if ref, ok := tools[fmt.Sprintf("s%d", s.step)]; ok {
				status, rawContent := strings.ToUpper(provider.StrVal(d["status"])), provider.StrVal(d["content"])
				body := rawContent
				if !strings.HasPrefix(rawContent, "["+provider.CleanedKey+"：") {
					body = reGenericHeader.ReplaceAllString(rawContent, "")
				}
				switch status {
				case "ERROR":
					if errStr := strings.TrimSpace(provider.StrVal(d["error"])); errStr != "" {
						body = errStr
					}
					turns[ref.turn].Blocks[ref.block].Result, turns[ref.turn].Blocks[ref.block].IsError = &body, true
				case "CANCELED":
					if strings.TrimSpace(body) == "" {
						body = "已取消"
					}
					turns[ref.turn].Blocks[ref.block].Result = &body
				case "RUNNING":
					if strings.TrimSpace(body) != "" {
						turns[ref.turn].Blocks[ref.block].Result = &body
					}
				default:
					turns[ref.turn].Blocks[ref.block].Result = &body
				}
			}
		case "CHECKPOINT":
			if text := strings.TrimSpace(provider.StrVal(d["content"])); text != "" {
				turns = append(turns, provider.Turn{Role: provider.RoleSummary, TS: ts, Text: text, Trigger: "auto", Line: s.line})
				cur = -1
			}
		case "SYSTEM_MESSAGE":
			if sender, body, ok := ParseSubagentMessage(provider.StrVal(d["content"])); ok {
				short := sender
				if len(short) > 8 {
					short = short[:8]
				}
				turns = append(turns, provider.Turn{Role: provider.RoleSystem, TS: ts, Text: fmt.Sprintf("[%s] %s", short, body), Line: s.line})
			}
		}
	}
	return provider.FinalizeTranscript(meta, turns), nil
}

// RewriteSlimLine 实现 Antigravity JSONL 单行瘦身钩子。
func (p *Provider) RewriteSlimLine(body []byte, policy slim.Policy, state *slim.State, next *float64) ([]byte, bool, bool) {
	if !IsLine(body) {
		return nil, false, false
	}
	obj, ok := slim.ParseNode(body)
	if !ok || obj.Kind != slim.KindObj {
		return nil, false, true
	}
	obj, c0 := slim.ApplyMedia(obj, policy, next, true)
	c1 := applyAntigravityPolicy(obj, policy, state, next)
	if !c0 && !c1 {
		return nil, false, true
	}
	return obj.Bytes(), false, true
}

func applyAntigravityPolicy(obj *slim.Node, policy slim.Policy, state *slim.State, next *float64) bool {
	t, ok := obj.Get("type").Str()
	if !ok {
		return false
	}
	ts, hasTS := obj.ParseTS()
	step, hasStep := obj.Get("step_index").ScalarInt()
	changed := false
	switch t {
	case "PLANNER_RESPONSE":
		if th := obj.Get("thinking"); th.Truthy() && !th.IsCleaned() {
			if policy.Expired(policy.Thinking, ts, hasTS) {
				obj.Set("thinking", slim.StringNode(provider.Placeholder("思考过程", th.RawLen())))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.Thinking, ts, hasTS))
			}
		}
		if calls := obj.Get("tool_calls"); calls != nil && calls.Kind == slim.KindArr {
			for k, tc := range calls.Arr {
				if tc == nil || tc.Kind != slim.KindObj {
					continue
				}
				name, _ := tc.Get("name").Str()
				args := tc.Get("args")
				cmd, _ := args.Get("CommandLine").Str()
				if cmd == "" {
					cmd, _ = args.Get("command").Str()
				}
				if name == "run_command" && reGitCommit.MatchString(cmd) {
					if hasStep {
						state.GitIDs[fmt.Sprintf("agy:%d", step+1+k)] = true
					}
				} else if !args.IsNull() && !args.IsCleaned() {
					if policy.Expired(policy.ToolUse, ts, hasTS) {
						tc.Set("args", slim.CleanedObj("工具参数，原 "+provider.SizeText(args.RawLen()), nil))
						changed = true
					} else {
						*next = math.Min(*next, policy.Expiry(policy.ToolUse, ts, hasTS))
					}
				}
			}
		}
	case "GENERIC":
		key := ""
		if hasStep {
			key = fmt.Sprintf("agy:%d", step)
		}
		if key != "" && state.GitIDs[key] {
			state.GitDone[key] = true
		} else if c := obj.Get("content"); c.Truthy() && !c.IsCleaned() {
			if policy.Expired(policy.ToolResult, ts, hasTS) {
				obj.Set("content", slim.StringNode(provider.Placeholder("工具结果", c.RawLen())))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.ToolResult, ts, hasTS))
			}
		}
	case "SYSTEM_MESSAGE":
		if c := obj.Get("content"); c.Truthy() && !c.IsCleaned() {
			rawText, _ := c.Str()
			if _, _, isSub := ParseSubagentMessage(rawText); !isSub {
				if policy.Expired(policy.System, ts, hasTS) {
					obj.Set("content", slim.StringNode(provider.Placeholder("系统记录", c.RawLen())))
					changed = true
				} else {
					*next = math.Min(*next, policy.Expiry(policy.System, ts, hasTS))
				}
			}
		}
	}
	return changed
}

// ParseSharedLine 解析单行 Antigravity JSONL 生成共享索引行。
func ParseSharedLine(b []byte) (provider.SharedRow, bool) {
	step, ok := FastStepIndex(b)
	if !ok || jsonl.HasAny(b, agyGenericNeedles) || !jsonl.HasAny(b, agySharedNeedles) {
		return provider.SharedRow{}, false
	}
	var d map[string]any
	if json.Unmarshal(b, &d) != nil || d == nil {
		return provider.SharedRow{}, false
	}
	var r provider.SharedRow
	switch provider.StrVal(d["type"]) {
	case "USER_INPUT":
		r = provider.SharedRow{Kind: "user", Text: ExtractUserRequest(provider.StrVal(d["content"]))}
	case "PLANNER_RESPONSE":
		r = provider.SharedRow{Kind: "reply", Text: strings.TrimSpace(provider.StrVal(d["content"]))}
	case "CHECKPOINT":
		r = provider.SharedRow{Kind: "summary", Text: strings.TrimSpace(provider.StrVal(d["content"]))}
	case "SYSTEM_MESSAGE":
		if sender, body, ok := ParseSubagentMessage(provider.StrVal(d["content"])); ok {
			r = provider.SharedRow{Kind: "peer", Agent: sender, Text: body}
		}
	}
	if r.Text == "" {
		return provider.SharedRow{}, false
	}
	r.TS, r.UUID = provider.StrVal(d["created_at"]), fmt.Sprintf("agy:%d", step)
	return r, true
}

func (p *Provider) ReadSharedChunk(path string, fromOffset int64, line0, maxPrevStep int, seen map[string]bool) ([]provider.SharedRow, int64, int, bool, error) {
	var items []stepLine
	lines, prevStep, rewound := line0, -1, false
	done, err := jsonl.EachCompleteLine(path, fromOffset, func(off int64, line []byte) error {
		lines++
		b := jsonl.TrimLine(line)
		step, ok := FastStepIndex(b)
		if !ok {
			return nil
		}
		isGen := jsonl.HasAny(b, agyGenericNeedles)
		if fromOffset > 0 {
			if step <= maxPrevStep || (prevStep >= 0 && step < prevStep) || (prevStep >= 0 && step == prevStep && !isGen) {
				rewound = true
				return jsonl.ErrStop
			}
			prevStep = step
		}
		var raw []byte
		if !isGen && jsonl.HasAny(b, agySharedNeedles) {
			raw = append([]byte(nil), b...)
		}
		items = append(items, stepLine{off: off, line: lines, step: step, raw: raw})
		return nil
	})
	if err != nil {
		return nil, done, lines, false, err
	}
	if rewound {
		return nil, 0, 0, true, nil
	}
	var rows []provider.SharedRow
	for _, item := range dropRewound(items) {
		if item.raw == nil {
			continue
		}
		if r, ok := ParseSharedLine(item.raw); ok && !seen[r.UUID] {
			seen[r.UUID] = true
			r.Off, r.Line = item.off, item.line
			rows = append(rows, r)
		}
	}
	return rows, done, lines, false, nil
}

func (p *Provider) ScanSharedFiles() (map[string]provider.SharedFileEntry, []string) {
	out := map[string]provider.SharedFileEntry{}
	var prefixes []string
	for _, r := range p.allOrigins() {
		brain := filepath.Join(r, "brain")
		dirs, err := os.ReadDir(brain)
		if err != nil {
			continue
		}
		prefixes = append(prefixes, osutil.NormalizedPrefix(brain))
		subIDs := map[string]bool{}
		for _, d := range dirs {
			if d.IsDir() {
				if subs, err := os.ReadDir(filepath.Join(brain, d.Name(), ".system_generated", "subagents")); err == nil {
					for _, sf := range subs {
						if !sf.IsDir() && strings.HasSuffix(sf.Name(), ".json") {
							subIDs[strings.TrimSuffix(sf.Name(), ".json")] = true
						}
					}
				}
			}
		}
		for _, d := range dirs {
			sid := d.Name()
			if !d.IsDir() || !provider.ValidSessionID(sid) || subIDs[sid] {
				continue
			}
			if _, exists := out[sid]; exists {
				continue
			}
			f := filepath.Join(brain, sid, ".system_generated", "logs", "transcript_full.jsonl")
			if info, err := os.Stat(f); err == nil && info.Mode().IsRegular() {
				out[sid] = provider.SharedFileEntry{Path: f, Size: info.Size(), App: p.Source()}
			}
		}
	}
	return out, prefixes
}

// --- 统计与存储分类 ---

func (p *Provider) StorageKind(_ []byte) (provider.StorageKind, bool) {
	return provider.StorageSystem, false
}

func (p *Provider) OriginStorage() *provider.OriginStorageStat {
	items, _ := p.BackupItems("", provider.BackupPolicyLite{})
	var sessions int
	var totalBytes int64
	meta := p.collectMetadata(p.allOrigins())
	for _, it := range items {
		if p.IsSessionItem(it) {
			totalBytes += it.Stamp.Size
			if m := meta[p.SessionIDFromPath(it.Path)]; m == nil || m.ParentID == "" {
				sessions++
			}
		}
	}
	if totalBytes == 0 && sessions == 0 {
		return nil
	}
	return &provider.OriginStorageStat{Sessions: sessions, Bytes: totalBytes}
}

func (p *Provider) ReadStats(path string, skip map[string]bool) (map[string]provider.DayStat, map[string]bool, error) {
	steps, err := loadSteps(path)
	if err != nil {
		return nil, nil, err
	}
	days, seen, lastModel := provider.DayStats{}, map[string]bool{}, "?"
	var turnDay string
	var turnLastTS, turnMS float64
	const maxStepGap = 1800.0
	finishTurn := func() {
		if turnDay != "" && turnMS > 0 {
			days.AddDuration(turnDay, turnMS)
		}
		turnDay, turnLastTS, turnMS = "", 0, 0
	}
	for _, s := range steps {
		d, t, ts := s.dict, provider.StrVal(s.dict["type"]), provider.StrVal(s.dict["created_at"])
		key := fmt.Sprintf("agy:%d:%s", s.step, ts)
		if m := provider.StrVal(d["model"]); m != "" {
			lastModel = m
		}
		switch t {
		case "USER_INPUT":
			text := ExtractUserRequest(provider.StrVal(d["content"]))
			media, _ := d["media"].([]any)
			if (text == "" && len(media) == 0) || seen[key] || skip[key] {
				continue
			}
			seen[key] = true
			if day, ep, ok := days.Touch(ts); ok {
				finishTurn()
				days.AddMessage(day)
				turnDay, turnLastTS = day, ep
			}
		case "PLANNER_RESPONSE", "CHECKPOINT":
			if seen[key] || skip[key] {
				continue
			}
			seen[key] = true
			if day, ep, ok := days.Touch(ts); ok {
				if turnLastTS > 0 {
					if gap := ep - turnLastTS; gap > 0 && gap <= maxStepGap {
						turnMS += gap * 1000
					}
					turnLastTS = ep
				}
				inp, out, cacheRead := provider.NumVal(d["input_tokens"]), provider.NumVal(d["output_tokens"]), provider.NumVal(d["cache_read_tokens"])
				if inp > 0 || out > 0 || cacheRead > 0 {
					model := provider.StrVal(d["model"])
					if model == "" {
						model = lastModel
					}
					days.AddTokens(day, model, inp, out, cacheRead, 0, 0)
				}
			}
		default:
			if _, ep, ok := days.Touch(ts); ok && turnLastTS > 0 {
				if gap := ep - turnLastTS; gap > 0 && gap <= maxStepGap {
					turnMS += gap * 1000
				}
				turnLastTS = ep
			}
		}
	}
	finishTurn()
	return days, seen, nil
}
