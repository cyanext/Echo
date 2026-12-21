package del

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/cyanext/echo/internal/backup"
	"github.com/cyanext/echo/internal/provider"
)

func TestPurgeStrictlyEnforcesTrashPrefix(t *testing.T) {
	dir := t.TempDir()
	trashRoot := filepath.Join(dir, ".Trash")
	_ = os.MkdirAll(trashRoot, 0o700)

	// 1. 废纸篓外文件：绝对不能删
	outside := filepath.Join(dir, "important.txt")
	_ = os.WriteFile(outside, []byte("keep"), 0o600)

	// 2. 通过 .. 企图绕过 .Trash 前缀：绝对不能删
	sneaky := filepath.Join(trashRoot, "..", "important.txt")
	err := PurgeUndo(Undo{Moves: []MovePair{{From: outside, To: sneaky}}}, trashRoot)
	if err == nil {
		t.Fatalf("预期拒绝 .. 绕过路径，却成功了")
	}
	if _, statErr := os.Stat(outside); statErr != nil {
		t.Fatalf("废纸篓外的重要文件被误删！")
	}

	// 3. 真正位于 .Trash 内的文件：允许彻底删除
	inside := filepath.Join(trashRoot, "deleted.jsonl")
	_ = os.WriteFile(inside, []byte("bye"), 0o600)
	if err := PurgeUndo(Undo{Moves: []MovePair{{From: outside, To: inside}}}, trashRoot); err != nil {
		t.Fatalf("合法废纸篓文件清除失败：%v", err)
	}
	if _, statErr := os.Stat(inside); !os.IsNotExist(statErr) {
		t.Fatalf("废纸篓文件应已被彻底删除")
	}
}

func TestTrashExtraBackupsAndRelPrefixesUndoPurge(t *testing.T) {
	dir := t.TempDir()
	trashRoot := filepath.Join(dir, ".Trash")
	appDir := filepath.Join(dir, "bak", "MyMac", "app")
	sessFile := filepath.Join(appDir, "sessions", "sid-1.jsonl")
	dbZst := filepath.Join(appDir, "conversations", "sid-1.db.zst")
	recPath := filepath.Join(appDir, "备份记录.json")
	_ = os.MkdirAll(filepath.Dir(sessFile), 0o755)
	_ = os.MkdirAll(filepath.Dir(dbZst), 0o755)
	_ = os.MkdirAll(trashRoot, 0o700)
	_ = os.WriteFile(sessFile, []byte("{}\n"), 0o600)
	_ = os.WriteFile(dbZst, []byte("zst-db"), 0o600)
	_ = backup.SaveRecord(recPath, backup.Record{
		Files: map[string]provider.FileStamp{
			"brain/sid-1/.system_generated/logs/transcript_full.jsonl": {Size: 3},
			"conversations/sid-1.db":                                   {Size: 6},
			"conversations/other.db":                                   {Size: 9},
		},
	})
	trashFn := func(p string) (string, error) {
		dst := filepath.Join(trashRoot, filepath.Base(p))
		return dst, os.Rename(p, dst)
	}
	undo, err := trashPaths(provider.DeletePaths{
		Backup:       sessFile,
		ExtraBackups: []string{dbZst},
		Record:       recPath,
		Rel:          "brain/sid-1/.system_generated/logs/transcript_full.jsonl",
		RelPrefixes:  []string{"conversations/sid-1.db", "brain/sid-1/"},
	}, trashFn)
	if err != nil {
		t.Fatalf("trashPaths 失败：%v", err)
	}
	if _, err := os.Stat(sessFile); !os.IsNotExist(err) {
		t.Fatalf("主备份未移入废纸篓")
	}
	if _, err := os.Stat(dbZst); !os.IsNotExist(err) {
		t.Fatalf("附加对话库 .db.zst 未联删移入废纸篓")
	}
	rec := backup.LoadRecord(recPath)
	if _, has := rec.Files["conversations/sid-1.db"]; has {
		t.Fatalf("备份记录中 conversations/sid-1.db 未清理")
	}
	if _, has := rec.Files["conversations/other.db"]; !has {
		t.Fatalf("无关记录 conversations/other.db 被误删")
	}
	if err := UndoTrash(undo); err != nil {
		t.Fatalf("UndoTrash 失败：%v", err)
	}
	if _, err := os.Stat(dbZst); err != nil {
		t.Fatalf("撤销删除后 .db.zst 应已恢复原位：%v", err)
	}
	// 再次移入并彻底清除
	undo2, err := trashPaths(provider.DeletePaths{Backup: sessFile, ExtraBackups: []string{dbZst}}, trashFn)
	if err != nil {
		t.Fatal(err)
	}
	if err := PurgeUndo(undo2, trashRoot); err != nil {
		t.Fatalf("PurgeUndo 失败：%v", err)
	}
	if _, err := os.Stat(filepath.Join(trashRoot, "sid-1.db.zst")); !os.IsNotExist(err) {
		t.Fatalf("彻底清除后废纸篓仍残留 .db.zst")
	}
}
