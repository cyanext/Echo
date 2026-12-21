package internal_test

import (
	"bytes"
	"go/parser"
	"go/scanner"
	"go/token"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
)

const modulePrefix = "github.com/cyanext/echo/"

// 定义严格 5 层架构映射（不含已彻底移除的 internal/secrets）。
var layerOf = map[string]int{
	// 第 0 层：纯底层（零内部依赖）
	"internal/osutil": 0,
	"internal/config": 0,
	"internal/jsonl":  0,

	// 第 1 层：数据库原语、契约、通用瘦身与三大唯一解析源适配器
	"internal/sqlite":      1,
	"internal/provider":    1,
	"internal/slim":        1,
	"internal/claude":      1,
	"internal/codex":       1,
	"internal/antigravity": 1,

	// 第 2 层：存储与索引
	"internal/index":       2,
	"internal/sharedindex": 2,
	"internal/gitlog":      2,
	"internal/stats":       2,
	"internal/storage":     2,

	// 第 3 层：业务用例
	"internal/backup":  3,
	"internal/restore": 3,
	"internal/move":    3,
	"internal/del":     3,
	"internal/export":  3,

	// 第 4 层：入口层
	"internal/server": 4,
	"internal/cli":    4,
}

var adapterPkgs = map[string]bool{
	"internal/claude":      true,
	"internal/codex":       true,
	"internal/antigravity": true,
}

var forbiddenToolLiterals = map[string]bool{
	"claude":      true,
	"codex":       true,
	"antigravity": true,
	"codebuddy":   true,
}

var packageLineLimits = map[string]int{
	"internal/jsonl":       150,
	"internal/sqlite":      200,
	"internal/slim":        360,
	"internal/sharedindex": 430,
	"internal/export":      250,
}

// 经架构拆分、全删打码、补齐旧版全量功能并接入唯一文件安全闸门/Windows跨卷安全删除/原子批次修复后的生产代码预算红线
const (
	totalProdLineLimit = 16200
	maxSingleFileLines = 850
)

type fileImports struct {
	pkg     string
	file    string
	isTest  bool
	imports []string
}

func repoRoot(t *testing.T) string {
	t.Helper()
	dir, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	for {
		if _, err := os.Stat(filepath.Join(dir, "go.mod")); err == nil {
			return dir
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			t.Fatal("未找到仓库根目录 go.mod")
		}
		dir = parent
	}
}

func scanInternal(t *testing.T, root string) (map[string]bool, []fileImports) {
	t.Helper()
	pkgs := map[string]bool{}
	var files []fileImports
	fset := token.NewFileSet()
	internalRoot := filepath.Join(root, "internal")
	err := filepath.WalkDir(internalRoot, func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			if d.Name() == "testdata" || strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.HasSuffix(d.Name(), ".go") {
			return nil
		}
		relDir, err := filepath.Rel(root, filepath.Dir(path))
		if err != nil {
			return err
		}
		pkgRel := filepath.ToSlash(relDir)
		if pkgRel == "internal" {
			return nil
		}
		pkgs[pkgRel] = true

		f, err := parser.ParseFile(fset, path, nil, parser.ImportsOnly)
		if err != nil {
			t.Fatalf("解析 %s 失败：%v", path, err)
		}
		var imps []string
		for _, imp := range f.Imports {
			raw := strings.Trim(imp.Path.Value, `"`)
			if strings.HasPrefix(raw, modulePrefix) {
				imps = append(imps, strings.TrimPrefix(raw, modulePrefix))
			}
		}
		files = append(files, fileImports{
			pkg:     pkgRel,
			file:    d.Name(),
			isTest:  strings.HasSuffix(d.Name(), "_test.go"),
			imports: imps,
		})
		return nil
	})
	if err != nil {
		t.Fatalf("扫描 internal/ 失败：%v", err)
	}
	return pkgs, files
}

