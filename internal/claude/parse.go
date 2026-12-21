package claude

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
	"time"
)

// --- 解析、共享索引行提取与瘦身钩子 ---

var (
	systemPrefixes = []string{
		"<system-reminder>", "<command-name>", "<command-message>", "<local-command-stdout>",
		"<local-command-stderr>", "<task-notification>", "<user-prompt-submit-hook>",
		"[Image:", "Caveat:", "[Request interrupted",
	}
	sharedSkipPrefixes = []string{
		"<local-command-stdout>", "<local-command-stderr>", "<bash-stdout>", "<bash-stderr>",
		"<user-prompt-submit-hook>", "[Image:", "Caveat:", "[Request interrupted",
	}
	convNeedles = [][]byte{
		[]byte(`"type":"user"`), []byte(`"type": "user"`),
		[]byte(`"type":"assistant"`), []byte(`"type": "assistant"`),
		[]byte(`"type":"custom-title"`), []byte(`"type": "custom-title"`),
		[]byte(`"type":"ai-title"`), []byte(`"type": "ai-title"`),
		[]byte(`"compact_boundary"`), []byte(`"away_summary"`), []byte(`"queued_command"`),
	}
	sharedNeedles = [][]byte{
		[]byte(`"type":"user"`), []byte(`"type": "user"`),
		[]byte(`"type":"assistant"`), []byte(`"type": "assistant"`),
		[]byte(`"away_summary"`), []byte(`"queued_command"`), []byte(`"local_command"`),
	}
	slimNeedles = [][]byte{
		[]byte(`"base64"`), []byte(`"thinking"`), []byte(`"redacted_thinking"`),
		[]byte(`"type":"attachment"`), []byte(`"type": "attachment"`), []byte(`"tool_use"`), []byte(`"tool_result"`),
	}
	dropReqTypes     = map[string]bool{"api-request": true, "api-request-blob": true, "api-request-shape": true}
	reRecapSuffix    = regexp.MustCompile(`\s*\(disable recaps in /config\)\s*$`)
	reQueuedRendered = regexp.MustCompile(`The user sent a new message while you were working:\n([\s\S]*?)\n\nThis is how Claude Code surfaces`)
	reDropTags       = regexp.MustCompile(`<system-reminder>[\s\S]*?</system-reminder>|<local-command-caveat>[\s\S]*?</local-command-caveat>|<command-message>[\s\S]*?</command-message>`)
	rePasted         = regexp.MustCompile(`<pasted_content id="[^"]*">\n?([\s\S]*?)\n?</pasted_content id="[^"]*">`)
	reCross          = regexp.MustCompile(`^<cross-session-message\b[^>]*?from-name="([^"]*)"[^>]*>\n?([\s\S]*?)\n?</cross-session-message>\s*$`)
	reGitCommit      = regexp.MustCompile(`(?:^|&&|\|\||;|\n)\s*git\b(?:\s+-c\s+\S+)*\s+(?:commit|merge)\b`)
	textBlockNeedles = [][]byte{[]byte(`"type":"text"`), []byte(`"type": "text"`)}
)

func textOf(content any) string {
	if s, ok := content.(string); ok {
		return s
	}
	list, _ := content.([]any)
	var parts []string
	for _, item := range list {
		if m, ok := item.(map[string]any); ok {
			switch provider.StrVal(m["type"]) {
			case "text", "input_text", "output_text":
				parts = append(parts, provider.StrVal(m["text"]))
			}
		}
	}
	return strings.Join(parts, "\n")
}

func hasToolResult(content any) bool {
	list, _ := content.([]any)
	for _, item := range list {
		if m, ok := item.(map[string]any); ok && provider.StrVal(m["type"]) == "tool_result" {
			return true
		}
	}
	return false
}

func extractTag(text, name string) (string, bool) {
	openTag, closeTag := "<"+name+">", "</"+name+">"
	if i := strings.Index(text, openTag); i >= 0 {
		rest := text[i+len(openTag):]
		if j := strings.Index(rest, closeTag); j >= 0 {
			return strings.TrimSpace(rest[:j]), true
		}
	}
	return "", false
}

