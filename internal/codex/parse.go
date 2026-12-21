package codex

import (
	"bytes"
	"encoding/json"
	"fmt"
	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/slim"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// --- 解析与瘦身钩子 ---

var (
	codexSystemPrefixes = []string{"<", "# AGENTS.md", "Host notice:"}
	reCodexRequest      = regexp.MustCompile(`\n## My request[^\n]*:\n`)
	reCodexGit          = regexp.MustCompile(`(?:^|&&|\|\||;|\n|\\n|["'` + "`" + `])\s*git\b(?:\s+-c\s+\S+)*\s+(?:commit|merge)\b`)
	codexNeedles        = [][]byte{
		[]byte(`"type":"response_item"`), []byte(`"type": "response_item"`),
		[]byte(`"type":"session_meta"`), []byte(`"type": "session_meta"`),
		[]byte(`"type":"compacted"`), []byte(`"type": "compacted"`),
		[]byte(`"type":"turn_context"`), []byte(`"type": "turn_context"`),
	}
	codexTypes = map[string]bool{
		"session_meta": true, "response_item": true, "event_msg": true, "turn_context": true,
		"world_state": true, "compacted": true, "token_usage_record": true, "inter_agent_communication_metadata": true,
	}
	codexSystemFields = map[string][]string{
		"session_meta|":                     {"base_instructions"},
		"turn_context|":                     {"permission_profile", "file_system_sandbox_policy", "collaboration_mode"},
		"world_state|":                      {"state"},
		"compacted|":                        {"replacement_history", "guardian_history", "retained_context", "replacement_history_metadata"},
		"event_msg|item_completed":          {"item"},
		"event_msg|thread_settings_applied": {"thread_settings"},
		"response_item|additional_tools":    {"tools"},
		"response_item|compaction":          {"encrypted_content"},
	}
)

func codexUserParts(payload map[string]any) (human, system string) {
	var kinds []any
	if meta, ok := payload["internal_chat_message_metadata_passthrough"].(map[string]any); ok {
		kinds, _ = meta["content_item_kinds"].([]any)
	}
	var hParts, sParts []string
	list, _ := payload["content"].([]any)
	for i, it := range list {
		c, ok := it.(map[string]any)
		if !ok || provider.StrVal(c["type"]) != "input_text" {
			continue
		}
		text := provider.StrVal(c["text"])
		var kind string
		if i < len(kinds) {
			kind = provider.StrVal(kinds[i])
		}
		isUser := true
		if kind != "" {
			isUser = kind == "user.text"
		} else {
			trimmed := strings.TrimLeft(text, " \t\n\r")
			for _, pfx := range codexSystemPrefixes {
				if strings.HasPrefix(trimmed, pfx) {
					isUser = false
					break
				}
			}
		}
		if isUser {
			if loc := reCodexRequest.FindStringIndex(text); loc != nil {
				if sys := strings.TrimSpace(text[:loc[0]]); sys != "" {
					sParts = append(sParts, sys)
				}
				text = text[loc[1]:]
			}
		}
		if t := strings.TrimSpace(text); t != "" {
			if isUser {
				hParts = append(hParts, t)
			} else {
				sParts = append(sParts, t)
			}
		}
	}
	return strings.Join(hParts, "\n"), strings.Join(sParts, "\n\n")
}

func codexImages(content any, prefix string) []provider.Media {
	list, _ := content.([]any)
	var out []provider.Media
	for i, it := range list {
		if b, ok := it.(map[string]any); ok && provider.StrVal(b["type"]) == "input_image" {
			if m := provider.DecodeDataURLImage(provider.StrVal(b["image_url"]), fmt.Sprintf("%s-%d", prefix, i)); m != nil {
				out = append(out, *m)
			}
		}
	}
	return out
}

func codexOutput(v any) string {
	if s, ok := v.(string); ok {
		return s
	}
	list, _ := v.([]any)
	var out []string
	for _, it := range list {
		if b, ok := it.(map[string]any); ok {
			switch provider.StrVal(b["type"]) {
			case "input_text", "output_text":
				out = append(out, provider.StrVal(b["text"]))
			case "input_image":
				out = append(out, "[图片]")
			}
		}
	}
	return strings.Join(out, "\n")
}

func lookupCodexTitle(path, sid string) string {
	d := filepath.Dir(path)
	for i := 0; i < 5; i++ {
		f := filepath.Join(d, "session_index.jsonl")
		if _, err := os.Stat(f); err == nil {
			var name string
			_ = jsonl.EachLine(f, 0, func(line []byte) error {
				var o struct {
					ID         string `json:"id"`
					ThreadName string `json:"thread_name"`
				}
				if json.Unmarshal(jsonl.TrimLine(line), &o) == nil && o.ID == sid && o.ThreadName != "" {
					name = o.ThreadName
				}
				return nil
			})
			return name
		}
		parent := filepath.Dir(d)
		if parent == d {
			break
		}
		d = parent
	}
	return ""
}

func (p *Provider) ReadMeta(path string) (provider.SessionMeta, error) {
	m := provider.SessionMeta{SID: p.SessionIDFromPath(path)}
	var firstUser string
	var hasAI bool
	err := jsonl.EachLine(path, 0, func(line []byte) error {
		b := jsonl.TrimLine(line)
		if len(b) == 0 {
			return nil
		}
		var d map[string]any
		if json.Unmarshal(b, &d) != nil || d == nil {
			return nil
		}
		pl, _ := d["payload"].(map[string]any)
		if pl == nil {
			return nil
		}
		ts := provider.StrVal(d["timestamp"])
		switch provider.StrVal(d["type"]) {
		case "session_meta":
			if id := provider.StrVal(pl["id"]); id != "" {
				m.SID = id
			}
			if cwd := provider.StrVal(pl["cwd"]); cwd != "" {
				m.CWD = cwd
			}
			if g, ok := pl["git"].(map[string]any); ok {
				m.GitBranch = provider.StrVal(g["branch"])
			}
			if _, isStr := pl["source"].(string); !isStr && pl["source"] != nil {
				m.Sub = true
			}
		case "response_item":
			if provider.StrVal(pl["type"]) == "message" {
				switch provider.StrVal(pl["role"]) {
				case "user":
					if h, _ := codexUserParts(pl); h != "" {
						m.Turns++
						if m.Start == "" {
							m.Start = ts
						}
						if ts != "" {
							m.End = ts
						}
						if firstUser == "" {
							firstUser = provider.PrefixRunes(h, 40)
						}
					}
				case "assistant":
					hasAI = true
					if m.Start == "" {
						m.Start = ts
					}
					if ts != "" {
						m.End = ts
					}
				}
			}
		}
		return nil
	})
	if err != nil {
		return m, err
	}
	if t := lookupCodexTitle(path, m.SID); t != "" {
		m.Title = t
	}
	provider.FinalizeMeta(&m, firstUser, hasAI)
	return m, nil
}

func (p *Provider) ParseConversation(path, computer string) (provider.Transcript, error) {
	meta := provider.TranscriptMeta{Computer: computer, App: "codex"}
	if st, err := os.Stat(path); err == nil {
		meta.Size = st.Size()
	}
	var turns []provider.Turn
	type toolRef struct{ turn, block int }
	tools := map[string]toolRef{}
	cur, ln := -1, 0

	reply := func(ts string) int {
		if cur >= 0 {
			return cur
		}
		turns = append(turns, provider.Turn{Role: provider.RoleAssistant, TS: ts, Line: ln})
		cur = len(turns) - 1
		return cur
	}

	err := jsonl.EachLine(path, 0, func(line []byte) error {
		ln++
		b := jsonl.TrimLine(line)
		if !jsonl.HasAny(b, codexNeedles) {
			return nil
		}
		var d map[string]any
		if json.Unmarshal(b, &d) != nil || d == nil {
			return nil
		}
		pl, _ := d["payload"].(map[string]any)
		if pl == nil {
			return nil
		}
		t, ts := provider.StrVal(d["type"]), provider.StrVal(d["timestamp"])
		switch t {
		case "session_meta":
			if meta.ID == "" {
				meta.ID = provider.StrVal(pl["id"])
			}
			if meta.CWD == "" {
				meta.CWD = provider.StrVal(pl["cwd"])
			}
			if g, ok := pl["git"].(map[string]any); ok && meta.GitBranch == "" {
				meta.GitBranch = provider.StrVal(g["branch"])
			}
			return nil
		case "turn_context":
			if m := provider.StrVal(pl["model"]); m != "" && meta.Model == "" {
				meta.Model = m
			}
			return nil
		case "compacted":
			if m := strings.TrimSpace(provider.StrVal(pl["message"])); m != "" {
				turns = append(turns, provider.Turn{Role: provider.RoleSummary, TS: ts, Text: m, Trigger: "auto", Line: ln})
				cur = -1
			}
			return nil
		}
		if t != "response_item" {
			return nil
		}
		pt := provider.StrVal(pl["type"])
		if pt == "message" && provider.StrVal(pl["role"]) == "user" {
			human, system := codexUserParts(pl)
			imgs := codexImages(pl["content"], fmt.Sprintf("u%d", ln))
			if system != "" {
				turns = append(turns, provider.Turn{Role: provider.RoleSystem, TS: ts, Text: system, Line: ln})
			}
			if human != "" || len(imgs) > 0 {
				turns = append(turns, provider.Turn{Role: provider.RoleUser, TS: ts, Text: human, Line: ln, Media: imgs})
			}
			if human != "" || system != "" || len(imgs) > 0 {
				if meta.Start == "" {
					meta.Start = ts
				}
				meta.End, cur = ts, -1
			}
			return nil
		}
		switch pt {
		case "message":
			if provider.StrVal(pl["role"]) == "assistant" {
				if list, ok := pl["content"].([]any); ok {
					for _, it := range list {
						if c, ok := it.(map[string]any); ok && provider.StrVal(c["type"]) == "output_text" {
							if x := provider.StrVal(c["text"]); strings.TrimSpace(x) != "" {
								ti := reply(ts)
								turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockText, Text: x, Line: ln})
							}
						}
					}
				}
				if ts != "" {
					meta.End = ts
				}
			}
		case "reasoning":
			if enc := provider.StrVal(pl["encrypted_content"]); enc != "" {
				if inner, ok := provider.CleanedInner(enc); ok && strings.HasPrefix(inner, "思考过程，原 ") {
					ti := reply(ts)
					turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Cleaned: strings.TrimPrefix(inner, "思考过程，原 "), Line: ln})
					return nil
				}
			}
			if list, ok := pl["summary"].([]any); ok {
				var parts []string
				for _, it := range list {
					if m, ok := it.(map[string]any); ok {
						parts = append(parts, provider.StrVal(m["text"]))
					}
				}
				if text := strings.TrimSpace(strings.Join(parts, "\n\n")); text != "" {
					ti := reply(ts)
					turns[ti].Blocks = append(turns[ti].Blocks, provider.Block{Kind: provider.BlockThinking, Text: text, Line: ln})
				}
			}
		case "function_call", "custom_tool_call", "web_search_call", "tool_search_call":
			blk := provider.Block{Kind: provider.BlockTool, Line: ln}
			switch pt {
			case "function_call":
				blk.Name, blk.Input = provider.StrVal(pl["name"]), provider.DecodeToolInput(pl["arguments"])
			case "custom_tool_call":
				blk.Name, blk.Input = provider.StrVal(pl["name"]), provider.DecodeToolInput(pl["input"])
			default:
				blk.Name, blk.Input = strings.TrimSuffix(pt, "_call"), pl["action"]
				if blk.Input == nil {
					blk.Input = map[string]any{}
				}
			}
			ti := reply(ts)
			if id := provider.StrVal(pl["call_id"]); id != "" {
				tools[id] = toolRef{turn: ti, block: len(turns[ti].Blocks)}
			}
			turns[ti].Blocks = append(turns[ti].Blocks, blk)
		case "function_call_output", "custom_tool_call_output":
			if ref, ok := tools[provider.StrVal(pl["call_id"])]; ok {
				res := codexOutput(pl["output"])
				turns[ref.turn].Blocks[ref.block].Result = &res
				if imgs := codexImages(pl["output"], fmt.Sprintf("tr%d", ln)); len(imgs) > 0 {
					turns[ref.turn].Blocks[ref.block].Media = append(turns[ref.turn].Blocks[ref.block].Media, imgs...)
				}
			}
		}
		return nil
	})
	if err != nil {
		return provider.Transcript{}, err
	}
	if meta.ID == "" {
		meta.ID = p.SessionIDFromPath(path)
	}
	if title := lookupCodexTitle(path, meta.ID); title != "" {
		meta.Title = title
	}
	return provider.FinalizeTranscript(meta, turns), nil
}

