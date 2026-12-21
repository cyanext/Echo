<p align="center"><img src="docs/icon.png" width="128" alt="Echo icon"></p>

<h1 align="center">Echo（回响）</h1>

<p align="center">Everything you've talked through with AI, remembered.</p>

<p align="center">Echo keeps your Claude Code, Codex, and Antigravity sessions so you can browse and search them, and your AI can look them up too.<br>A free, open-source desktop app. Your data stays on your own computer and private cloud drive.</p>

<p align="center"><a href="#install">Install</a> · <a href="README.md">中文</a></p>

> The app's interface is currently in Chinese.

The most valuable part of working with Claude Code, Codex, or Antigravity is often the process: why you decided something, what you tried, how it finally got solved. But Claude Code deletes sessions after 30 days by default, sessions are scattered across folders, your other computer can't see them, and a new session doesn't remember where you left off.

Echo keeps these sessions in the background, so both you and your AI can pick them up again:

- **Automatic backup**: Claude Code, Codex, and Antigravity sessions from all your computers, backed up in one place; they survive the 30-day cleanup and take 80% less space
- **Review by version**: long sessions split by version and recap, one click to jump back
- **Global search**: session titles, what you said, AI replies, found in milliseconds
- **Overview**: daily tokens, cost, AI time and commits at a glance
- **ech**: your AI looks up past sessions itself and picks up where you left off; weekly reports take one sentence
- **Folder management**: rename or move a folder and its sessions follow, so `/resume` still finds them

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/session-dark.png"><img src="docs/session-light.png" width="100%" alt="A session: the keypoint rail splits it by version, recap and compaction; hovering a recap shows its full text"></picture></p>

## Automatic backup

Echo runs in the background and backs up your Claude Code, Codex, and Antigravity sessions every hour by default. Sessions Claude Code has cleaned up are still in Echo.

- The conversation text is kept forever. Tool call details become placeholders after 30 days, and images and thinking aren't backed up by default; all of this can be changed in Settings. 7.6 GB of sessions on this Mac take 1.1 GB as a backup
- Backups keep the original plaintext without secret masking so sessions can be restored losslessly; always store backups in a private folder only you can access
- Optional auto cleanup moves untouched original sessions to the Trash once their backup is verified complete, so `~/.claude` and `~/.codex` don't keep growing
- A menu bar icon shows backup status; back up now or open Echo from it

### Multiple Computers

- Backups go to your own iCloud Drive by default, one folder per computer. Sessions from all your computers can be browsed and searched together in Echo
- Sessions from another computer, or ones already cleaned up locally, can be restored to this machine with a right-click and continued (Claude Code, Codex, and Antigravity)

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/storage-dark.png"><img src="docs/storage-light.png" width="49%" alt="Storage settings: 1.1 GB of backups split by conversation, tool calls, tool results, thinking and system records, each with its own retention"></picture> <img src="docs/finder.svg" width="49%" alt="Finder showing iCloud Drive › 回响备份 with one folder per Mac"></p>

## Review by version

A project's session easily runs thousands of turns with several compactions. Read it version by version, and retros and handovers become easy to explain.

- Conversations are split by version numbers in git commits, manual compactions and Claude's recaps; click a keypoint on the left rail to jump there, hover to see the full text
- The header shows the session title, with the version you're reading below it
- The "my messages" panel on the right lists everything you sent, by day
- Thinking and tool calls collapse into one line until you open them

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/timeline-dark.png"><img src="docs/timeline-light.png" width="100%" alt="A session at version 0.3.0: the keypoint rail on the left, the conversation in the middle, your messages by day on the right"></picture></p>

## Global search

You remember discussing it but not which session: press ⌥⌘F and find it.

- Session titles, your messages, recaps, summaries and AI replies are all searchable, with title matches first
- Results are grouped by session; click a hit to land on that exact line, highlighted
- The full-text index is local and updated after each backup, milliseconds even across thousands of sessions

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/search-dark.png"><img src="docs/search-light.png" width="100%" alt="Searching the sidebar for duplicate ledger entries: hits from 4 sessions in two projects, grouped by session and highlighted in the conversation"></picture></p>

## Overview

How many tokens you used each day and what they cost, how long the AI worked, which commits and versions you shipped.

- This week's tokens, messages, AI time and commits, compared with last week
- A calendar shows your busiest days; click a day to expand its sessions
- Git commits and versions are attached to their sessions, including commits from your other Macs, even if you haven't pulled them here
- Stats are kept for deleted sessions
- Settings → Storage shows backup usage by app, computer, and content type, plus on-demand cleanup

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/overview-dark.png"><img src="docs/overview-light.png" width="100%" alt="Overview: tokens, cost, messages, AI time and commits per day, with a calendar and sessions by day"></picture></p>

## ech: your AI looks up past sessions itself

Installing Echo gives Claude Code and Codex the `ech` command and a matching skill. Your AI uses it to look up sessions, commits and versions from all your Macs. The output is tidy plain text, much faster and cheaper in tokens than reading raw session files.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/ech-arch-en-dark.svg"><img src="docs/ech-arch-en-light.svg" width="100%" alt="How ech works: Claude Code and Codex use the ech command and its skill to query, read-only, the sessions, commits and versions from every Mac in Echo's backup"></picture></p>

