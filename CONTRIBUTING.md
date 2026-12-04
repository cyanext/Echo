# 回响开发说明

给改回响代码的人看：目录、各文件管什么、怎么编译测试、怎么发版。用法见 [README](README.md)，更新记录见 [CHANGELOG.md](CHANGELOG.md)。

```text
文档/         需求文档和设计稿，是另一个私有仓库（cyanext/Echo-docs），本仓库不收：需求文档/版本需求/（一类事一篇，开工时叫「待定-<主题>」，发版时改成「v<号>-<主题>」）、需求文档/设计规范/、需求文档/归档/（立项方案）、设计/（一个主题一个文件夹，每个文件夹一份说明）
app/          Mac 应用：App/ 源码（Echo*.swift，见下）、skill/ech/ 跟着应用发的 ech skill（打包时写上版本号）、Web/ 对话页面和总览页面（overview.*，单价表 prices.json，两页共用的 base.*、缺省插画 blank-*.svg）、icon/ 应用图标（改图标跑 make_icon.py）、tests/、tools/、build.sh
docs/         使用教程；images/ 放 README 和教程的图标、截图（截图用编的演示会话）
scripts/      仓库级脚本：ech-arch.py 生成 README 的 ech 架构图，改了跑一下
样例/         真实会话，整个不进 git
```

自动备份默认每小时一次（设置里能改成每 6 小时、每天），打开窗口、电脑唤醒后也会补一次。备份默认放在「iCloud 云盘/回响备份/<电脑名>/」（没有 iCloud 云盘时放「文稿/回响备份」，系统语言不是中文时文件夹叫「Echo Backup」），设置里能改。

`app/App/` 各文件。不带界面的（只引入 Foundation：备份、瘦身、清理、列表、整理、索引、统计、存储、改名删除移动、同步、交接、设置项、备份任务、命令行）不引用界面的文件，界面的东西（剪贴板、窗口、主题）放在界面那边：

