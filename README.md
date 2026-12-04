<p align="center"><img src="docs/images/icon.png" width="128" alt="回响图标"></p>

<h1 align="center">回响 Echo</h1>

<p align="center">你和 AI 聊过的，回响都记得。</p>

<p align="center">把 Claude Code、Codex 的会话自动存下来，你能翻能搜，AI 也能自己查。<br>开源免费的 Mac 应用，数据只存在你自己的电脑和 iCloud 里。</p>

<p align="center"><a href="#安装">安装</a> · <a href="README.en.md">English</a></p>

用 Claude Code、Codex 干活，最值钱的常常是会话里的过程：当时为什么这么定、试过哪些路、最后怎么解决的。可 Claude Code 默认 30 天就清理会话，会话散在各个文件夹里，换台电脑也看不到。新开一个会话，AI 也不记得上次做到哪。

回响在后台把这些会话存下来，让你和 AI 都能接着用：

- **自动备份**：Claude Code、Codex 和多台电脑的会话自动备份到一处，不会再被 30 天清理掉，备份比原会话小 80%
- **按版本回看**：长会话按版本分好段，点一下就回到当时
- **全局搜索**：输入关键词，几毫秒找到当时的原话
- **总览**：每天的 Token、费用、AI 时长和提交，一眼看清
- **ech**：AI 能自己查以前的会话，接着上次的进度做，写周报也只要一句话
- **目录管理**：给文件夹改名或挪位置，会话跟着过去，`/resume` 照样能找到

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/session-dark.png"><img src="docs/images/session-light.png" width="100%" alt="会话「回响 1.0」：左边要点栏按版本、回顾、压缩分段，悬停浮出回顾全文；标题栏下写当前所在的版本"></picture></p>

## 自动备份

回响在后台运行，默认每小时备份一次 Claude Code 和 Codex 的会话。Claude Code 清理掉的会话，回响里还在。

- 对话全文永久保留。工具调用的细节默认 30 天后换成占位，图片和思考过程默认不备份，这些都能在设置里改。本机 7.6 GB 的会话，备份只占 1.1 GB
- 密钥和令牌在写入备份前打码
- 原会话 30 天没动过、并且确认备份完整后，移到废纸篓，`~/.claude`、`~/.codex` 不会越攒越大
- 菜单栏图标显示备份状态，点开可以立即备份、打开最近的会话

### 多台电脑

- 备份默认放在你自己的 iCloud 云盘，每台电脑一个文件夹。几台电脑的会话在回响里一起看、一起搜
- 另一台电脑上的会话，或本机已经清理掉的会话，右键「同步到本机」就能接着聊
- 这台电脑上没做完的会话，右键「交给另一台电脑…」，那台电脑下次备份时自动接手。同步和交接目前只支持 Claude Code 的会话

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/storage-dark.png"><img src="docs/images/storage-light.png" width="49%" alt="设置里的存储页：备份共 1.1 GB，按对话消息、工具调用、工具结果、思考过程、系统记录分开统计，各自设保留期限"></picture> <img src="docs/images/finder.svg" width="49%" alt="访达里的 iCloud 云盘 › 回响备份：每台电脑一个文件夹，里面按应用分 claude、codex"></p>

## 按版本回看

一个项目的会话常常有几千轮，中间还压缩过好几次。回响按版本把它分成段，复盘、交接时从头看一遍就清楚。

- 按 git 提交里的版本号、手动压缩和 Claude 的回顾分段，点左边的要点就跳过去，悬停能看全文
- 标题栏下面一行写着你正在读的版本
- 右边「我的消息」按天列出你发过的每一条，点一下就定位过去
- 思考过程和工具调用默认收成一行，要看再点开

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/timeline-dark.png"><img src="docs/images/timeline-light.png" width="100%" alt="会话停在 0.3.0 浏览窗口改版：左边要点栏按版本列出，中间是那一版的对话，右边「我的消息」按天列出你发过的每一条"></picture></p>

## 全局搜索

