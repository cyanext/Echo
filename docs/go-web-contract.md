# 回响（Echo）Go 核心 + 全端原生 Web 架构与接口契约

本文档为回响架构（纯 Go 零 CGO 核心 + 无构建原生 ES Module 全端 Web + 多端薄外壳）的单一事实源，供 Go 核心、全端 Web 与多端薄外壳开发时严格对齐。

---

## 一、仓库目录分工（严格无重叠）

| 路径 | 职责 | 约束 |
|---|---|---|
| `go.mod` / `go.sum` | Go 模块定义（`module github.com/cyanext/echo`） | 仅允许纯 Go 零 CGO 依赖：`modernc.org/sqlite`、`github.com/klauspost/compress/zstd` |
| `assets.go` | `go:embed web skill` 静态资源嵌入 | 支持 `ECHO_WEB=<目录>` 环境变量热读取磁盘网页 |
| `cmd/echo/` | 统一单二进制入口 `echo`（软链 `ech` 走 CLI） | `CGO_ENABLED=0 go build ./cmd/echo` 跨 macOS / Windows / Linux 零依赖编译 |
| `internal/` | 纯 Go 核心分层包（见下表） | 零循环依赖，由 `internal/arch_test.go` 守卫 |
| `web/` | 无构建原生 ES Module 全端网页 | 四层单向依赖 + 零循环 + 唯一外壳门面 `web/shell.js`，由 `tests/web_arch.test.mjs` 守卫 |
| `mac/` | macOS 极薄 Swift 外壳与图标 | 菜单栏常驻 + 开窗显 Dock + WKWebView + 原生目录选择/访达定位 + 登录自启 + 配置迁移 + 本地代码签名 |
| `win/` | Windows 极薄托盘外壳 | 单实例互斥 + Job Object 存活绑定 + 一次性票据握手打开本机界面 |
| `testdata/golden/` | 黄金回归夹具 | 瘦身、解析与共享索引逐行回归断言 |
| `tests/` | 前端架构与纯逻辑单测 | 零外部依赖 `node --test` 执行 |

---

## 二、Go `internal/` 分层架构（零循环依赖）

```
第 0 层（纯底层，仅标准库 / zstd）
├── internal/osutil       跨平台文件锁（含非阻塞 TryLock）、受保护原子写、跨卷废纸篓带回滚替换、路径规范化、防穿越校验
├── internal/config       config.json（带 schemaVersion）、默认备份路径、电脑名校验（禁 . / ..）
└── internal/jsonl        无 64KB 截断的 2MB 流式 JSONL / .zst 读取、EachCompleteLine 完整行消费与签名原语

第 1 层（格式与协议，零业务状态）
├── internal/sqlite       纯 Go modernc.org/sqlite 封装（URI busy_timeout + WAL + 0700/0600 + ImmediateTx + VacuumInto）
├── internal/provider     统一 Provider 接口 + Caps 能力位 + Session/Turn/Meta 公共值对象（严禁反向依赖具体实现）
├── internal/slim         通用保序 JSON AST 瘦身引擎 + 占位符（通过 Rewriter 接口解耦，公共层零供应商硬编码）
├── internal/claude       Claude Code 扫描、解析、瘦身、改名、恢复、活跃检测与记忆迁移
├── internal/codex        Codex 扫描、解析、日期段纯数字校验与防逃逸恢复、SQLite 同步与安全清理
└── internal/antigravity  Antigravity 扫描、解析、step_type=132 工具大载荷瘦身 + zstd 压缩/恢复（保留明文无损恢复）

第 2 层（存储与索引）
├── internal/index        本机 索引.sqlite（schema=11：含 files_sid 索引、branch_links 预计算表、50 文件分批提交与增量 cache upsert）
├── internal/sharedindex  跨应用共享 cyanext/会话索引.sqlite（meta.root 保持未展开标准路径、SQL 过滤下推、短事务原子推进、过滤 items://、auto_vacuum=INCREMENTAL）
├── internal/gitlog       本地 Git 提交采集与备份（不含 commits[].f 死字段、裁剪已删除仓库）
├── internal/stats        总览聚合（含 Claude subagents 指纹）、已删除统计与本机遗忘 tombstone、每周 LiteLLM 价格同步
└── internal/storage      按需扫描原文件占用、备份占用与按内容类型分段条（供「设置 → 存储」调用，不进总览热路径）

第 3 层（业务用例）
├── internal/backup       协调扫描、完整行增量追加、瘦身压缩、备份记录轮转、自动清理与到期清理（统一流水线文件锁）
├── internal/restore      统一恢复编排（校验 sessionId 防 .. / /、失败自动从废纸篓回滚）
├── internal/move         文件夹改名/移动（大小写不敏感与 Windows 系统目录保护）、EchoDirMove.guess 模糊定位
├── internal/del          移入废纸篓、撤销恢复、彻底删除（含 Antigravity .db.zst 联删与 .Trash 前缀校验）
└── internal/export       会话导出为前端渲染 JSON（单次序列化、图片 MIME 限光栅白名单）

第 4 层（入口层，互不依赖）
├── internal/server       127.0.0.1 本地 HTTP + SSE 服务（回环 Host 白名单、按端口 Cookie 与一次性票据、唯一文件安全闸门、强 ETag/304、singleflight 代际缓存）
└── internal/cli          ech 命令行（search/list/segments/read/context/backup/index/mv/resume/install-skill/schema/serve，严禁导入 server）
```