| 文件 | 管什么 |
|---|---|
| `EchoApp.swift` | 入口、主菜单、窗口、全局状态（EchoState：备份调度、会话列表、总览、改名删除移动合集） |
| `EchoPrefs.swift` | 设置项（EchoPrefs）：回响和 ech 读写同一份，测试程序用单独的一份 |
| `EchoBackupJob.swift` | 一次备份（EchoBackupJob）：接手交接副本、备份、清理到期内容、自动清理、写备份日志；回响和 ech backup 共用 |
| `EchoSources.swift` | 来源（Claude Code、Codex）：各来源不一样的地方（原会话位置、要备份的文件、恢复命令、能不能写会话文件）都在这里；备份里按应用分的文件夹 |
| `EchoBackup.swift` | 增量备份：Claude 从 `~/.claude/projects`，Codex 从 `~/.codex` 的 sessions、archived_sessions（解压后按日期放）；备份日志；备份、清理备份、交出前的单个会话备份共用一把锁（`EchoBackupLock`：回响和 ech 之间是文件锁 `备份.lock`） |
| `EchoPrices.swift` | 模型单价：内置 `Web/prices.json`，每周从 LiteLLM 公开价格表拉一次覆盖 |
| `EchoSlim.swift` | 按行读文件（`.zst` 边读边解压，静态链接 Homebrew 的 libzstd，模块定义在 `tools/zstd/`）；写备份的规则（Claude、Codex 各一套）：去掉图片、请求记录，按保留期限换成占位，密钥打码 |
| `EchoClean.swift` | 清理备份：按保留期限重写到期的备份文件，旧文件进废纸篓；清理记录（本机）记每个文件最早到期，没到的跳过 |
| `EchoGitLog.swift` | 提交记录进备份：备份后只读地读本机仓库最近半年的提交，写进 `回响备份/<电脑名>/git/<仓库第一次提交的前 12 位>.json`；整理总览时读各台电脑的记录 |
| `EchoStorage.swift` | 设置「存储」页的数：备份各类占用、各应用消息数，Claude、Codex 会话数和占用 |
| `EchoOnboarding.swift` | 首次设置（第一次打开时的四步引导） |
| `EchoLibrary.swift` | 扫备份出会话列表、目录树，路径和时间的公共函数；左栏日期筛选的值（EchoDateFilter）、菜单栏的文字（EchoMenuText） |
| `EchoExport.swift` | 会话整理成 `EchoTranscript`（索引、ech、对话页都用它），给网页时转成 JSON |
| `EchoRename.swift` | 改名 |
| `EchoCollections.swift` | 合集 |
| `EchoDelete.swift` | 删除、自动清理不活跃的会话（Claude、Codex）、关闭 Claude 的自动清理；删除的放回原处，最近删除的记录 |
| `EchoBranch.swift` | 从这里分支：分支提示词、`ech context <会话> <轮次>` 的内容、分支关系（之后再查原会话，那一轮之后的不出现） |
| `EchoMove.swift` | 移动（含移动记录；Codex 的只改 Codex 数据库里的文件夹，EchoCodexMove）、目录改名和移动（EchoDirMove，左栏和 ech mv 共用）、恢复命令 |
| `EchoStats.swift` | 总览的数：每天的消息、时长、Token（Claude、Codex；Claude 的备份只在末尾接了新行时只读新接的行），Git 提交归到哪个会话（EchoStats.owner，总览和 ech 共用）；备份页的汇总 |
| `EchoIndex.swift` | ech 的本机索引（`~/Library/Application Support/回响/索引.sqlite`）：会话分段（压缩点、版本提交、跨天），全文索引，会话里做的提交（提交号、说明、在哪个文件夹）；备份完增量更新 |
| `EchoSearch.swift` | 左栏搜索：搜索框、在全部会话里按关键词找（EchoIndex.search，和 ech find 共用），结果按会话分组；分组、标关键词的规则在 `EchoIndex.swift` 的 EchoSearchText |
| `EchoCLI.swift` | 命令行工具 `ech`（同一个程序用 `ech` 这个名字调用时走这里）和它的安装（`~/.local/bin/ech`、skill） |
| `EchoBrowser.swift` | 浏览窗口：状态、整体布局、右栏切换、底部备份状态 |
| `EchoBrowserSidebar.swift` | 浏览窗口的左栏：合集、多级目录和会话、搜索结果 |
| `EchoBrowserActions.swift` | 浏览窗口的操作和右键菜单：改名、删除、移动、目录改名和移动、同步到本机、交给另一台电脑、合集 |
| `EchoBrowserDrag.swift` | 浏览窗口的拖动：会话拖到目录上移动 |
| `EchoWeb.swift` | 右栏网页：对话、总览，`echo://app/` 取文件和数据 |
| `EchoTheme.swift` | 颜色、左栏的行、按钮等原生公共部件，自绘图标 |
| `EchoSettings.swift` | 设置窗口：通用、存储两页，各块也给首次设置用 |
| `EchoUpdate.swift` | 检查更新：读 GitHub 最新的发版，下载安装包，核对签名后替换并重新打开 |
| `EchoRelease.swift` | 发版列表的规则：标签换成版本号、比新旧、挑这次升到哪一版（不能跳过的版本） |

## ech 命令

回响带的命令行工具，哪家 AI 都能用，装在 `~/.local/bin/ech`（指向应用里的程序）；配套的 skill 装在 `~/.claude/skills/ech`，本机有 Codex 时也装到 `~/.codex/skills/ech`。首次设置完成时自动装，设置「通用」里能重装；回响升级后启动时 skill 跟着更新。用法 `ech help`，参数 `ech schema [命令]`：

命令和参数只写在 `EchoCLI.swift` 的 `commands` 一处，`ech help`、`ech schema`、认哪些不带值的参数都从它生成；给用户看的命令表在 README「ech」一节，改命令时这两处一起看。几条命令共用的写法：

- 分段（`ech segs`、`ech list --detail`、`ech find`）：同一个输出函数，一行引用、起止行、时间、版本，下一行这一段做了什么。
- 版本：从索引里会话做的提交算，说明开头并列的都算，模块名归并，只写了号码的前面写上项目名。
- 提交：本机仓库现读，加上各台电脑备份时写的提交记录（`回响备份/<电脑名>/git/`，`EchoGitLog`）按提交号合并；归到哪个会话在生成总览数据时算好，`ech list` 和总览用同一份。
- `--project`：比对会话文件夹的路径和项目的写法，`find`、`list` 同一个比法。