func commandLabel(text string) (string, bool) {
	if name, ok := extractTag(text, "command-name"); ok && name != "" {
		args, _ := extractTag(text, "command-args")
		return strings.TrimSpace(name + " " + args), true
	}
	return "", false
}

func userRole(d map[string]any) (provider.TurnRole, string, bool) {
	msg, _ := d["message"].(map[string]any)
	if hasToolResult(msg["content"]) {
		return "", "", false
	}
	text := strings.TrimSpace(textOf(msg["content"]))
	if text == "" {
		return "", "", false
	}
	if provider.Truthy(d["isCompactSummary"]) {
		return provider.RoleSummary, text, true
	}
	if cmd, ok := commandLabel(text); ok {
		return provider.RoleCommand, cmd, true
	}
	orig, _ := d["origin"].(map[string]any)
	isHuman := orig != nil && provider.StrVal(orig["kind"]) == "human"
	if provider.Truthy(d["isMeta"]) {
		return provider.RoleSystem, text, true
	}
	for _, pfx := range systemPrefixes {
		if strings.HasPrefix(text, pfx) {
			return provider.RoleSystem, text, true
		}
	}
	if !isHuman && strings.HasPrefix(text, "<") {
		return provider.RoleSystem, text, true
	}
	return provider.RoleUser, text, true
}

func queuedPrompt(d map[string]any) (string, bool) {
	if provider.StrVal(d["type"]) != "attachment" {
		return "", false
	}
	att, _ := d["attachment"].(map[string]any)
	if att == nil || provider.StrVal(att["type"]) != "queued_command" {
		return "", false
	}
	if orig, ok := att["origin"].(map[string]any); ok {
		if provider.StrVal(orig["kind"]) != "human" {
			return "", false
		}
		s := strings.TrimSpace(textOf(att["prompt"]))
		return s, s != ""
	}
	if att["origin"] != nil {
		return "", false
	}
	if rendered, ok := d["rendered"].([]any); ok {
		for _, it := range rendered {
			if m, ok := it.(map[string]any); ok {
				if sub := reQueuedRendered.FindStringSubmatch(provider.StrVal(m["content"])); len(sub) == 2 {
					if s := strings.TrimSpace(sub[1]); s != "" {
						return s, true
					}
				}
			}
		}
	}
	return "", false
}

func toolResultText(block map[string]any) string {
	if s, ok := block["content"].(string); ok {
		return s
	}
	list, _ := block["content"].([]any)
	var out []string
	for _, it := range list {
		if b, ok := it.(map[string]any); ok {
			switch provider.StrVal(b["type"]) {
			case "text":
				out = append(out, provider.StrVal(b["text"]))
			case "image":
				out = append(out, "[图片]")
			}
		}
	}
	return strings.Join(out, "\n")
}

func (p *Provider) ReadMeta(path string) (provider.SessionMeta, error) {
	m := provider.SessionMeta{SID: p.SessionIDFromPath(path)}
	var firstUser string
	var hasAI bool
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if len(b) == 0 || !jsonl.HasAny(b, convNeedles) {
			return nil
		}
		var d map[string]any
		if json.Unmarshal(b, &d) != nil || d == nil {
			return nil
		}
		switch provider.StrVal(d["type"]) {
		case "custom-title":
			if ct := strings.TrimSpace(provider.StrVal(d["customTitle"])); ct != "" {
				m.Title = ct
			}
		case "ai-title":
			if at := strings.TrimSpace(provider.StrVal(d["aiTitle"])); at != "" {
				m.AITitle = at
			}
		case "user", "assistant":
			if ts := provider.StrVal(d["timestamp"]); ts != "" {
				if m.Start == "" {
					m.Start = ts
				}
				m.End = ts
			}
			if m.CWD == "" {
				m.CWD = provider.StrVal(d["cwd"])
			}
			if m.GitBranch == "" {
				m.GitBranch = provider.StrVal(d["gitBranch"])
			}
			if provider.StrVal(d["type"]) == "user" {
				if role, text, ok := userRole(d); ok && role == provider.RoleUser {
					m.Turns++
					if firstUser == "" {
						firstUser = provider.PrefixRunes(text, 40)
					}
				}
			} else {
				hasAI = true
			}
		case "attachment":
			if q, ok := queuedPrompt(d); ok {
				m.Turns++
				if firstUser == "" {
					firstUser = provider.PrefixRunes(q, 40)
				}
			}
		}
		return nil
	})
	if err != nil {
		return m, err
	}
	provider.FinalizeMeta(&m, firstUser, hasAI)
	return m, nil
}