func TestArchitectureBoundaries(t *testing.T) {
	root := repoRoot(t)
	pkgs, files := scanInternal(t, root)

	for p := range layerOf {
		if !pkgs[p] {
			t.Fatalf("缺失预期核心包：%s", p)
		}
	}
	for p := range pkgs {
		if _, ok := layerOf[p]; !ok {
			t.Fatalf("发现未归入 5 层架构映射的新包：%s", p)
		}
	}

	graph := map[string]map[string]bool{}
	for p := range pkgs {
		graph[p] = map[string]bool{}
	}
	for _, fi := range files {
		if !fi.isTest {
			for _, imp := range fi.imports {
				graph[fi.pkg][imp] = true
			}
		}
	}

	t.Run("零循环依赖", func(t *testing.T) {
		state := map[string]int{}
		var dfs func(u string, stack []string)
		dfs = func(u string, stack []string) {
			state[u] = 1
			for v := range graph[u] {
				if state[v] == 1 {
					t.Errorf("检测到循环依赖：%s -> %s", strings.Join(append(stack, u), " -> "), v)
					continue
				}
				if state[v] == 0 {
					dfs(v, append(stack, u))
				}
			}
			state[u] = 2
		}
		for p := range graph {
			if state[p] == 0 {
				dfs(p, nil)
			}
		}
	})

	t.Run("严格5层单向依赖边界", func(t *testing.T) {
		for _, fi := range files {
			if fi.isTest {
				continue
			}
			myLayer := layerOf[fi.pkg]
			for _, imp := range fi.imports {
				targetLayer, ok := layerOf[imp]
				if !ok {
					t.Errorf("未知内部依赖：%s/%s -> %s", fi.pkg, fi.file, imp)
					continue
				}
				if myLayer == 0 {
					t.Errorf("第 0 层包 %s/%s 禁止依赖任何内部包（发现 %s）", fi.pkg, fi.file, imp)
				}
				if targetLayer > myLayer {
					t.Errorf("越层依赖违例：%s (L%d) 禁止依赖上层包 %s (L%d)", fi.pkg, myLayer, imp, targetLayer)
				}
			}
		}
	})

	t.Run("公共层禁止依赖适配器且适配器横向零互引", func(t *testing.T) {
		for _, fi := range files {
			if fi.isTest {
				continue
			}
			if fi.pkg == "internal/provider" {
				for _, imp := range fi.imports {
					if adapterPkgs[imp] || imp == "internal/slim" {
						t.Errorf("契约层 %s/%s 禁止依赖实现包 %s", fi.pkg, fi.file, imp)
					}
				}
			}
			if adapterPkgs[fi.pkg] {
				for _, imp := range fi.imports {
					if adapterPkgs[imp] && imp != fi.pkg {
						t.Errorf("适配器 %s/%s 禁止横向互引另一适配器 %s", fi.pkg, fi.file, imp)
					}
				}
			} else {
				for _, imp := range fi.imports {
					if adapterPkgs[imp] {
						t.Errorf("公共层 %s/%s 禁止直接依赖具体适配器包 %s", fi.pkg, fi.file, imp)
					}
				}
			}
		}
	})

	t.Run("cli严禁导入server且server严禁导入cli", func(t *testing.T) {
		for _, fi := range files {
			if fi.pkg == "internal/cli" {
				for _, imp := range fi.imports {
					if imp == "internal/server" {
						t.Errorf("架构违例：internal/cli/%s 禁止导入 internal/server", fi.file)
					}
				}
			}
			if fi.pkg == "internal/server" {
				for _, imp := range fi.imports {
					if imp == "internal/cli" {
						t.Errorf("架构违例：internal/server/%s 禁止导入 internal/cli", fi.file)
					}
				}
			}
		}
	})

	t.Run("公共层禁止硬编码供应商路径与工具名", func(t *testing.T) {
		vendorDirRe := regexp.MustCompile(`(\.claude|\.codex|\.gemini)`)
		for _, fi := range files {
			if fi.isTest || adapterPkgs[fi.pkg] {
				continue
			}
			rel := fi.pkg + "/" + fi.file
			src, err := os.ReadFile(filepath.Join(root, filepath.FromSlash(rel)))
			if err != nil {
				t.Fatalf("读取 %s 失败：%v", rel, err)
			}
			var s scanner.Scanner
			fset := token.NewFileSet()
			fileTok := fset.AddFile(rel, fset.Base(), len(src))
			s.Init(fileTok, src, nil, 0)
			for {
				pos, tok, lit := s.Scan()
				if tok == token.EOF {
					break
				}
				if tok != token.STRING {
					continue
				}
				unquoted := strings.Trim(lit, "\"`")
				ln := fileTok.Position(pos).Line
				if vendorDirRe.MatchString(unquoted) {
					t.Errorf("公共层违例：%s:%d 禁止硬编码供应商路径（.claude/.codex/.gemini）：%s", rel, ln, lit)
				}
				// 检查硬编码工具名（仅 internal/config 配置结构字段 tag 例外）
				if fi.pkg != "internal/config" && forbiddenToolLiterals[strings.ToLower(unquoted)] {
					t.Errorf("公共层违例：%s:%d 禁止硬编码工具名 %s", rel, ln, lit)
				}
			}
		}
	})

	t.Run("单包与全仓生产代码行数预算门禁", func(t *testing.T) {
		pkgLines := map[string]int{}
		totalLines := 0
		countFile := func(p string) int {
			b, err := os.ReadFile(p)
			if err != nil || len(b) == 0 {
				return 0
			}
			n := bytes.Count(b, []byte{'\n'})
			if b[len(b)-1] != '\n' {
				n++
			}
			return n
		}
		for _, sub := range []string{"internal", "cmd/echo"} {
			_ = filepath.WalkDir(filepath.Join(root, filepath.FromSlash(sub)), func(p string, d fs.DirEntry, err error) error {
				if err != nil || d.IsDir() || !strings.HasSuffix(d.Name(), ".go") || strings.HasSuffix(d.Name(), "_test.go") {
					return nil
				}
				n := countFile(p)
				if n > maxSingleFileLines {
					relFile, _ := filepath.Rel(root, p)
					t.Errorf("单文件可维护性行数超标：%s 实际 %d 行 > 上限 %d 行", filepath.ToSlash(relFile), n, maxSingleFileLines)
				}
				totalLines += n
				relDir, _ := filepath.Rel(root, filepath.Dir(p))
				pkgLines[filepath.ToSlash(relDir)] += n
				return nil
			})
		}
		totalLines += countFile(filepath.Join(root, "assets.go"))

		for pkg, limit := range packageLineLimits {
			if got := pkgLines[pkg]; got > limit {
				t.Errorf("单包行数超标：%s 实际 %d 行 > 上限 %d 行", pkg, got, limit)
			}
		}
		if totalLines > totalProdLineLimit {
			t.Errorf("全仓 Go 生产代码行数超标：实际 %d 行 > 上限 %d 行", totalLines, totalProdLineLimit)
		}
	})
}

func TestZeroCGOCrossCompileWindows(t *testing.T) {
	root := repoRoot(t)
	cmd := exec.Command("go", "build", "./cmd/echo")
	cmd.Dir = root
	cmd.Env = append(os.Environ(), "CGO_ENABLED=0", "GOOS=windows", "GOARCH=amd64")
	outBin := filepath.Join(t.TempDir(), "echo.exe")
	cmd.Args = []string{"go", "build", "-o", outBin, "./cmd/echo"}
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build ./cmd/echo 失败：%v\n%s", err, string(out))
	}
}