输出纯文本，一页最多 8000 字，`--page` 翻页，`--json` 给脚本用（时间都写成北京时间）。终端里设了别的时区（`TZ`）时 ech 不跟它走，按系统时区分天，和回响算的一样。读的都是备份：本机的会话在上次备份之后又有新内容时，find、list、segs、read、context 在末尾提醒一句（`EchoBackup.pending`，只比原会话的大小和修改时间）。开发时测：编出程序后 `ln -s <程序> <临时目录>/ech`，用这个替身调用。

## 开发

- 编译：`zsh app/build.sh`，输出 `app/dist/回响.app`；有「Echo Local Signing」证书时用它签名，没有时临时签名。`zsh app/build.sh install` 装到 `/Applications` 并重新打开（macOS 27 的菜单栏整理工具只认这里的应用）；`install`、`release` 签完按证书指纹核对，不是固定证书就停下，临时签名也要装时加 `ECHO_ADHOC=1`。系统框架的模块缓存放在 `app/.build/`（不进 git），第一次编译约 45 秒，之后约 15 秒。
- 测试自动更新：`ECHO_TEST_VERSION=<号> zsh app/build.sh release` 打一个别的版本号的安装包，写一份和 GitHub 发版列表同格式的 json（数组，每项 `tag_name`、`body`、`assets[].browser_download_url` 指向本地 zip；`body` 里的 `<!-- echo-migrate-floor: N -->` 决定要不要先停在前一版），用 `open -n --env ECHO_UPDATE_URL=file://<json> <旧版回响.app>` 打开旧版。
- 测试：`zsh app/tests/run.sh`，约 20 秒，只编不带界面的文件（界面里能单独测的规则放在不带界面的文件里：EchoRelease、EchoMenuText、EchoSearchText、EchoDateFilter）：规则（`test --rules`，按组跑，每组写项数和用时，断言没过写第几行）、要点栏（node）、瘦身和消息显示对照预期文件（`tests/expected/`，规则只在 Swift 里写；改了瘦身或显示规则用 `ECHO_UPDATE=1` 重新生成，提交前看一遍预期文件的改动）；各段跑完再汇总哪几段没过。只跑几组：`ECHO_ONLY="ech list 写操作的保护" zsh app/tests/run.sh`（组名见 `test.swift` 的 `groups`）。测试程序用自己的设置（`com.cyanext.echo.tests`，每次清空）和自己的缓存目录（`ECHO_TEST_DIR`），不碰回响的。改了 `app/App/`、`Web/app.js` 必跑。看总览在真实备份上整理得对不对、要多久：测试程序带 `--overview <备份目录> <输出.json>`。
- 验收全量备份：编出测试程序后运行 `test --backup <临时目录>`，跑两遍，看大小、文件数和耗时。
- 测试程序的其他手动用法：`--backup-codex <目录>` 把本机 Codex 会话全量备份到临时目录（跑两遍）；`--cat <文件>` 按行读出（`.zst` 解压），和 `zstd -dc` 比对；`--prices <LiteLLM 价格表>` 看解析留下哪些模型；`--slim <会话> <输出>` 按默认期限瘦身一个文件看用时；`--clean-estimate <电脑备份目录>` 估算按默认期限能释放多少；`--autodelete-preview <电脑备份目录> <天数>` 列出会被自动删除的会话（只列不删）；离屏截界面用 `zsh app/tests/shot.sh <settings-general|settings-storage|onboarding-0…3|browser> <输出.png> [dark] [等几秒]`（和界面一起编测试程序，不弹窗口、不装应用，图标要设 `ECHO_WEB=app/Web`；`browser` 读 `ECHO_SHOT_ROOT` 这个备份目录，`ECHO_SHOT_TRASH=1` 时左栏换成最近删除，`ECHO_SHOT_MENU=computer|app` 时展开那个筛选菜单）。
- 编译要先装 zstd：`brew install zstd`（静态链接进应用，装好的回响不依赖 Homebrew）。

## 升级时的转换

规矩按 dev skill「应用代码」（`~/.claude/skills/dev/references/应用代码.md`）。本项目的转换写在 `EchoMigrate.swift`，新版第一次打开时做，做到第几步记进设置。