记得聊过，却想不起在哪个会话？按 ⌥⌘F 搜一下。

- 搜索范围包括会话名、你说的话、回顾、阶段总结和 AI 的回复，会话名命中的排在最前
- 结果按会话分组，点一条就停在那句话上，关键词会标亮
- 索引存在本机，备份完自动更新，几千个会话也是几毫秒出结果

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.png"><img src="docs/images/search-light.png" width="100%" alt="左栏搜索「重复入账」，订单服务和数据看板的 4 个会话按会话列出命中处，正文里标亮"></picture></p>

## 总览

每天用了多少 Token、花了多少钱、AI 干了多久、做了哪些提交和版本，在总览里一眼看清。

- 顶部卡片是本周的 Token、消息数、AI 时长和提交数，并和上周对比
- 日历标出哪几天最忙，点一天就展开当天的会话
- 每次提交和版本都挂在对应的会话上，另一台电脑上的提交也算在内，本机没拉取也没关系
- 删掉的会话，统计仍然保留
- 切到「备份」，可以看到备份了多少会话、节省了多少空间，以及每天的备份记录

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/overview-dark.png"><img src="docs/images/overview-light.png" width="100%" alt="总览：每天的 Token、费用、消息数、AI 时长和提交，日历和每天的会话"></picture></p>

## ech：让 AI 自己查以前的会话

装好回响，Claude Code 和 Codex 就能用上命令行工具 `ech` 和配套的 skill。AI 用它查回响里各台电脑的会话、提交和版本，输出是整理过的纯文本，比直接读原会话快得多，也省 Token。

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/ech-arch-dark.svg"><img src="docs/images/ech-arch-light.svg" width="100%" alt="ech 的架构：Claude Code、Codex 用 ech 命令和配套的 skill，只读查询回响备份里各台电脑的会话、提交和版本"></picture></p>

**接着上次的进度做**：新开一个会话，说一句「接着上次那个做」，AI 会自己查到上次做到哪，不用你再讲一遍背景。

<p align="center"><img src="docs/images/how-ech.svg" width="100%" alt="你说接着上次那个做，AI 用 ech 在回响里查到上次的回顾，接着往下做"></p>

**分支到新聊天**：在会话的任意一条回复上分支出一个新聊天，用于聊到一半换个方向，或换个新会话接着聊。新聊天只读到这条回复为止，原会话不受影响。见[使用教程](docs/branch-to-new-chat.md)。

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/branch/2-copied-dark.png"><img src="docs/images/branch/2-copied-light.png" width="100%" alt="点了回复下面的分支按钮，这一行显示已复制和命令 /ech context 7c41e2a9 1，粘贴到新会话发送就从这里接着聊"></picture></p>

**查以前的决定和办法**：问「当时为什么这么定」，AI 会找到当时那段对话。又碰到以前遇到过的问题，AI 会先查你当时试过哪些办法、结果怎么样，再给建议。

<p align="center"><img src="docs/images/how-tried.svg" width="100%" alt="订单服务又出现重复入账，AI 用 ech find 查到两次排查的会话，对照 git 记录发现当时说好的唯一索引一直没加，接着补上"></p>

**写周报**：说一句「写一下上周的周报」，AI 用 `ech list --detail` 拿到一周里各台电脑、各个 AI 的会话、提交、版本和每段做了什么，按项目整理出来。

<p align="center"><img src="docs/images/how-weekly.svg" width="100%" alt="在 Claude Code 里说写一下上周的周报，AI 用 ech list 拿到两台电脑上 Claude Code、Codex 一周的会话、提交和版本，按项目写成周报"></p>