func (p *Provider) ParseConversation(path, computer string) (provider.Transcript, error) {
	meta := provider.TranscriptMeta{ID: p.SessionIDFromPath(path), Computer: computer, App: "claude"}
	if st, err := os.Stat(path); err == nil {
		meta.Size = st.Size()
	}
	var turns []provider.Turn
	var msgIDs []string
	type toolRef struct{ turn, block int }
	tools := map[string]toolRef{}
	seen, seenNil, trigger, lineNo := map[string]bool{}, false, "", 0

	first := func(d map[string]any) bool {
		if uid, ok := d["uuid"].(string); ok {
			if seen[uid] {
				return false
			}
			seen[uid] = true
			return true
		}
		if seenNil {
			return false
		}
		seenNil = true
		return true
	}

	err := jsonl.EachLine(path, 0, func(line []byte) error {
		lineNo++
		b := jsonl.TrimLine(line)
		if len(b) == 0 || !jsonl.HasAny(b, convNeedles) {
			return nil
		}
		var d map[string]any
		if json.Unmarshal(b, &d) != nil || d == nil {
			return nil
		}
		t := provider.StrVal(d["type"])
		if t == "system" && provider.StrVal(d["subtype"]) == "compact_boundary" {
			if cm, _ := d["compactMetadata"].(map[string]any); cm != nil {
				trigger = provider.StrVal(cm["trigger"])
			}
			return nil
		}
		if q, ok := queuedPrompt(d); ok {
			if first(d) {
				turns = append(turns, provider.Turn{Role: provider.RoleUser, TS: provider.StrVal(d["timestamp"]), Text: q, Line: lineNo})
				msgIDs = append(msgIDs, "")
			}
			return nil
		}
		if t == "system" && provider.StrVal(d["subtype"]) == "away_summary" {
			if text := strings.TrimSpace(reRecapSuffix.ReplaceAllString(provider.StrVal(d["content"]), "")); text != "" && first(d) {
				turns = append(turns, provider.Turn{Role: provider.RoleRecap, TS: provider.StrVal(d["timestamp"]), Text: text, Line: lineNo})
				msgIDs = append(msgIDs, "")
			}
			return nil
		}
		if t == "custom-title" {
			meta.Title = provider.StrVal(d["customTitle"])
			return nil
		}
		if t == "ai-title" {
			meta.AITitle = provider.StrVal(d["aiTitle"])
			return nil
		}
		if (t != "user" && t != "assistant") || !first(d) {
			return nil
		}
		ts := provider.StrVal(d["timestamp"])
		if meta.Start == "" {
			meta.Start = ts
		}
		if ts != "" {
			meta.End = ts
		}
		if meta.CWD == "" {
			meta.CWD = provider.StrVal(d["cwd"])
		}
		if meta.GitBranch == "" {
			meta.GitBranch = provider.StrVal(d["gitBranch"])
		}
		msg, _ := d["message"].(map[string]any)
		if msg == nil {
			msg = map[string]any{}
		}
		if t == "assistant" {
			if m := provider.StrVal(msg["model"]); m != "" && m != "<synthetic>" && meta.Model == "" {
				meta.Model = m
			}
			mid := provider.StrVal(msg["id"])
			if len(turns) == 0 || turns[len(turns)-1].Role != provider.RoleAssistant || msgIDs[len(msgIDs)-1] != mid {
				turns = append(turns, provider.Turn{Role: provider.RoleAssistant, TS: ts, Line: lineNo})
				msgIDs = append(msgIDs, mid)
			}
			ti := len(turns) - 1
			if list, ok := msg["content"].([]any); ok {
				for _, it := range list {
					blk, ok := it.(map[string]any)
					if !ok {
						continue
					}
					switch provider.StrVal(blk["type"]) {
					case "text":
						s := provider.StrVal(blk["text"])
						if cleaned, ok := provider.ThinkingCleaned(s); ok {
							turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Cleaned: cleaned, Line: lineNo})
						} else if strings.TrimSpace(s) != "" {
							turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockText, Text: s, Line: lineNo})
						}
					case "thinking":
						if s := provider.StrVal(blk["thinking"]); strings.TrimSpace(s) != "" {
							turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Text: s, Line: lineNo})
						}
					case "tool_use":
						if id := provider.StrVal(blk["id"]); id != "" {
							tools[id] = toolRef{turn: ti, block: len(turns[ti].Blocks)}
						}
						inp := blk["input"]
						if inp == nil {
							inp = map[string]any{}
						}
						turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockTool, Name: provider.StrVal(blk["name"]), Input: inp, Line: lineNo})
					}
				}
			}
			return nil
		}
		if list, ok := msg["content"].([]any); ok && hasToolResult(list) {
			for ri, it := range list {
				blk, ok := it.(map[string]any)
				if !ok || provider.StrVal(blk["type"]) != "tool_result" {
					continue
				}
				if ref, ok := tools[provider.StrVal(blk["tool_use_id"])]; ok {
					res := toolResultText(blk)
					turns[ref.turn].Blocks[ref.block].Result = &res
					turns[ref.turn].Blocks[ref.block].IsError = provider.Truthy(blk["is_error"])
					if imgs := provider.ExtractBase64Images(blk["content"], fmt.Sprintf("tr%d-%d", lineNo, ri)); len(imgs) > 0 {
						turns[ref.turn].Blocks[ref.block].Media = append(turns[ref.turn].Blocks[ref.block].Media, imgs...)
					}
				}
			}
			return nil
		}
		imgs := provider.ExtractBase64Images(msg["content"], fmt.Sprintf("u%d", lineNo))
		if role, text, ok := userRole(d); ok {
			turn := provider.Turn{Role: role, TS: ts, Text: text, Line: lineNo}
			if role == provider.RoleUser {
				turn.Media = imgs
			}
			if role == provider.RoleSummary {
				turn.Trigger, trigger = trigger, ""
			}
			turns = append(turns, turn)
			msgIDs = append(msgIDs, "")
		} else if len(imgs) > 0 {
			turns = append(turns, provider.Turn{Role: provider.RoleUser, TS: ts, Line: lineNo, Media: imgs})
			msgIDs = append(msgIDs, "")
		}
		return nil
	})
	if err != nil {
		return provider.Transcript{}, err
	}
	return provider.FinalizeTranscript(meta, turns), nil
}

