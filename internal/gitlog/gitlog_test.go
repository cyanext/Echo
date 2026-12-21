package gitlog

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestParseLogRemovesDeadFilesField(t *testing.T) {
	raw := "\x1eabcdef1234567890\x1f2026-12-10T10:00:00+08:00\x1f重构核心五层架构\n10\t2\tcmd/echo/main.go\n"
	items := ParseLog(raw)
	if len(items) != 1 || items[0].A != 10 || items[0].R != 2 || items[0].S != "重构核心五层架构" {
		t.Fatalf("ParseLog 解析错误：%+v", items)
	}
	rec := Record{Version: FormatVersion, Root: "abcdef123456", Project: "echo", Path: "/code/echo", Commits: items}
	b, err := json.Marshal(rec)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(b), `"f":`) || !strings.Contains(string(b), `"version":1`) {
		t.Fatalf("Record 序列化结构错误：%s", string(b))
	}
}
