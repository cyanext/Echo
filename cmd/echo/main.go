// Command echo 是回响（Echo）统一纯 Go 零 CGO 单二进制入口：
// - echo serve --addr 127.0.0.1:0 --web <dir> 启动本地 HTTP+SSE 服务并输出 JSON 启动信息（供多端薄外壳消费）
// - 作为 ech 软链或传入 CLI 子命令时直接运行 ech 命令行。
package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	echoassets "github.com/cyanext/echo"
	"github.com/cyanext/echo/internal/antigravity"
	"github.com/cyanext/echo/internal/claude"
	"github.com/cyanext/echo/internal/cli"
	"github.com/cyanext/echo/internal/codex"
	"github.com/cyanext/echo/internal/config"
	"github.com/cyanext/echo/internal/provider"
	"github.com/cyanext/echo/internal/server"
)

// Version 可在编译时通过 -ldflags "-X main.Version=vX.Y.Z" 注入。
var Version = "dev"

func main() {
	reg := provider.NewRegistry(
		claude.New(),
		codex.New(),
		antigravity.New(),
	)
	supportDir := config.DefaultSupportDir()

	app := &cli.App{
		Version:      Version,
		SupportDir:   supportDir,
		ConfigPath:   config.Path(supportDir),
		Registry:     reg,
		SkillContent: echoassets.SkillMarkdown(Version),
		ServeFn: func(args []string) error {
			return runServe(args, reg, supportDir)
		},
	}

	argv := os.Args[1:]
	exeName := strings.TrimSuffix(filepath.Base(os.Args[0]), ".exe")
	if exeName != "ech" && len(argv) == 0 {
		argv = []string{"help"}
	}
	os.Exit(app.Run(argv))
}

func runServe(args []string, reg *provider.Registry, supportDir string) error {
	fsFlags := flag.NewFlagSet("serve", flag.ContinueOnError)
	addr := fsFlags.String("addr", "127.0.0.1:0", "监听地址（仅允许回环地址）")
	webDir := fsFlags.String("web", os.Getenv("ECHO_WEB"), "静态网页目录（可选）")
	token := fsFlags.String("token", "", "固定鉴权 token（可选，默认随机生成 32 字节 hex）")
	watchStdin := fsFlags.Bool("watch-stdin", false, "监听标准输入关闭（宿主异常退出时优雅停机）")
	if err := fsFlags.Parse(args); err != nil {
		return err
	}

	var webFS fs.FS
	if dir := strings.TrimSpace(*webDir); dir != "" {
		st, err := os.Stat(dir)
		if err != nil || !st.IsDir() {
			return fmt.Errorf("无效的网页目录：%s", dir)
		}
		webFS = os.DirFS(dir)
	} else {
		webFS = echoassets.WebFS()
	}

	srv, err := server.New(server.Options{
		Token:        *token,
		Version:      Version,
		SupportDir:   supportDir,
		ConfigPath:   config.Path(supportDir),
		Registry:     reg,
		WebFS:        webFS,
		SkillContent: echoassets.SkillMarkdown(Version),
	})
	if err != nil {
		return err
	}

	sigCtx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithCancel(sigCtx)
	defer cancel()
	if *watchStdin {
		go func() {
			_, _ = io.Copy(io.Discard, os.Stdin)
			cancel()
		}()
	}

	return srv.ListenAndServe(ctx, *addr, func(listenAddr, tok string) {
		info := map[string]string{
			"addr":    listenAddr,
			"url":     "http://" + listenAddr,
			"token":   tok,
			"ticket":  srv.IssueTicket(),
			"version": Version,
		}
		if b, err := json.Marshal(info); err == nil {
			fmt.Println(string(b))
		}
	})
}
