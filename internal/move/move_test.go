package move

import (
	"os"
	"path/filepath"
	"testing"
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