**已拍板的产品功能裁剪（Go 核心与全端 Web 均直接按此落地）**：
- **移除**：全链路密钥打码（`internal/secrets` 已删除，明文落盘以保证无损恢复与检索，并同步更新公开文档提醒不要放共享网盘）、Claude 专属「接力（EchoHandoff）」、WorkBuddy 假卡片与特判、`commits[].f` 死字段、图标三档动态切换（固定为菜单栏常驻 + 开窗显示 Dock）、总览「备份」子页（直接合并进「设置 → 存储」）、代码与文档里的内部公司路径硬编码。
- **保留**：`EchoDirMove.guess` 自动猜改名后的文件夹。

---

## 三、本地 HTTP + SSE 接口契约

- 监听地址：默认 `127.0.0.1:<随机端口>`（开发可传 `--addr 127.0.0.1:18920`）。
- 鉴权：启动生成 32 字节随机 hex `token`。
  - 浏览器/外壳打开首页时通过同源 `HttpOnly; SameSite=Strict` Cookie 或请求头 `X-Echo-Token` 鉴权；所有写接口（`POST`/`PUT`/`DELETE`）必须校验 `X-Echo-Token` 且拒绝跨站 `Origin`。
  - `/api/media`、`/api/file-img` 必须返回 `X-Content-Type-Options: nosniff` 和 `Content-Security-Policy: default-src 'none'; sandbox`，且仅允许光栅图片（`png/jpeg/gif/webp/bmp/heic`）。
- 错误格式：`{"error": "中文可读错误说明", "code": "BAD_REQUEST|NOT_FOUND|CONFLICT|INTERNAL"}`

