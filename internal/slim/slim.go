// Package slim 提供零供应商硬编码的保序 JSON 节点、媒体占位剥离与流式 JSONL 瘦身引擎。
package slim

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/cyanext/echo/internal/jsonl"
	"github.com/cyanext/echo/internal/provider"
)

const (
	CleanedKey                            = provider.CleanedKey
	KindObj, KindArr, KindStr, KindScalar = 1, 2, 3, 4
)

type (
	KV struct {
		Key string
		Val *Node
	}
	Node struct {
		Kind  uint8
		Items []KV
		Arr   []*Node
		Raw   []byte
	}
	Policy struct {
		ToolUse, ToolResult, Thinking, System, Media int
		Now                                          time.Time
		CompleteOnly                                 bool
	}
	State struct {
		GitIDs, GitDone map[string]bool
		Guardian        bool
	}
	Stats struct {
		BytesIn, BytesOut          int64
		DroppedLines, ChangedLines int
		NextExpiry                 float64
	}
	Hook     func(body []byte, policy Policy, state *State, nextExpiry *float64) (rewritten []byte, stubbed, handled bool)
	Rewriter interface {
		RewriteSlimLine(body []byte, policy Policy, state *State, nextExpiry *float64) (rewritten []byte, stubbed, handled bool)
	}
)

func ParseNode(b []byte) (*Node, bool) {
	var n Node
	return &n, json.Unmarshal(b, &n) == nil && n.Kind != 0
}

func (n *Node) UnmarshalJSON(b []byte) error {
	if b = bytes.TrimSpace(b); len(b) == 0 {
		return io.EOF
	}
	if b[0] == '[' {
		n.Kind = KindArr
		return json.Unmarshal(b, &n.Arr)
	}
	if b[0] != '{' {
		if n.Kind, n.Raw = KindScalar, append([]byte(nil), b...); b[0] == '"' {
			n.Kind = KindStr
		}
		return nil
	}
	n.Kind = KindObj
	dec := json.NewDecoder(bytes.NewReader(b))
	_, err := dec.Token()
	for err == nil && dec.More() {
		var kt json.Token
		var v Node
		if kt, err = dec.Token(); err == nil {
			if err = dec.Decode(&v); err == nil {
				n.Items = append(n.Items, KV{Key: kt.(string), Val: &v})
			}
		}
	}
	if err == nil {
		_, err = dec.Token()
	}
	return err
}

func (n *Node) RawLen() int         { return len(n.Bytes()) }
func (n *Node) Bytes() (out []byte) { n.write(&out); return out }

func (n *Node) write(out *[]byte) {
	if n == nil {
		*out = append(*out, "null"...)
	} else if n.Kind >= KindStr {
		*out = append(*out, n.Raw...)
	} else if n.Kind == KindArr {
		*out = append(*out, '[')
		for i, v := range n.Arr {
			if i > 0 {
				*out = append(*out, ',')
			}
			v.write(out)
		}
		*out = append(*out, ']')
	} else {
		*out = append(*out, '{')
		for i, kv := range n.Items {
			if i > 0 {
				*out = append(*out, ',')
			}
			*out = append(append(*out, jsonl.JSONString(kv.Key)...), ':')
			kv.Val.write(out)
		}
		*out = append(*out, '}')
	}
}

func (n *Node) Get(key string) *Node {
	if n != nil && n.Kind == KindObj {
		for i := len(n.Items) - 1; i >= 0; i-- {
			if n.Items[i].Key == key {
				return n.Items[i].Val
			}
		}
	}
	return nil
}

func (n *Node) Set(key string, val *Node) {
	for i := len(n.Items) - 1; i >= 0; i-- {
		if n.Items[i].Key == key {
			n.Items[i].Val = val
			return
		}
	}
	n.Items = append(n.Items, KV{Key: key, Val: val})
}

