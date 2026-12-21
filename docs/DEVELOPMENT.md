# 回响开发说明

给参与回响开发的工程师看：目录结构、架构分层、编译测试与发版流程。产品用法见 [README.md](../README.md)，更新记录见 [CHANGELOG.md](../CHANGELOG.md)，接口与分层契约见 [go-web-contract.md](go-web-contract.md)。

## 目录结构

```text
cmd/echo/           纯 Go 零 CGO 单二进制入口（echo serve / ech CLI）
internal/           5 层单向依赖核心包（由 internal/arch_test.go 守卫）
  osutil/           跨平台文件锁、原子写、跨卷废纸篓带回滚替换、路径校验
  config/           config.json 读写、默认备份目录、电脑名校验
  jsonl/            2MB 流式 JSONL/.zst 读取、EachCompleteLine 完整行消费
  sqlite/           纯 Go modernc.org/sqlite 封装（WAL + busy_timeout + ImmediateTx）
  provider/         统一 Provider 契约、Caps 能力矩阵与公共值对象
  slim/             通用保序 JSON AST 瘦身引擎（公共层零供应商硬编码）
  claude/           Claude Code 适配器（扫描、解析、瘦身、改名、恢复、记忆迁移）
  codex/            Codex 适配器（扫描、解析、瘦身、SQLite 同步、恢复、清理）
  antigravity/      Antigravity 适配器（解析、step_type=132 瘦身、zstd 压缩/恢复）
  index/            本机索引（索引.sqlite：分段、提交提取、全文搜索、分支链、缓存）
  sharedindex/      跨应用共享索引（cyanext/会话索引.sqlite：增量追赶、过滤下推）
  gitlog/           本地 Git 提交只读采集与跨机去重合并
  stats/            总览聚合（含 subagents 指纹）、已删除统计与价格同步
  storage/          按需扫描本机/备份占用与按内容类型占比统计
  backup/           增量备份流水线、自动清理与到期二次瘦身
  restore/          三端统一恢复编排与失败回滚
  move/             目录改名/移动、受保护目录拦截与模糊猜找
  del/              废纸篓移入、撤销恢复与彻底清除
  export/           会话导出为前端渲染 JSON 与安全光栅图片提取
  server/           127.0.0.1 本地 HTTP+SSE 服务、唯一文件安全闸门与 ETag 缓存
  cli/              ech 命令行工具（search/list/segments/read/context/backup/index/mv/resume）
web/                无构建四层原生 ES Module 全端网页（由 tests/web_arch.test.mjs 守卫）
mac/                macOS 极薄 Swift 外壳（App/*.swift）、应用图标（icon/）与签名打包（build.sh）
win/                Windows 极薄托盘外壳（src/main.cpp）与构建脚本（build.ps1）
skill/ech/          随应用内嵌与分发的单一 ech skill 来源
testdata/golden/    瘦身、解析与共享索引黄金回归夹具
tests/              前端架构守卫与纯逻辑单测
docs/               README 图示、开发说明与契约文档
```

> 隐私说明：为保证无损恢复与完整检索，备份、Git 提交摘要与本机索引均保留原始明文（不做密钥打码）；请勿将备份目录设在公开或多人共享位置。

## 编译与测试

- Go 全量单测、架构守卫与 Windows amd64 交叉编译：
  ```bash
  CGO_ENABLED=0 go test -count=1 ./...
  ```
- 前端语法检查、四层零循环守卫、深浅色令牌对称与纯逻辑单测：
  ```bash
  node --test tests/web_arch.test.mjs tests/overview_test.mjs
  ```
- 编译 macOS 应用（产物在 `mac/dist/回响.app`，零 CGO）：
  ```bash
  zsh mac/build.sh
  zsh mac/build.sh install   # 安装到 /Applications/回响.app 并打开
  ```
- 编译 Windows 产物（产物在 `win/dist/echo.exe` 与 `Echo.exe`）：
  ```powershell
  pwsh win/build.ps1
  ```

## 发版流程

1. 确定版本号，更新 `mac/build.sh` 与 `win/build.ps1` 中的 `VERSION`（以及 `BUILD`）。
2. 在 `CHANGELOG.md` 顶部补充对应版本更新记录。
3. 运行全量 Go 与前端测试，并执行 `zsh mac/build.sh install` 真机验收。
4. 提交至 `main`，打 tag `app-v<版本>` 并推送远端，上传签名安装包至 GitHub Releases。