// RewriteSlimLine 实现 Claude Code JSONL 单行瘦身钩子（含 api-request* 请求桩与思考/工具/附件保留期策略）。
func (p *Provider) RewriteSlimLine(body []byte, policy slim.Policy, state *slim.State, next *float64) ([]byte, bool, bool) {
	if bytes.Contains(body, []byte(`"api-request`)) {
		if n, ok := slim.ParseNode(body); ok {
			if t, ok := n.Get("type").Str(); ok && dropReqTypes[t] {
				return []byte(fmt.Sprintf(`{"type":%s,%s:"请求记录"}`, jsonl.JSONString(t), jsonl.JSONString(provider.CleanedKey))), true, true
			}
		}
	}
	if !jsonl.HasAny(body, slimNeedles) {
		return nil, false, true
	}
	obj, ok := slim.ParseNode(body)
	if !ok || obj.Kind != slim.KindObj {
		return nil, false, true
	}
	obj, c1 := slim.ApplyMedia(obj, policy, next, false)
	c2 := applyClaudePolicy(obj, policy, state, next)
	if !c1 && !c2 {
		return nil, false, true
	}
	return obj.Bytes(), false, true
}

func applyClaudePolicy(obj *slim.Node, policy slim.Policy, state *slim.State, next *float64) bool {
	t, ok := obj.Get("type").Str()
	if !ok {
		return false
	}
	ts, hasTS := obj.ParseTS()
	changed := false
	if t == "assistant" || t == "user" {
		msg := obj.Get("message")
		content := msg.Get("content")
		if content != nil && content.Kind == slim.KindArr {
			hitResult := false
			resultExpired := t == "user" && policy.Expired(policy.ToolResult, ts, hasTS)
			for i, b := range content.Arr {
				if b == nil || b.Kind != slim.KindObj {
					continue
				}
				bt, _ := b.Get("type").Str()
				if t == "assistant" && (bt == "thinking" || bt == "redacted_thinking") {
					if policy.Expired(policy.Thinking, ts, hasTS) {
						content.Arr[i], changed = slim.TextBlock(provider.Placeholder("思考过程", b.RawLen())), true
					} else {
						*next = math.Min(*next, policy.Expiry(policy.Thinking, ts, hasTS))
					}
				} else if t == "assistant" && bt == "tool_use" {
					name, _ := b.Get("name").Str()
					cmd, _ := b.Get("input").Get("command").Str()
					if name == "Bash" && reGitCommit.MatchString(cmd) {
						if id, ok := b.Get("id").Str(); ok && id != "" {
							state.GitIDs[id] = true
						}
					} else if inp := b.Get("input"); inp != nil && !inp.IsCleaned() {
						if policy.Expired(policy.ToolUse, ts, hasTS) {
							b.Set("input", slim.CleanedObj("工具参数，原 "+provider.SizeText(inp.RawLen()), nil))
							changed = true
						} else {
							*next = math.Min(*next, policy.Expiry(policy.ToolUse, ts, hasTS))
						}
					}
				} else if t == "user" && bt == "tool_result" {
					if id, _ := b.Get("tool_use_id").Str(); id != "" && state.GitIDs[id] {
						state.GitDone[id] = true
						continue
					}
					if !resultExpired {
						if c := b.Get("content"); c != nil && !c.IsCleaned() {
							*next = math.Min(*next, policy.Expiry(policy.ToolResult, ts, hasTS))
						}
						continue
					}
					hitResult = true
					if c := b.Get("content"); c != nil && !c.IsCleaned() {
						b.Set("content", slim.StringNode(provider.Placeholder("工具结果", c.RawLen())))
						changed = true
					}
				}
			}
			if hitResult {
				if tr := obj.Get("toolUseResult"); tr != nil && !tr.IsCleaned() {
					obj.Set("toolUseResult", slim.StringNode(provider.Placeholder("工具结果", tr.RawLen())))
					changed = true
				}
			}
		}
	} else if t == "attachment" {
		if att := obj.Get("attachment"); att != nil && att.Kind == slim.KindObj {
			if at, _ := att.Get("type").Str(); at == "queued_command" {
				if okind, _ := att.Get("origin").Get("kind").Str(); okind == "human" {
					return false
				}
			}
			if att.Get(provider.CleanedKey) == nil {
				if !policy.Expired(policy.System, ts, hasTS) {
					*next = math.Min(*next, policy.Expiry(policy.System, ts, hasTS))
				} else {
					tp := att.Get("type")
					if tp == nil {
						tp = &slim.Node{Kind: slim.KindScalar, Raw: []byte("null")}
					}
					obj.Set("attachment", slim.CleanedObj("系统记录，原 "+provider.SizeText(att.RawLen()), tp))
					changed = true
				}
			}
		}
	}
	return changed
}