func (n *Node) Str() (s string, ok bool) {
	return s, n != nil && n.Kind == KindStr && json.Unmarshal(n.Raw, &s) == nil
}
func (n *Node) ScalarInt() (int, bool) {
	if n != nil && n.Kind == KindScalar {
		v, err := strconv.Atoi(string(n.Raw))
		return v, err == nil
	}
	return 0, false
}
func (n *Node) IsNull() bool { return n == nil || (n.Kind == KindScalar && string(n.Raw) == "null") }
func (n *Node) Truthy() bool {
	return n != nil && ((n.Kind == KindStr && len(n.Raw) > 2) || (n.Kind == KindArr && len(n.Arr) > 0) ||
		(n.Kind == KindObj && len(n.Items) > 0) || (n.Kind == KindScalar && !strings.Contains(",null,false,0,0.0,", ","+string(n.Raw)+",")))
}
func (n *Node) IsCleaned() bool {
	return n != nil && ((n.Kind == KindStr && bytes.HasPrefix(n.Raw, []byte(`"[`+CleanedKey+`：`))) || n.Get(CleanedKey) != nil)
}
func (n *Node) ParseTS() (time.Time, bool) {
	for _, k := range []string{"timestamp", "created_at"} {
		if s, ok := n.Get(k).Str(); ok && s != "" {
			if t, ok := provider.ParseTime(s); ok {
				return t, true
			}
		}
	}
	return time.Time{}, false
}

func StringNode(s string) *Node { return &Node{Kind: KindStr, Raw: jsonl.JSONString(s)} }
func TextBlock(text string) *Node {
	return &Node{Kind: KindObj, Items: []KV{{Key: "type", Val: StringNode("text")}, {Key: "text", Val: StringNode(text)}}}
}
func CleanedObj(t string, tp *Node) *Node {
	var items []KV
	if tp != nil {
		items = append(items, KV{Key: "type", Val: tp})
	}
	return &Node{Kind: KindObj, Items: append(items, KV{Key: CleanedKey, Val: StringNode(t)})}
}

func (p Policy) Key() string {
	return fmt.Sprintf("%d,%d,%d,%d,%d", p.ToolUse, p.ToolResult, p.Thinking, p.System, p.Media)
}
func (p Policy) Expired(days int, ts time.Time, hasTS bool) bool {
	if days <= 0 || !hasTS {
		return days == 0
	}
	now := p.Now
	if now.IsZero() {
		now = time.Now()
	}
	return now.Sub(ts).Seconds() > float64(days)*86400
}
func (p Policy) Expiry(days int, ts time.Time, hasTS bool) float64 {
	if days <= 0 || !hasTS {
		return math.Inf(1)
	}
	return float64(ts.UnixNano())/1e9 + float64(days)*86400
}

func NewState() *State { return &State{GitIDs: map[string]bool{}, GitDone: map[string]bool{}} }
func (s *State) GitPending() (out []string) {
	for id := range s.GitIDs {
		if !s.GitDone[id] {
			out = append(out, id)
		}
	}
	sort.Strings(out)
	return out
}

