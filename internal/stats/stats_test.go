package stats

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/cyanext/echo/internal/provider"
)

func TestCrossMachineForgetTombstoneDoesNotTouchOtherComputer(t *testing.T) {
	backupRoot := t.TempDir()
	macA := filepath.Join(backupRoot, "MacA")
	macB := filepath.Join(backupRoot, "MacB")
	_ = os.MkdirAll(macA, 0o755)
	_ = os.MkdirAll(macB, 0o755)

	err := AddDeleted([]DeletedSession{
		{
			SID:     "sess-aaaaaaaa",
			T:       "A的已删会话",
			CWD:     "/tmp/proj",
			C:       "MacA",
			Deleted: "2026-12-01T00:00:00Z",
			Days:    map[string]provider.DayStat{"2026-12-01": {M: 5}},
		},
		{
			SID:     "sess-bbbbbbbb",
			T:       "A的保留统计会话",
			CWD:     "/tmp/proj",
			C:       "MacA",
			Deleted: "2026-12-02T00:00:00Z",
			Days:    map[string]provider.DayStat{"2026-12-02": {M: 3}},
		},
	}, macA)
	if err != nil {
		t.Fatal(err)
	}
	beforeA, err := os.ReadFile(DeletedURL(macA))
	if err != nil {
		t.Fatal(err)
	}

	// 在 MacB 遗忘 MacA 的 sess-aaaaaaaa：只能写 MacB/遗忘记录.json，绝不能改动 MacA 目录
	if err := Forget(macB, []string{"MacA/sess-aaaaaaaa"}, time.Now()); err != nil {
		t.Fatalf("Forget 失败：%v", err)
	}

	afterA, err := os.ReadFile(DeletedURL(macA))
	if err != nil {
		t.Fatal(err)
	}
	if string(beforeA) != string(afterA) {
		t.Fatalf("严禁改写其他电脑的已删除统计文件！")
	}
	if _, err := os.Stat(ForgetURL(macA)); !os.IsNotExist(err) {
		t.Fatalf("严禁在其他电脑目录下写入遗忘记录.json！")
	}
	if _, err := os.Stat(ForgetURL(macB)); err != nil {
		t.Fatalf("本机目录应存在遗忘记录.json：%v", err)
	}

	// 汇总求差：仅剩余 sess-bbbbbbbb
	all := LoadAllDeleted(backupRoot)
	if len(all) != 1 || all[0].SID != "sess-bbbbbbbb" {
		t.Fatalf("汇总求差结果不符：%+v", all)
	}
}