**Pick up where you left off**: start a new session and say "continue the last one". Your AI finds where you stopped, so you don't have to brief it again.

<p align="center"><img src="docs/how-ech.svg" width="100%" alt="You say continue the last one; the AI uses ech to find the latest recap in Echo and carries on"></p>

**Branch to new chat**: branch a new chat off any reply in a session, to try another direction halfway through or to continue in a fresh session. The new chat reads only up to that reply, and the original session stays as it was. See the [guide](docs/branch-chat.md) (in Chinese).

**Look up past decisions and fixes**: ask "why did we decide this?" and your AI finds that conversation. When a problem comes up again, it first checks what you tried last time and how it went, then advises.

<p align="center"><img src="docs/how-tried.svg" width="100%" alt="A duplicate ledger entry shows up again; the AI runs ech search, reads the two earlier debugging sessions, checks git, finds the promised unique index was never added, and adds it"></p>

**Write a weekly report**: say "write last week's report", and your AI uses `ech list --detail` to get a week of sessions, commits, versions and what each segment did, across your Macs and AI tools, then writes it up by project.

<p align="center"><img src="docs/how-weekly.svg" width="100%" alt="Ask for last week's report; the AI runs ech list for a week of sessions, commits and versions across Macs and AI tools, and writes it up by project"></p>

See [ech commands](#ech-commands) for the full list.

## Folder management

Claude Code finds sessions by folder, so after you rename or move a folder, `/resume` can't find its old sessions. Rename or move it in Echo and the sessions follow.

- Rename or move folders from the sidebar, or drag sessions into another folder
- Folders renamed in Finder or on a NAS are marked missing; "Find new location…" matches the new folder by name and reconnects in one step
- Codex sessions can be moved too; `ech mv` lets your AI bring sessions and Claude memory along when it reorganizes folders
- Rename or delete sessions; deletions go to the Trash and can be put back

<p align="center"><img src="docs/folders.png" width="100%" alt="A folder renamed in Finder is marked missing; Find new location matches the renamed folder and moves its 2 sessions"></p>

## Install

Run in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/cyanext/Echo/main/install.sh | zsh
```

This installs the latest release to `/Applications` and opens it. You can also download `Echo-<version>.dmg` from [Releases](https://github.com/cyanext/Echo/releases), open it and drag Echo to Applications; if macOS says it can't verify the developer on first launch, go to System Settings > Privacy & Security and click "Open Anyway".

Requires an Apple silicon Mac with macOS 14 or later. On first launch, choose the backup location, the apps to back up and the cleanup rules; click "Allow" when macOS asks for folder access.

## ech commands

| Command | What it does |
|---|---|
| `ech search <keywords>` | Search all sessions, grouped by session, each hit with a reference (`session#segment`); filter with `--agent`, `--since`, `--until`, `--project` |
| `ech segments <session>` | All segments of one session: time range, versions committed, what each segment did |
| `ech read <session>#<segment>` | Read the original text of a segment; `#L1200-1500` by line, `--tools` includes tool output |
| `ech context <session>` | Resume a session: latest recap, compaction summary and all turns after it |
| `ech context <session> <turn>` | Branch to new chat: reads only up to that reply; "Branch to new chat" under each reply in Echo copies this |
| `ech list --since 7d` | Sessions, your messages, tokens, commits and versions by date, counting commits from every Mac; add `--detail` for what each segment of a session did in that range. Dates like `2026-11-16` or `11-16` also work |
| `ech resume <session>` | The resume command for a session, to paste into Terminal or any app that runs commands and continue it |
| `ech mv <old path> <new path>` | Rename or move a folder, and local sessions and Claude memory move along; `--dry-run` to preview |
| `ech backup` / `ech index` | Back up now and update the index / update only the index and overview data |
| `ech schema [command]` | Each command's parameters as JSON, for AI agents |
| `ech install-skill` | Reinstall the matching skill |
| `ech help` | All commands and their usage; plain `ech` does the same |

Output is up to 8,000 characters per page, `--page` to page through, `--json` for scripts. The skill is installed to `~/.claude/skills/ech`, and to `~/.codex/skills/ech` when Codex is present.

## Privacy

- Echo only reads sessions in `~/.claude`, `~/.codex`, and `~/.gemini` and never edits their content. Session files change only when you rename, delete, move, or restore a session, or when auto cleanup is on. Deleted sessions, and older copies replaced by a restore, always go to the Trash.
- To support lossless restore and accurate search, backups, git commit summaries, and local indexes keep the original plaintext (**without secret or token masking**). Backups are written only to the folder you choose and are never uploaded anywhere except the private sync folder (such as your own iCloud) you select; **do not place the backup folder in a public or shared location**.
- Backups read local git commit history without changing repositories, and remote URLs are not recorded.
- Only two network requests, neither carrying any local information: a weekly download of a public model price list, and an update check against GitHub Releases (can be turned off in Settings).

## Build from source

Requires Go 1.24+ (pure Go, zero CGO) and Xcode command line tools on macOS:

```bash
zsh mac/build.sh install
```

On Windows, run `pwsh win/build.ps1`. Without a signing certificate, the macOS build is ad-hoc signed. See [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (Chinese) for development notes.

## License

[MIT](LICENSE)
