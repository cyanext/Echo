package move

import (
	"database/sql"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/cyanext/echo/internal/antigravity"
	"github.com/cyanext/echo/internal/provider"
)

func TestGuessFindsMovedAndRenamedFolders(t *testing.T) {
	root := t.TempDir()
	// 1. 同名挪走场景
	movedTarget := filepath.Join(root, "archive", "alpha-project")
	_ = os.MkdirAll(movedTarget, 0o755)
	cands := Guess(filepath.Join(root, "alpha-project"), false)
	if len(cands) == 0 || cands[0].Path != movedTarget || !cands[0].Moved {
		t.Fatalf("未能猜出挪走后的目录：%+v", cands)
	}

	// 2. 同级改名场景（去掉序号、中文相似字匹配）
	parent := filepath.Join(root, "projects")
	renamed := filepath.Join(parent, "02_回响架构升级")
	_ = os.MkdirAll(renamed, 0o755)
	cands2 := Guess(filepath.Join(parent, "01_回响架构"), false)
	if len(cands2) == 0 || cands2[0].Path != renamed || cands2[0].Moved {
		t.Fatalf("未能猜出改名后的目录：%+v", cands2)
	}
}

func TestMoveDirDetectsOpenAntigravityAndPreventsHalfMigration(t *testing.T) {
	root := t.TempDir()
	// 隔离用户目录与 Windows AppData 环境变量，避免在 Windows Runner 的 AppData\Local\Temp 下触发受保护目录拦截
	fakeHome := filepath.Join(root, "fake-home")
	_ = os.MkdirAll(fakeHome, 0o755)
	t.Setenv("HOME", fakeHome)
	t.Setenv("USERPROFILE", fakeHome)
	t.Setenv("APPDATA", filepath.Join(fakeHome, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(fakeHome, "AppData", "Local"))

	oldDir := filepath.Join(root, "proj-old")
	newDir := filepath.Join(root, "proj-new")
	_ = os.MkdirAll(oldDir, 0o755)

	agyRoot := filepath.Join(root, "agy-cli")
	_ = os.MkdirAll(filepath.Join(agyRoot, "conversations"), 0o755)
	sid1 := "60eb2fa8-1e45-4fe1-957a-3617bf76c432"
	sid2 := "b7080d95-7982-485f-9122-a0ae54b29fb4"
	oldURI := antigravity.PathToWorkspaceURI(oldDir)

	sumPath := filepath.Join(agyRoot, "conversation_summaries.db")
	db, err := sql.Open("sqlite", sumPath)
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`CREATE TABLE conversation_summaries(conversation_id TEXT PRIMARY KEY, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT, nesting_depth INTEGER, source TEXT);
INSERT INTO conversation_summaries VALUES(?, 'ARR 数据修复', ?, '', 0, 'CLI'), (?, '子会话', ?, ?, 1, 'CLI');`,
		sid1, `["`+oldURI+`"]`, sid2, `["`+oldURI+`"]`, sid1)
	if err != nil {
		t.Fatal(err)
	}
	db.Close()
	oldTime := time.Now().Add(-10 * time.Minute)
	_ = os.Chtimes(sumPath, oldTime, oldTime)

	open := true
	ap := &antigravity.Provider{
		HomeDir:      root,
		Origins:      []string{agyRoot},
		DBBackupsDir: filepath.Join(root, "bak"),
		OpenCheck:    func(id string) bool { return open && (id == sid1 || id == sid2) },
	}
	reg := provider.NewRegistry(ap)

	// 1. --dry-run 应完整返回待迁移会话并列出全部正在运行的会话
	dryRes, err := MoveDirWithOpts(oldDir, newDir, MoveOptions{MoveFolder: true, DryRun: true}, "MacMini", "", reg, nil)
	if err != nil {
		t.Fatalf("DryRun 不应直接失败：%v", err)
	}
	if dryRes.Moved != 2 || len(dryRes.OpenSessions) != 2 {
		t.Fatalf("DryRun 预期 2 个待迁且 2 个运行中，实际 moved=%d open=%d", dryRes.Moved, len(dryRes.OpenSessions))
	}

	// 2. 实际执行时存在运行中会话：必须阻断且源文件夹未动（零半迁移）
	_, err = MoveDirWithOpts(oldDir, newDir, MoveOptions{MoveFolder: true, DryRun: false}, "MacMini", "", reg, nil)
	if err == nil || !strings.Contains(err.Error(), "正在运行") || !strings.Contains(err.Error(), "ARR 数据修复") {
		t.Fatalf("存在运行中会话时执行必须拒绝并提示关闭，实际 err=%v", err)
	}
	if _, statErr := os.Stat(oldDir); statErr != nil {
		t.Fatalf("被拦截后源文件夹不应被移动")
	}

	// 3. 关闭全部运行中会话后再执行：文件夹与 2 个 Antigravity 会话全部迁移成功
	open = false
	execRes, err := MoveDirWithOpts(oldDir, newDir, MoveOptions{MoveFolder: true, DryRun: false}, "MacMini", "", reg, nil)
	if err != nil || execRes.Moved != 2 {
		t.Fatalf("关闭运行中会话后执行应成功迁 2 个，实际 moved=%d err=%v", execRes.Moved, err)
	}
	if _, statErr := os.Stat(newDir); statErr != nil {
		t.Fatalf("目标文件夹未移动到位")
	}
}