- 每一步写明加在哪一版（`added`）、哪一版之后可以删（`removeAfter`）。`build.sh` 的 `VERSION` 到了 `removeAfter`，跑测试时会提醒「到期了」。
- 怎么知道能删：
  - 自己的几台电脑看得到：每行备份日志带着回响的版本（`ver`）和转换做到第几步（`step`），`tail -n1 "<备份位置>"/*/备份日志.jsonl` 看各台最后一次备份，`step` 都到了这一步就能删。
  - 别人的电脑看不到：回响不往外发任何本机信息（CLAUDE.md「数据安全」），没法知道谁还停在旧版。GitHub 每个发版的下载次数（自动更新也算）能粗看还有多少人在用，`gh api repos/cyanext/Echo/releases` 取 `assets[].download_count`。
  - 自动更新会先经过不能跳过的版本（EchoUpdate）：删过转换的发版，说明末尾写着这一版删掉了第几步以前的转换（`build.sh release` 按 `removedUpTo` 生成，没写的当 0）。本机转换做到第 m 步，就先升到还带着第 m+1 步的最新那一版、打开时做完转换、等启动时那次备份跑完，再自动接着升到最新（平时点了更新也先等正在跑的备份跑完再换程序包）。不能跳过的只有「删掉转换之前的最后一版」，平时没有删转换就直接升到最新，一次删一批就多一个中间版。所以从带着这个逻辑的第一版（0.17.0）起，靠自动更新升上来的电脑不会跳过转换，到期就能删；会跳过的只剩 0.17.0 以前的版本、手动装 DMG 或一行命令装的。
  - 给跳过的留一道门槛：把 `EchoMigrate.removedUpTo` 改成删掉的最大编号、`bridge` 改成还带着这些步的最后一版。备份过、转换却没做到这一步的电脑打开时提示先装 `bridge` 打开一次，数据不会被弄乱；新装的直接当作做过了。编号不重用，那一版的更新说明也写上这句。
- 几台电脑共用、先不转的：备份位置那一级的合集.json、别的电脑的文件夹。
- 本机的派生数据（索引和存在索引库里的列表、总览、存储页缓存，清理记录、追加记录）重建的办法：升 `schemaVersion`，清理记录换文件名。
- 备份内容要按新规则重写一遍时（比如打码规则变了），升 `EchoPrefs.cleanRulesVersion`，下一次清理把这台的备份全部过一遍。

## 版本和发版

版本号、需求怎么拆、什么时候给号、CHANGELOG 和更新说明，按 dev skill（`~/.claude/skills/dev/SKILL.md`）。发版后各台电脑上的回响会提示更新。本项目特有的：

- 开发时分支工作区按主题起名（`.worktrees/<主题>`），`build.sh` 的 `VERSION` 保持上一个已发布的号，需求叫「待定-<主题>」。
- 发版步骤：
  1. 给号，`build.sh` 改 `VERSION`、`BUILD` 加一；这次发的需求改名「v<号>-<主题>」，页头写「已发布」和日期（需求在 `文档/` 里，单独提交、推送）。
  2. `CHANGELOG.md` 最上面写一节 `## v<号>（日期）`，这次发的每篇需求一条；修已发版本的小问题写现象、原因、改法。
  3. 跑测试，`zsh app/build.sh install` 装到本机。
  4. 合进 main，打 tag `app-v<号>`，删掉分支工作区，推远端（`git push origin main --tags`）。
  5. `zsh app/build.sh release` 打包 `app/dist/Echo-<号>.zip` 和 `Echo-<号>.dmg`（必须用「Echo Local Signing」签名，装了旧版的电脑只装签名一致的包；zip 给自动更新和一行命令安装用，dmg 给浏览器下载的人用），建 GitHub 发版：`gh release create app-v<号> app/dist/Echo-<号>.zip app/dist/Echo-<号>.dmg --title "回响 v<号>" --notes-file app/dist/Echo-<号>.md`（`release` 从 CHANGELOG 取这一版那一节，删过转换时末尾带上这一版删掉了第几步以前的转换，自动更新按它找不能跳过的版本，不要手改这一行）。

## 待做

按主题排，不编号；开工时写「待定-<主题>」需求。