| 方法与路径 | 说明 | 核心返回 / 请求体 |
|---|---|---|
| `GET /api/bootstrap` | 首屏初始化 | `{token, version, computer, needsOnboard, running, progress:{phase,done,total,label}, sources:[{id,name,detected,count,enabled}], config, backupDir, backupDirLabel, statsSummary:{sessions,computers}}` |
| `GET /api/sessions` | 会话列表（含预计算恢复态与失联目录标记） | `?computer=&app=&from=&until=` → `[{id,sessionId,app,computer,title,cwd,dir,start,end,turns,path,resume,local,canRestore,hasLocalResume,canRename,dirMissing}]` |
| `GET /api/session` | 单个会话完整渲染数据 | `?path=<相对或标准路径>` → `{path, meta, turns:[...], totalTurns, hasMore, parent, branches, cwd, local, canRestore, hasLocalResume}` |
| `GET /api/search` | 全文检索（联合主库与共享索引按时间归并，已过滤 `items://`） | `?q=&app=&computer=&from=&until=&limit=200` → `{groups:[{sessionPath,sessionId,title,app,computer,cwd,hits:[{line,role,ts,snippet}]}], total, capped, updated}` |
| `GET /api/overview` | 总览统计（不含备份体积、不含 `commits[].f`） | `?week=` → `{weeks, daily, models, projects, commits, sessions, deleted, prices, updated}` |
| `GET /api/storage` | 设置→存储按需汇总（合并原「总览-备份」） | `{origin:{totalBytes,byApp:[{app,name,bytes,sessions,cleanableBytes,cleanableCount}]}, backup:{totalBytes,byApp:[...],byComputer:[...],dir}, cleanDays, autoClean}` |
| `GET /api/settings` | 读取设置 | `{schemaVersion, backupDir, backupDirLabel, sources:{claude,codex,antigravity}, launchAtLogin, autoClean, cleanDays, theme, computerName}` |
| `PUT /api/settings` | 更新设置 | 同上部分字段 → 返回最新设置 |
| `POST /api/onboard/finish` | 完成新手引导并触发首轮备份 | `{sources, backupDir, launchAtLogin, autoClean, cleanDays}` → `{ok:true}` |
| `POST /api/backup` | 触发一次立即备份与建索引 | `{}` → `{started:true}` |
| `POST /api/clean` | 预览或执行清理 | `{dryRun:bool}` → `{files,bytes,errors}` |
| `POST /api/session/rename` | 修改会话标题 | `{path, title}` → `{ok:true}` |
| `POST /api/session/restore` | 恢复会话到本机 | `{path, overwrite:bool}` → `{ok:true, command}` |
| `POST /api/session/delete` | 移入废纸篓 / 彻底删除 | `{paths:[], keepStats:bool, purge:bool}` → `{deleted, errors}` |
| `GET /api/trash` | 最近删除记录 | `{items:[{id,title,app,computer,deletedAt,path}]}` |
| `POST /api/trash/restore` | 撤销删除 | `{id}` → `{ok:true}` |
| `POST /api/trash/purge` | 彻底清除废纸篓项 | `{id}` → `{ok:true}` |
| `POST /api/stats/forget` | 遗忘某条已删除统计（仅写本机 tombstone） | `{id}` → `{ok:true}` |
| `POST /api/dir/move` | 文件夹改名或移动 | `{from, to, moveFolder:bool}` → `{moved, errors}` |
| `POST /api/dir/guess` | 查找丢失/改名后的文件夹 | `{path}` → `{candidates:[{path,name,score}]}` |
| `POST /api/open-file` | 打开或定位本机文件（危险类型强制访达定位） | `{path, cwd, reveal:bool}` → `{ok:true, revealed:bool, notice?}` |
| `GET /api/events` | SSE 实时事件流 | 事件：`progress`、`backup_done`、`sessions_changed`、`overview_changed` |

---

## 四、全端 Web 架构与视觉规范

- **色彩与令牌**：统一在 `web/css/tokens.css` 维护中性底色、灰阶、字阶、圆角、阴影、毛玻璃与深浅色语义结构，品牌主色采用回响青绿（浅色 `--primary: #007a7a`、`--accent-text: #007374`；深色高对比实色按钮与文字全部 ≥ 4.5:1 AA 达标），并通过单测锁定深色属性块与媒体查询块 100% 对称。
- **模块化四层架构（无打包、零循环，由 `tests/web_arch.test.mjs` 守卫）**：
  - **L1 基础层**：`bus.js`、`shell.js`（唯一外壳桥接门面）、`net.js`、`ui.js`、`icons.js`
  - **L2 纯逻辑与数据层**：`state.js`、`fileicons.js`、`refs.js`、`diff.js`、`markdown.js`、`steps.js`、`overview_calc.js`
  - **L3 视图模块**：`onboard.js`（纯白零边框两步引导 + 首次进度页）、`sidebar.js`、`search.js`、`chat.js`（增量追加 + 内存搜索防卡顿）、`overview.js`（无备份分页）、`settings.js`（含合并后的「存储与备份」）、`dialogs.js`
  - **L4 装配入口**：`main.js`
- **交互与无障碍底线**：全站 `:focus-visible`、交互控件一律 `<button>`/`<a>`、输入框 ≥16px 防 iOS 放大、触控热区 ≥44px、安全区适配、所有 hover 功能提供点击入口、严格 CSP 禁外链图片。
