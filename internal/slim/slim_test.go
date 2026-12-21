package slim

import (
	"bytes"
	"encoding/base64"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestSlimFileMediaAndHookInjection(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "in.jsonl")
	dst := filepath.Join(dir, "out.jsonl")

	bigB64 := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte("x"), 1500))
	content := strings.Join([]string{
		`{"type":"stub_me","payload":{"huge":123}}`,
		`{"type":"msg","timestamp":"2026-01-01T00:00:00Z","img":{"type":"image","source":{"type":"base64","data":"` + bigB64 + `"}}}`,
	}, "\n") + "\n"
	if err := os.WriteFile(src, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}

	policy := Policy{ToolUse: 30, ToolResult: 30, Thinking: 0, System: 0, Media: 0, Now: time.Date(2026, 12, 14, 0, 0, 0, 0, time.UTC)}
	hook := func(body []byte, p Policy, _ *State, next *float64) ([]byte, bool, bool) {
		n, ok := ParseNode(body)
		if !ok {
			return nil, false, false
		}
		if typ, _ := n.Get("type").Str(); typ == "stub_me" {
			return []byte(`{"type":"stub_me","已清理":"请求记录"}`), true, true
		}
		if n2, changed := ApplyMedia(n, p, next, true); changed {
			return n2.Bytes(), false, true
		}
		return nil, false, true
	}

	st, err := SlimFile(src, dst, policy, 0, NewState(), hook)
	if err != nil {
		t.Fatalf("SlimFile 失败：%v", err)
	}
	if st.DroppedLines != 1 || st.ChangedLines != 1 {
		t.Fatalf("统计异常：%+v", st)
	}
	outBytes, err := os.ReadFile(dst)
	if err != nil {
		t.Fatal(err)
	}
	outStr := string(outBytes)
	if !strings.Contains(outStr, `"已清理":"请求记录"`) || !strings.Contains(outStr, "[已清理：图片") {
		t.Fatalf("钩子或媒体占位未生效：%s", outStr)
	}
}