// RewriteSlimLine 实现 Codex JSONL 单行瘦身钩子。
func (p *Provider) RewriteSlimLine(body []byte, policy slim.Policy, state *slim.State, next *float64) ([]byte, bool, bool) {
	if !bytes.Contains(body, []byte(`"payload"`)) {
		return nil, false, false
	}
	obj, ok := slim.ParseNode(body)
	if !ok || obj.Kind != slim.KindObj {
		return nil, false, false
	}
	t, ok := obj.Get("type").Str()
	pl := obj.Get("payload")
	if !ok || !codexTypes[t] || pl == nil || pl.Kind != slim.KindObj {
		return nil, false, false
	}
	obj, c0 := slim.ApplyMedia(obj, policy, next, true)
	pl = obj.Get("payload")
	c1 := applyCodexPolicy(obj, pl, t, policy, state, next)
	if !c0 && !c1 {
		return nil, false, true
	}
	return obj.Bytes(), false, true
}

func applyCodexPolicy(obj, pl *slim.Node, t string, policy slim.Policy, state *slim.State, next *float64) bool {
	var pt string
	if t == "event_msg" || t == "response_item" {
		pt, _ = pl.Get("type").Str()
	}
	ts, hasTS := obj.ParseTS()
	changed := false
	if t == "session_meta" {
		if other, _ := pl.Get("source").Get("subagent").Get("other").Str(); other == "guardian" {
			state.Guardian = true
		}
	}
	fields := codexSystemFields[t+"|"+pt]
	role, _ := pl.Get("role").Str()
	if t == "response_item" && pt == "message" && ((role != "user" && role != "assistant") || (role == "user" && state.Guardian)) {
		fields = []string{"content"}
	}
	for _, f := range fields {
		v := pl.Get(f)
		if v.IsNull() {
			continue
		}
		if t == "session_meta" && f == "base_instructions" && v.Kind == slim.KindObj {
			tx := v.Get("text")
			if tx.IsNull() || tx.IsCleaned() {
				continue
			}
			if policy.Expired(policy.System, ts, hasTS) {
				v.Set("text", slim.StringNode(provider.Placeholder("系统记录", v.RawLen())))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.System, ts, hasTS))
			}
			continue
		}
		if v.IsCleaned() {
			continue
		}
		if policy.Expired(policy.System, ts, hasTS) {
			pl.Set(f, slim.StringNode(provider.Placeholder("系统记录", v.RawLen())))
			changed = true
		} else {
			*next = math.Min(*next, policy.Expiry(policy.System, ts, hasTS))
		}
	}
	if t != "response_item" {
		return changed
	}
	switch pt {
	case "reasoning":
		var keys []string
		for _, kn := range []string{"summary", "content", "encrypted_content"} {
			if pl.Get(kn).Truthy() {
				keys = append(keys, kn)
			}
		}
		if len(keys) > 0 && !pl.Get("encrypted_content").IsCleaned() {
			if policy.Expired(policy.Thinking, ts, hasTS) {
				n := 0
				for _, kn := range keys {
					n += pl.Get(kn).RawLen()
				}
				for _, kn := range keys {
					if kn != "encrypted_content" {
						pl.Set(kn, &slim.Node{Kind: slim.KindArr})
					}
				}
				pl.Set("encrypted_content", slim.StringNode(provider.Placeholder("思考过程", n)))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.Thinking, ts, hasTS))
			}
		}
	case "function_call", "custom_tool_call":
		k := map[bool]string{true: "input", false: "arguments"}[pt == "custom_tool_call"]
		v := pl.Get(k)
		if s, ok := v.Str(); ok && reCodexGit.MatchString(s) {
			id, _ := pl.Get("call_id").Str()
			state.GitIDs["cx:"+id] = true
		} else if !v.IsNull() && !v.IsCleaned() {
			if policy.Expired(policy.ToolUse, ts, hasTS) {
				pl.Set(k, slim.StringNode(provider.Placeholder("工具参数", v.RawLen())))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.ToolUse, ts, hasTS))
			}
		}
	case "function_call_output", "custom_tool_call_output":
		id, _ := pl.Get("call_id").Str()
		if state.GitIDs["cx:"+id] {
			state.GitDone["cx:"+id] = true
		} else if v := pl.Get("output"); !v.IsNull() && !v.IsCleaned() {
			if policy.Expired(policy.ToolResult, ts, hasTS) {
				pl.Set("output", slim.StringNode(provider.Placeholder("工具结果", v.RawLen())))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.ToolResult, ts, hasTS))
			}
		}
	case "image_generation_call":
		if r := pl.Get("result"); r != nil && r.Kind == slim.KindStr && len(r.Raw)-2 > 1000 {
			if policy.Expired(policy.Media, ts, hasTS) {
				pl.Set("result", slim.StringNode(provider.Placeholder("图片", (len(r.Raw)-2)*3/4)))
				changed = true
			} else {
				*next = math.Min(*next, policy.Expiry(policy.Media, ts, hasTS))
			}
		}
	}
	return changed
}

// FixMetaLine 恢复 Codex 会话时修复首行 session_meta（还原字符串 base_instructions 并按需更新 cwd）。
func FixMetaLine(line []byte, cwd string) ([]byte, bool) {
	obj, ok := slim.ParseNode(jsonl.TrimLine(line))
	if !ok || obj.Kind != slim.KindObj {
		return nil, false
	}
	if t, _ := obj.Get("type").Str(); t != "session_meta" {
		return nil, false
	}
	pl := obj.Get("payload")
	if pl == nil || pl.Kind != slim.KindObj {
		return nil, false
	}
	changed := false
	if bi := pl.Get("base_instructions"); bi != nil && bi.Kind == slim.KindStr {
		pl.Set("base_instructions", &slim.Node{Kind: slim.KindObj, Items: []slim.KV{{Key: "text", Val: bi}}})
		changed = true
	}
	if cwd != "" {
		if cur, ok := pl.Get("cwd").Str(); !ok || cur != cwd {
			pl.Set("cwd", slim.StringNode(cwd))
			changed = true
		}
	}
	if !changed {
		return nil, false
	}
	return obj.Bytes(), true
}