// --- 跨应用共享会话索引（rules=2）---

func (p *Provider) ScanSharedFiles() (map[string]provider.SharedFileEntry, []string) {
	root := p.OriginDir()
	dirs, err := os.ReadDir(root)
	if err != nil {
		return nil, nil
	}
	out := map[string]provider.SharedFileEntry{}
	for _, d := range dirs {
		if !d.IsDir() {
			continue
		}
		files, _ := os.ReadDir(filepath.Join(root, d.Name()))
		for _, f := range files {
			if !strings.HasSuffix(f.Name(), ".jsonl") || !f.Type().IsRegular() {
				continue
			}
			sid := strings.TrimSuffix(f.Name(), ".jsonl")
			if !provider.ValidSessionID(sid) {
				continue
			}
			if info, err := f.Info(); err == nil {
				if prev, ok := out[sid]; !ok || info.Size() > prev.Size {
					out[sid] = provider.SharedFileEntry{Path: filepath.Join(root, d.Name(), f.Name()), Size: info.Size(), App: p.Source()}
				}
			}
		}
	}
	return out, []string{osutil.NormalizedPrefix(root)}
}

func parseSharedHuman(raw string) (string, string, bool) {
	text := strings.TrimSpace(rePasted.ReplaceAllString(reDropTags.ReplaceAllString(raw, ""), "${1}"))
	if text == "" {
		return "", "", false
	}
	if cmd, ok := commandLabel(text); ok {
		return "command", cmd, true
	}
	if b, ok := extractTag(text, "bash-input"); ok && b != "" {
		return "command", "! " + b, true
	}
	if strings.HasPrefix(text, "<task-notification>") {
		if s, ok := extractTag(text, "summary"); ok && s != "" {
			return "wake", s, true
		}
		return "wake", "后台任务已完成", true
	}
	for _, pfx := range sharedSkipPrefixes {
		if strings.HasPrefix(text, pfx) {
			return "", "", false
		}
	}
	return "user", text, true
}

