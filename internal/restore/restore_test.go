package restore

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/cyanext/echo/internal/claude"
	"github.com/cyanext/echo/internal/osutil"
	"github.com/cyanext/echo/internal/provider"
)

func TestRestoreRejectsInvalidSessionID(t *testing.T) {
	reg := provider.NewRegistry(claude.New())
	for _, bad := range []string{"../evil", "a/b/c", "short", "has..dots"} {
		_, err := Restore(reg, provider.Session{
			SessionID: bad,
			App:       "claude",
			Path:      "/tmp/x.jsonl",
		}, "/tmp", false, nil, time.Now())
		if err == nil {
			t.Errorf("预期拒绝非法 sessionId=%q，却未报错", bad)
		}
	}
}

func TestReplaceWithRollbackRestoresFromTrashOnFailure(t *testing.T) {
	dir := t.TempDir()
	trashDir := filepath.Join(dir, ".Trash")
	_ = os.MkdirAll(trashDir, 0o700)

	origFile := filepath.Join(dir, "session.jsonl")
	origContent := "ORIGINAL_CONTENT_MUST_SURVIVE"
	if err := os.WriteFile(origFile, []byte(origContent), 0o600); err != nil {
		t.Fatal(err)
	}

	missingStaged := filepath.Join(dir, "non-existent.echo-tmp")
	trashFn := func(p string) (string, error) {
		dst := filepath.Join(trashDir, filepath.Base(p))
		return dst, os.Rename(p, dst)
	}
	_, err := osutil.ReplaceWithRollback(missingStaged, origFile, trashFn)
	if err == nil {
		t.Fatalf("预期替换失败，却返回 nil")
	}
	got, rErr := os.ReadFile(origFile)
	if rErr != nil || string(got) != origContent {
		t.Fatalf("回滚失败，原文件丢失或损坏：err=%v got=%q", rErr, string(got))
	}
}

func TestResumeCommandSingleQuoteEscaping(t *testing.T) {
	cmd := ResumeCommand("claude --resume", "/Users/o'neil/my proj/$(rm -rf /)", "abcd1234-5678")
	want := `cd '/Users/o'\''neil/my proj/$(rm -rf /)' && claude --resume 'abcd1234-5678'`
	if cmd != want || strings.Contains(cmd, `"`) {
		t.Fatalf("恢复命令单引号转义错误：\ngot:  %s\nwant: %s", cmd, want)
	}
}