func StripMedia(n *Node, stripDataURL bool) (*Node, bool) {
	if n == nil {
		return nil, false
	}
	if stripDataURL && n.Kind == KindStr && len(n.Raw)-2 > 1000 && bytes.HasPrefix(n.Raw, []byte(`"data:`)) {
		if idx := bytes.Index(n.Raw[1:min(len(n.Raw)-1, 101)], []byte(";base64,")); idx >= 0 {
			kind := map[bool]string{true: "图片", false: "文件"}[bytes.HasPrefix(n.Raw, []byte(`"data:image/`))]
			return StringNode(provider.Placeholder(kind, max(0, (len(n.Raw)-2-(idx+7)-1)*3/4))), true
		}
	}
	if n.Kind == KindObj {
		if t, _ := n.Get("type").Str(); (t == "image" || t == "document") && n.Get("source") != nil {
			if st, _ := n.Get("source").Get("type").Str(); st == "base64" {
				ln := 0
				if d := n.Get("source").Get("data"); d != nil && d.Kind == KindStr {
					ln = max(0, len(d.Raw)-2)
				}
				return TextBlock(provider.Placeholder(map[bool]string{true: "文件", false: "图片"}[t == "document"], ln*3/4)), true
			}
		}
		changed, out := false, &Node{Kind: KindObj, Items: make([]KV, 0, len(n.Items)+1)}
		for _, kv := range n.Items {
			if kv.Key == "base64" && kv.Val != nil && kv.Val.Kind == KindStr && len(kv.Val.Raw)-2 > 1000 {
				out.Set("base64", StringNode(""))
				out.Set("slimmed", &Node{Kind: KindScalar, Raw: []byte("true")})
				changed = true
			} else {
				nv, c := StripMedia(kv.Val, stripDataURL)
				out.Items, changed = append(out.Items, KV{Key: kv.Key, Val: nv}), changed || c
			}
		}
		if changed {
			return out, true
		}
	} else if n.Kind == KindArr {
		changed, out := false, make([]*Node, len(n.Arr))
		for i, v := range n.Arr {
			nv, c := StripMedia(v, stripDataURL)
			out[i], changed = nv, changed || c
		}
		if changed {
			return &Node{Kind: KindArr, Arr: out}, true
		}
	}
	return n, false
}

func ApplyMedia(n *Node, p Policy, next *float64, stripDataURL bool) (*Node, bool) {
	if s, c := StripMedia(n, stripDataURL); c {
		ts, ok := n.ParseTS()
		if p.Expired(p.Media, ts, ok) {
			return s, true
		}
		*next = math.Min(*next, p.Expiry(p.Media, ts, ok))
	}
	return n, false
}

func HookOf(v any) Hook {
	if r, ok := v.(Rewriter); ok {
		return r.RewriteSlimLine
	}
	return nil
}

func SlimFile(src, dst string, policy Policy, fromOffset int64, state *State, hook Hook) (Stats, error) {
	if state == nil {
		state = NewState()
	}
	var fout *os.File
	var err error
	if dst != "" {
		flags := map[bool]int{true: os.O_CREATE | os.O_WRONLY | os.O_APPEND, false: os.O_CREATE | os.O_WRONLY | os.O_TRUNC}[fromOffset > 0]
		if fout, err = os.OpenFile(dst, flags, 0o600); err != nil {
			return Stats{NextExpiry: math.Inf(1)}, err
		}
		defer fout.Close()
	}
	stats, out := Stats{NextExpiry: math.Inf(1)}, make([]byte, 0, 1<<20)
	flush := func() (werr error) {
		if fout != nil && len(out) > 0 {
			_, werr = fout.Write(out)
		}
		out = out[:0]
		return werr
	}
	step := func(line []byte) error {
		stats.BytesIn += int64(len(line))
		body, before := jsonl.TrimLine(line), len(out)
		var r []byte
		var stub bool
		if hook != nil {
			r, stub, _ = hook(body, policy, state, &stats.NextExpiry)
		}
		if stub && !bytes.Equal(body, r) {
			out, stats.DroppedLines = append(append(out, r...), '\n'), stats.DroppedLines+1
		} else if !stub && r != nil {
			out, stats.ChangedLines = append(append(out, r...), '\n'), stats.ChangedLines+1
		} else {
			out = append(out, line...)
		}
		if stats.BytesOut += int64(len(out) - before); len(out) >= 8<<20 {
			return flush()
		}
		return nil
	}
	if fromOffset > 0 || policy.CompleteOnly {
		_, err = jsonl.EachCompleteLine(src, fromOffset, func(_ int64, line []byte) error { return step(line) })
	} else {
		err = jsonl.EachLine(src, fromOffset, step)
	}
	if err == nil {
		if err = flush(); err == nil && fout != nil {
			err = fout.Sync()
		}
	}
	return stats, err
}