func parseHandBack(from, body string) (string, bool) {
	const follows = "The report follows:\n"
	i := strings.Index(body, follows)
	if from == "" || !strings.HasPrefix(body, "[Subagent hand-back]") || i < 0 {
		return "", false
	}
	lines := strings.Split(body[i+len(follows):], "\n")
	for j, l := range lines {
		lines[j] = strings.TrimPrefix(l, "  ")
	}
	s := strings.TrimSpace(strings.Join(lines, "\n"))
	return s, s != ""
}

func formatSharedTS(v any) string {
	switch x := v.(type) {
	case string:
		return strings.TrimSpace(x)
	case float64:
		if x <= 0 {
			return ""
		}
		if x < 1e12 {
			x *= 1000
		}
		return time.UnixMilli(int64(x)).UTC().Format(time.RFC3339)
	default:
		return ""
	}
}

// ParseSharedLine 解析单行 Claude JSONL 生成共享索引行（供 ReadSharedChunk 与回归单测调用）。
func ParseSharedLine(b []byte) (provider.SharedRow, bool) {
	if !jsonl.HasAny(b, sharedNeedles) || bytes.Contains(b, []byte(`"tool_use_id"`)) ||
		(bytes.Contains(b, []byte(`"tool_use"`)) && !jsonl.HasAny(b, textBlockNeedles)) {
		return provider.SharedRow{}, false
	}
	var d map[string]any
	if json.Unmarshal(b, &d) != nil || d == nil || provider.Truthy(d["isSidechain"]) {
		return provider.SharedRow{}, false
	}
	t := provider.StrVal(d["type"])
	msg, _ := d["message"].(map[string]any)
	var row provider.SharedRow
	ok := false
	if t == "user" && provider.Truthy(d["isCompactSummary"]) {
		s := strings.TrimSpace(textOf(msg["content"]))
		row, ok = provider.SharedRow{Kind: "summary", Text: s}, s != ""
	} else if !provider.Truthy(d["isVisibleInTranscriptOnly"]) {
		switch t {
		case "user":
			if o, _ := d["origin"].(map[string]any); o != nil && o["kind"] == "peer" {
				name, body := provider.StrVal(o["name"]), strings.TrimSpace(provider.StrVal(o["body"]))
				if name != "" && body != "" {
					row, ok = provider.SharedRow{Kind: "peer", Peer: name, Text: body}, true
				} else if from, has := o["from"].(string); has {
					if s, ok2 := parseHandBack(from, provider.StrVal(o["body"])); ok2 {
						row, ok = provider.SharedRow{Kind: "peer", Agent: from, Text: s}, true
					}
				}
			} else if !provider.Truthy(d["isMeta"]) && !hasToolResult(msg["content"]) {
				k, text, ok2 := parseSharedHuman(textOf(msg["content"]))
				row, ok = provider.SharedRow{Kind: k, Text: text}, ok2
			}
		case "attachment":
			a, _ := d["attachment"].(map[string]any)
			o, _ := a["origin"].(map[string]any)
			if a != nil && a["type"] == "queued_command" && o != nil {
				if o["kind"] == "peer" {
					if p, isS := a["prompt"].(string); isS {
						if m := reCross.FindStringSubmatch(strings.TrimSpace(p)); m != nil {
							body := strings.TrimSpace(m[2])
							row, ok = provider.SharedRow{Kind: "peer", Peer: m[1], Text: body}, body != ""
						}
					}
					if !ok {
						if from, has := o["from"].(string); has {
							if s, ok2 := parseHandBack(from, provider.StrVal(o["body"])); ok2 {
								row, ok = provider.SharedRow{Kind: "peer", Agent: from, Text: s}, true
							}
						}
					}
				} else if o["kind"] == "human" {
					var kind string
					var parts []string
					var items []string
					if ps, isS := a["prompt"].(string); isS {
						items = []string{ps}
					} else if list, isL := a["prompt"].([]any); isL {
						for _, it := range list {
							if m, isM := it.(map[string]any); isM {
								items = append(items, provider.StrVal(m["text"]))
							}
						}
					}
					for _, s := range items {
						if k, text, ok2 := parseSharedHuman(s); ok2 {
							if kind == "" {
								kind = k
							}
							parts = append(parts, text)
						}
					}
					row, ok = provider.SharedRow{Kind: kind, Text: strings.Join(parts, "\n")}, kind != ""
				}
			}
		case "system":
			switch d["subtype"] {
			case "away_summary":
				s := strings.TrimSpace(reRecapSuffix.ReplaceAllString(provider.StrVal(d["content"]), ""))
				row, ok = provider.SharedRow{Kind: "recap", Text: s}, s != ""
			case "local_command":
				if s, isS := d["content"].(string); isS {
					k, text, ok2 := parseSharedHuman(s)
					row, ok = provider.SharedRow{Kind: k, Text: text}, ok2
				}
			}
		case "assistant":
			if !provider.Truthy(d["isApiErrorMessage"]) {
				s := strings.TrimSpace(textOf(msg["content"]))
				row, ok = provider.SharedRow{Kind: "reply", Text: s}, s != ""
			}
		}
	}
	if !ok {
		return provider.SharedRow{}, false
	}
	row.TS = formatSharedTS(d["timestamp"])
	if row.TS == "" {
		row.TS = formatSharedTS(d["created_at"])
	}
	row.UUID = provider.StrVal(d["uuid"])
	return row, true
}

func (p *Provider) ReadSharedChunk(path string, fromOffset int64, line0, _ int, seen map[string]bool) ([]provider.SharedRow, int64, int, bool, error) {
	var rows []provider.SharedRow
	lines := line0
	done, err := jsonl.EachCompleteLine(path, fromOffset, func(off int64, line []byte) error {
		lines++
		if r, ok := ParseSharedLine(jsonl.TrimLine(line)); ok {
			if r.UUID != "" {
				if seen[r.UUID] {
					return nil
				}
				seen[r.UUID] = true
			}
			r.Off, r.Line = off, lines
			rows = append(rows, r)
		}
		return nil
	})
	return rows, done, lines, false, err
}