全部命令见 [ech 命令](#ech-命令)。

## 目录管理

Claude Code 按文件夹找会话，文件夹改名或挪走以后，`/resume` 就找不到以前的会话了。在回响里改名、移动，会话会跟着过去。

- 在左栏目录上右键就能改名、移动，也可以把会话直接拖进别的文件夹
- 在访达或 NAS 上改过名的文件夹，左栏会标「已不存在」。右键选「找到新位置…」，回响按名字找到新文件夹，一步接上
- Codex 的会话也能移动。AI 整理目录时用 `ech mv`，会把会话和 Claude 的记忆一起带走
- 会话可以改名、删除，删掉的会话进废纸篓，随时能放回

<p align="center"><img src="docs/images/folders.png" width="100%" alt="「旧官网」在访达里改了名，左栏标出已不存在；右键「找到新位置…」匹配到「官网改版」，确认后把 2 个会话移过去"></p>

## 安装

在终端里运行这一行：

```bash
curl -fsSL https://raw.githubusercontent.com/cyanext/Echo/main/install.sh | zsh
```

它会下载最新版，装到「应用程序」并打开。也可以到 [Releases](https://github.com/cyanext/Echo/releases) 下载 `Echo-<版本>.dmg`，打开后把「回响」拖进「应用程序」。用浏览器下载的，第一次打开会提示「无法验证开发者」，到「系统设置 › 隐私与安全性」底部点「仍要打开」就行。

需要 Apple 芯片的 Mac、macOS 14 或更新版本。第一次打开时，按引导选好备份位置、要备份的应用和清理规则。macOS 询问能否访问文件夹时，点「允许」。

## ech 命令

| 命令 | 做什么 |
|---|---|
| `ech find <关键词>` | 在全部会话里搜关键词，按会话列出命中的地方，每处附一个引用（`会话#段号`）。可以用 `--app`、`--since`、`--until`、`--project` 过滤，加 `--tools` 连工具调用一起搜 |
| `ech segs <会话>` | 列出一个会话的全部分段：起止时间、提交的版本、每段做了什么 |
| `ech read <会话>#<段号>` | 读一段对话原文。`#L1200-1500` 按行读，加 `--tools` 带上工具输出 |
| `ech context <会话>` | 接上一个会话：给出最近的回顾、阶段总结和之后的全部对话 |
| `ech context <会话> <轮次>` | 分支到新聊天：只读到第几次提问的回复为止，回响对话页每条回复下面的「分支到新聊天」复制的就是它 |
| `ech list --since 7d` | 按时间列出会话、我的消息、Token、提交和版本，各台电脑的提交都算在内。加 `--detail` 带上每个会话这几天各段做了什么。日期也能写成 `2026-11-16`、`11-16` |
| `ech resume <会话>` | 给出会话的恢复命令，贴到终端或其他能运行命令的应用里，打开原会话接着聊 |
| `ech mv <旧路径> <新路径>` | 给文件夹改名或移动，本机的会话和 Claude 记忆跟着过去。加 `--dry-run` 先预览 |
| `ech backup` / `ech index` | 立即备份并更新索引 / 只更新索引和总览数据 |
| `ech schema [命令]` | 列出各命令的参数（JSON），给 AI 看 |
| `ech install-skill` | 重新安装配套的 skill |
| `ech help` | 列出全部命令和用法，只输入 `ech` 也一样 |

一页最多 8000 字，用 `--page` 翻页，加 `--json` 给脚本用。配套的 skill 装在 `~/.claude/skills/ech`，本机装了 Codex 时也会装到 `~/.codex/skills/ech`。

## 数据安全

- 回响只读取 `~/.claude`、`~/.codex` 里的会话，不改动内容。只有你改名、删除、移动、同步、交接会话，或开启了自动清理时，才会动会话文件。删除和同步时替换掉的旧会话一律进废纸篓。
- 备份只写到你选的文件夹。除了 iCloud，不会传到任何地方。
- 备份时读取本机 git 仓库的提交记录，仓库本身不改。提交说明里的密钥会打码，远端地址不记。
- 只有两处联网，都只发一个请求，不带任何本机信息：每周下载一次公开的模型价格表，每天检查一次新版本。检查新版本可以在设置里关掉。

## 从源码编译

需要 Xcode 命令行工具和 zstd（`brew install zstd`）：

```bash
zsh app/build.sh install
```

没有签名证书时用临时签名。开发说明见 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 许可

[MIT](LICENSE)
