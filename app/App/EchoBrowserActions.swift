// 浏览窗口的操作和右键菜单：改名、删除、移动、目录改名和移动、同步到本机、交给另一台电脑、合集
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension EchoBrowserView {
    func startRename(_ t: EchoTarget) {
        newTitle = t.title
        renaming = t
    }

    func commitRename() {
        guard let t = renaming else { return }
        renaming = nil
        do {
            switch t {
            case .session(let s): try state.rename(s, to: newTitle)
            case .collection(let c, _):
                guard !newTitle.trimmed.isEmpty else { return }
                try state.saveCollections(state.collections.map { $0.id == c.id ? EchoCollection(id: c.id, title: newTitle.trimmed, members: c.members, created: c.created) : $0 })
            }
        } catch { editError = error.localizedDescription }
    }

    /// 删除确认：原会话在本机的和备份一起移走，不在的（清理了、在另一台电脑上）只移回响的备份。
    /// 统计数据默认留在总览里，勾选「同时删除统计数据」才删（三个按钮看不懂，改成勾选）。
    /// SwiftUI 的 alert 放不了勾选框，用 NSAlert 的勾选框（suppressionButton）
    /// folder：从目录右键删除时是目录名，确认框写清删的是这个目录下的会话、文件夹本身不删。
    /// 确认框里还有「彻底删除」：照样先移到废纸篓，再从废纸篓里删掉，不进最近删除、不能撤销
    func confirmDelete(_ list: [EchoSession], folder: String? = nil) {
        guard !list.isEmpty else { return }
        let local = list.filter { EchoRename.originalURL(for: $0) != nil }.count
        let a = NSAlert()
        if let folder {
            a.messageText = "将「\(folder)」中的 \(list.count) 个会话移到废纸篓？"
        } else {
            a.messageText = list.count > 1 ? "将 \(list.count) 个会话移到废纸篓？" : "将此会话移到废纸篓？"
        }
        a.informativeText = (folder == nil ? "" : "文件夹本身保留。")
            + (local == list.count ? "原会话和备份将移到废纸篓，可从废纸篓恢复。"
            : local == 0 ? "原会话已不在本机，仅移除备份，可从废纸篓恢复。"
            : "其中 \(local) 个原会话在本机，将与备份一起移到废纸篓，其余仅移除备份。可从废纸篓恢复。")
            + "点「彻底删除」直接删掉，无法恢复。"
        // 彻底删除放最上面，回车仍是「移到废纸篓」（不让回车直接删掉）
        let purge = a.addButton(withTitle: "彻底删除")
        purge.hasDestructiveAction = true
        purge.keyEquivalent = ""
        a.addButton(withTitle: "移到废纸篓").keyEquivalent = "\r"
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "同时删除统计数据"
        a.suppressionButton?.state = .off
        let r = a.runModal()
        guard r == .alertFirstButtonReturn || r == .alertSecondButtonReturn else { return }
        let keepStats = a.suppressionButton?.state != .on
        picked = []
        if list.contains(where: { $0.id == sessionID }) { sessionID = nil }
        do { try state.delete(list, keepStats: keepStats, purge: r == .alertFirstButtonReturn) } catch { editError = error.localizedDescription }
    }

    /// 挪会话：先算好新位置，挪完当前打开的会话跟过去；有错只报错（带上挪成了几个），全成了提示恢复命令
    func doMove(_ list: [EchoSession], _ dir: String) {
        let dir = (dir as NSString).standardizingPath
        let newIDs = Dictionary(list.compactMap { s in EchoMove.paths(for: s, to: dir).map { (s.id, $0.newBackup.path) } }, uniquingKeysWith: { a, _ in a })
        let r = state.move(list, to: dir)
        picked = []
        if let cur = sessionID, r.done.contains(where: { $0.id == cur }), let n = newIDs[cur] { sessionID = n }
        if let e = r.error {
            errorTitle = "移动失败"
            editError = (r.done.isEmpty ? "" : "已移动 \(r.done.count) 个，其余未移动。") + e.localizedDescription
            return
        }
        guard !r.done.isEmpty else { return }
        let shown = (dir as NSString).abbreviatingWithTildeInPath
        doneTitle = "已移动"
        if r.done.count == 1, let s = r.done.first {
            moveCmd = EchoResume.command(s.app, cwd: dir, id: s.sessionId)
            moveDone = "已移动到 \(shown)，可复制恢复命令继续会话"
        } else {
            moveDone = "\(r.done.count) 个会话已移动到 \(shown)"
        }
    }

    /// 目录右键：改名、移动到、在访达中显示、复制路径、移到废纸篓。文件夹已不存在的，第一项是「找到新位置…」。
    /// 删除只删会话（本机的原会话和备份一起进废纸篓，其他电脑的只删备份），文件夹本身不动
    @ViewBuilder
    func dirMenu(_ d: EchoDir) -> some View {
        // 用不了的项不显示，不摆一排灰的（看不懂）：没有能移动的会话（都在别的电脑上）就没有「找到新位置…」「移动到」；
        // 文件夹已不存在、归出来的组（Codex 后台任务等）没有「改名…」「在访达中显示」
        let gone = missingDirs.contains(d.path), real = !gone && !EchoPath.isGroup(d.path)
        let movable = !movableUnder(d).isEmpty
        if gone, movable {
            Button("找到新位置…") { findNewPlace(d) }
            Divider()
        }
        if real { Button("改名…") { renameDir(d) } }
        if movable {
            Menu("移动到") {
                ForEach(recentDirs(except: d.all).filter { !$0.hasPrefix(d.path + "/") && $0 != d.path }, id: \.self) { t in
                    Button((t as NSString).abbreviatingWithTildeInPath) { confirmDirMove(d, to: t) }
                }
                Divider()
                Button("选择文件夹…") { pickDirTarget(d) }
            }
        }
        if real { Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: d.path)]) } }
        Button("复制路径") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(d.path, forType: .string) }
        Divider()
        Button("移到废纸篓…") { confirmDelete(d.all, folder: d.name) }
    }

    /// 能移动的：本机的会话（Claude、Codex）；别的电脑上的不动
    func movableUnder(_ d: EchoDir) -> [EchoSession] {
        sessionsUnder(d).filter { $0.computer == EchoPrefs.computerName }
    }

    /// 这个目录和子目录下的全部会话，不管左栏的电脑、应用、日期筛选（改名、移动目录要带上看不到的会话）
    func sessionsUnder(_ d: EchoDir) -> [EchoSession] {
        state.sessions.filter { let p = EchoPath.real($0.projectPath); return p == d.path || p.hasPrefix(d.path + "/") }
    }

    /// 目录改名：改访达里的文件夹名，本机的 Claude Code 会话一起移到新名字下（EchoDirMove，和 ech mv 同一套）
    func renameDir(_ d: EchoDir) {
        let field = NSTextField(string: d.name)
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        let preview = EchoDirMove.plan(from: d.path, to: d.path + "-", sessions: state.sessions, moveFolder: true)
        let a = NSAlert()
        a.messageText = "将「\(d.name)」改名为："
        var info = "访达中的文件夹同步改名。" + EchoDirMove.describe(preview) + "。"
        if d.path.hasPrefix(NSHomeDirectory() + "/伙伴云NAS/") { info += "\n此文件夹在伙伴云 NAS 上，改名会同步给其他成员。" }
        a.informativeText = info
        a.accessoryView = field
        a.addButton(withTitle: "改名")
        a.addButton(withTitle: "取消")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != d.name else { return }
        guard !name.contains("/"), !name.hasPrefix(".") else { errorTitle = "改名失败"; editError = "名称不能包含「/」，也不能以「.」开头"; return }
        let target = ((d.path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
        runDirMove(EchoDirMove.plan(from: d.path, to: target, sessions: state.sessions, moveFolder: true), title: "改名失败")
    }

    /// 执行目录改名或移动（立即做假更新，失败再提示，没失败就不管）：
    /// 先在左栏把要移的会话挂到新位置，再在后台真改；做完按实际情况刷新列表，有错才弹提示（带上移成了几个）
    func runDirMove(_ p: EchoDirMove.Plan, title: String) {
        var dest: [String: String] = [:]
        for (to, list) in p.groups { for s in list { dest[s.id] = to } }
        picked = []
        if let id = sessionID, dest[id] != nil { sessionID = nil }   // 备份文件会跟着挪，会话的 id（备份路径）会变
        pendingDirs.insert(p.to)
        if !dest.isEmpty {
            state.sessions = state.sessions.map { s in
                guard let to = dest[s.id] else { return s }
                var m = s.meta
                m.cwd = to
                return EchoSession(url: s.url, sessionId: s.sessionId, computer: s.computer, size: s.size, meta: m, app: s.app, merged: s.merged)
            }
        }
        Task { @MainActor in
            let r = await Task.detached(priority: .userInitiated) { Result { try EchoDirMove.run(p) } }.value
            pendingDirs.remove(p.to)
            state.reloadSessions()
            switch r {
            case .success(let x):
                if let e = x.error { errorTitle = title; editError = "已移动 \(x.done) 个，其余未移动。" + e.localizedDescription }
                else if !x.memory.conflicts.isEmpty || x.memory.error != nil {
                    errorTitle = "部分记忆未移动"
                    editError = x.memory.conflicts.isEmpty ? (x.memory.error?.localizedDescription ?? "")
                        : "以下记忆文件在新位置已有同名文件，没有移动，请手动处理：\n" + x.memory.conflicts.map { ($0 as NSString).abbreviatingWithTildeInPath }.joined(separator: "\n")
                }
            case .failure(let e):
                errorTitle = title; editError = e.localizedDescription
            }
        }
    }

    func pickDirTarget(_ d: EchoDir) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "移动到此处"
        panel.message = "选择「\(d.name)」的新位置，子文件夹中的会话移到对应的子文件夹"
        var parent = (d.path as NSString).deletingLastPathComponent
        while !parent.isEmpty, parent != "/", !FileManager.default.fileExists(atPath: parent) { parent = (parent as NSString).deletingLastPathComponent }
        panel.directoryURL = URL(fileURLWithPath: parent)
        guard panel.runModal() == .OK, let u = panel.url else { return }
        confirmDirMove(d, to: u.path)
    }

    /// 目录移动：会话挪到「新位置 + 它相对这个目录的子路径」，文件夹本身不动（常见是文件夹在访达里已经改了名、挪了位置）
    func confirmDirMove(_ d: EchoDir, to target: String) {
        let target = EchoPath.real(target)
        guard target != d.path, !target.hasPrefix(d.path + "/") else { return }
        let p = EchoDirMove.plan(from: d.path, to: target, sessions: state.sessions, moveFolder: false)
        let a = NSAlert()
        let any = p.count > 0 || (!p.memories.isEmpty && p.busy == nil)
        a.messageText = "将「\(d.name)」中的 \(p.count) 个会话移动到「\((target as NSString).lastPathComponent)」？"
        a.informativeText = "子文件夹中的会话移到对应的子文件夹，移动后在新位置恢复会话。" + EchoDirMove.describe(p) + "。"
        if any { a.addButton(withTitle: "移动") }
        a.addButton(withTitle: any ? "取消" : "好")
        guard a.runModal() == .alertFirstButtonReturn, any else { return }
        runDirMove(p, title: "移动失败")
    }

    /// 文件夹已不存在：先猜它改成了什么（上一级里名字最像的子文件夹），问一句；猜不到或选「选择其他文件夹…」就打开选择框
    func findNewPlace(_ d: EchoDir) {
        guard let g = EchoDirMove.guess(d.path) else { pickDirTarget(d); return }
        let p = EchoDirMove.plan(from: d.path, to: g.path, sessions: state.sessions, moveFolder: false)
        let a = NSAlert()
        // 文案照这句写：「已为你匹配到最可能的新目录，新位置：xxx，是否移动至新位置？」；移不了的用大白话单独一句
        a.messageText = "已为你匹配到最可能的新目录"
        let other = p.skipped.filter { $0.computer != EchoPrefs.computerName }.count
        let gone = p.skipped.count - other
        var cant: [String] = []
        if other > 0 { cant.append("\(other) 个其他电脑上的会话") }
        if gone > 0 { cant.append("\(gone) 个仅有备份的会话") }
        if !p.missing.isEmpty { cant.append("\(p.missing.count) 个新位置没有对应子目录的会话") }
        let place = "新位置：" + (g.path as NSString).abbreviatingWithTildeInPath
        guard p.count > 0 else {
            // 一个都移不了：不问，直接说
            a.informativeText = place + "\n" + (cant.isEmpty ? "这里没有需要移动的会话。" : "这里的 " + cant.joined(separator: "、") + "无法移动。")
            a.addButton(withTitle: "好")
            a.runModal()
            return
        }
        a.informativeText = place + "\n是否将 \(p.count) 个会话移动至新位置？" + (cant.isEmpty ? "" : "另有 " + cant.joined(separator: "、") + "无法移动。")
        a.addButton(withTitle: "移动")
        a.addButton(withTitle: "选择其他文件夹…")
        a.addButton(withTitle: "取消")
        switch a.runModal() {
        case .alertFirstButtonReturn: runDirMove(p, title: "移动失败")
        case .alertSecondButtonReturn: pickDirTarget(d)
        default: break
        }
    }

    /// 拖到目录上松手后确认一次：拖动容易失手，移动会改 Claude Code 里会话所在的文件夹
    func confirmMove(_ list: [EchoSession], to d: EchoDir) {
        guard !list.isEmpty else { return }
        let a = NSAlert()
        a.messageText = list.count > 1 ? "将 \(list.count) 个会话移动到「\(d.name)」？" : "将此会话移动到「\(d.name)」？"
        a.informativeText = "移动后在该文件夹中恢复会话，会话内容不变。"
        a.addButton(withTitle: "移动")
        a.addButton(withTitle: "取消")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        doMove(list, d.path)
    }

    /// 「移动到」里列的文件夹：本机最近用过的会话目录（regroup 时算好），去掉这几个会话现在所在的，最多 8 个
    func recentDirs(except list: [EchoSession]) -> [String] {
        let skip = Set(list.map(\.projectPath))
        return Array(recentLocalDirs.filter { !skip.contains($0) }.prefix(8))
    }

    /// 同步到本机（EchoRestore）：本机没有就新写一份（先猜本机对应的文件夹，问一句；猜不到或选「选择其他文件夹…」打开选择框）；
    /// 本机有、另一台接着聊了就问一句再替换；已是最新只提示；两边各自聊过（分叉）让用户选，默认保留本机的。做完立刻备份
    /// 比对两边、猜文件夹要读整份会话，备份还在 iCloud 云端时要等下载，在后台做，窗口上盖一层加载提示
    func startSync(_ s: EchoSession) {
        guard syncing == nil else { return }
        if EchoHandoff.mustHandOff(s) {
            errorTitle = "请先在\(s.computer)上交出此会话"
            editError = "此会话还在\(s.computer)上，直接同步过来两台都能接着聊，会聊出分叉。\n在\(s.computer)上右键此会话「交给另一台电脑…」，再回来同步。"
            return
        }
        syncing = EchoCloud.isPlaceholder(s.url.path) ? "正在从 iCloud 下载备份…" : "正在比对本机的会话…"
        Task { @MainActor in
            let r = await Task.detached(priority: .userInitiated) { () -> Result<(URL, EchoRestore.State, String?), Error> in
                Result {
                    let src = EchoRestore.from(s)
                    let st = try EchoRestore.state(s, from: src)
                    return (src, st, st == .missing ? EchoRestore.guessFolder(s.meta.cwd) : nil)
                }
            }.value
            syncing = nil
            switch r {
            case .success(let (src, st, guess)): askSync(s, src, st, guess)
            case .failure(let e):   // 两边有一份读不了：不拿读了一半的去比，这次不同步
                errorTitle = "同步失败"
                editError = "读不了要比对的会话，没有改动任何文件：\(e.localizedDescription)"
            }
        }
    }

    func askSync(_ s: EchoSession, _ src: URL, _ st: EchoRestore.State, _ guess: String?) {
        let whole = src != s.url   // 那台电脑交过来的交接副本，原样
        let note = whole ? "同步的是交接时的完整会话，和原来的一样。"
            : "同步的是回响的备份：对话全文都在，思考过程和到期的工具输出不在，接着聊不受影响。"
        let from = s.computer == EchoPrefs.computerName ? (whole ? "交接副本" : "回响的备份") : s.computer
        switch st {
        case .missing:
            break
        case .upToDate:
            errorTitle = "已是最新"
            editError = "本机的这个会话已包含\(from)里的全部对话，不用同步。"
            return
        case .newer(let local, let added):
            let a = NSAlert()
            a.messageText = "用\(from)上的新版本更新本机的会话？"
            a.informativeText = "\(from)上多了 \(added) 条对话。本机这份会移到废纸篓，能放回。\n" + note
            a.addButton(withTitle: "更新")
            a.addButton(withTitle: "取消")
            if a.runModal() == .alertFirstButtonReturn { doReplace(s, src, local) }
            return
        case .diverged(let local, let mine, let theirs):
            let a = NSAlert()
            a.messageText = "两台电脑上各有新内容"
            a.informativeText = "本机有 \(mine) 条对话\(from)上没有，\(from)上有 \(theirs) 条本机没有，无法自动合并。\n用\(from)的版本替换时，本机这份移到废纸篓，能放回。"
            a.addButton(withTitle: "保留本机的")
            a.addButton(withTitle: "用\(from)的替换")
            a.buttons[1].hasDestructiveAction = true
            if a.runModal() == .alertSecondButtonReturn { doReplace(s, src, local) }
            return
        }
        if let g = guess {
            let a = NSAlert()
            a.messageText = "将此会话同步到本机？"
            a.informativeText = "放到：" + (g as NSString).abbreviatingWithTildeInPath + "\n" + note
            a.addButton(withTitle: "同步")
            a.addButton(withTitle: "选择其他文件夹…")
            a.addButton(withTitle: "取消")
            switch a.runModal() {
            case .alertFirstButtonReturn: doRestore(s, src, g); return
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "同步到此处"
        panel.message = "选择在本机哪个文件夹里接着这个会话。" + note
        guard panel.runModal() == .OK, let u = panel.url else { return }
        doRestore(s, src, u.path)
    }

    func doRestore(_ s: EchoSession, _ src: URL, _ dir: String) {
        runSync(s, dir) { try EchoRestore.restore(s, from: src, to: dir) }
    }

    /// 写回本机在后台做（复制会话文件和同名目录），做完提示
    func runSync(_ s: EchoSession, _ dir: String, _ work: @escaping @Sendable () throws -> Void) {
        syncing = "正在同步到本机…"
        Task { @MainActor in
            let r = await Task.detached(priority: .userInitiated) { Result { try work() } }.value
            syncing = nil
            if case .failure(let e) = r {
                errorTitle = "同步失败"
                editError = e.localizedDescription
                return
            }
            syncDone(s, dir)
        }
    }

    func doReplace(_ s: EchoSession, _ src: URL, _ local: URL) {
        // 本机这份记的文件夹（挪过的按移动记录）：替换后位置不变，恢复命令还用它
        let dir = (try? EchoSessionScan.read(local).cwd).flatMap { $0.isEmpty ? nil : $0 } ?? s.meta.cwd
        let shown = state.sessions.first { $0.sessionId == s.sessionId && $0.computer == EchoPrefs.computerName }?.meta.cwd ?? dir
        runSync(s, shown) { try EchoRestore.replace(s, from: src, local: local) }
    }

    // MARK: 交给另一台电脑

    /// 交给另一台电脑（EchoHandoff）：先在后台查开着没有、git 有没有没提交没推送的，有就拦下列出来；没有再问一句，
    /// 备份一次、原样复制成交接副本、本机这份移到废纸篓
    func startHandoff(_ s: EchoSession) {
        guard syncing == nil, let original = EchoRename.originalURL(for: s) else { return }
        syncing = "正在检查会话和 Git…"
        Task { @MainActor in
            let (busy, problems) = await Task.detached(priority: .userInitiated) { () -> (String?, [String]) in
                if EchoMove.isOpen(s.sessionId) { return ("此会话正在 Claude 中打开，请先退出再交。", []) }
                if EchoRename.isActive(original) { return ("此会话 2 分钟内还有写入，请稍后再交。", []) }
                return (nil, EchoHandoff.gitProblems(s.meta.cwd))
            }.value
            syncing = nil
            if let busy { errorTitle = "暂时不能交出"; editError = busy; return }
            if !problems.isEmpty {
                errorTitle = "还有改动没同步"
                editError = "换电脑前先提交并推送，处理完再交：\n" + problems.prefix(12).joined(separator: "\n")
                    + (problems.count > 12 ? "\n还有 \(problems.count - 12) 处" : "")
                return
            }
            let a = NSAlert()
            a.messageText = "将此会话交给另一台电脑？"
            a.informativeText = "会话原样复制到回响备份的「接力」文件夹，本机这份移到废纸篓（能放回）。\n另一台电脑上的回响下次备份时自动把它接到本机，接着聊就行。"
            a.addButton(withTitle: "交出")
            a.addButton(withTitle: "取消")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            syncing = "正在交给另一台电脑…"
            let r = await Task.detached(priority: .userInitiated) { Result {
                try EchoHandoff.backupOne(original)
                try EchoHandoff.handOff(original: original, sessionId: s.sessionId)
            } }.value
            syncing = nil
            if case .failure(let e) = r { errorTitle = "交出失败"; editError = e.localizedDescription; return }
            handed.insert(s.sessionId)
            state.lastSuccess = nil
            state.backupNow()
            doneTitle = "已交出"
            moveCmd = nil
            moveDone = "另一台电脑上的回响下次备份时自动接到本机（打开回响、或点「立即备份」），在那台接着聊。"
        }
    }

    func syncDone(_ s: EchoSession, _ dir: String) {
        state.lastSuccess = nil
        state.backupNow()
        doneTitle = "已同步到本机"
        moveCmd = EchoResume.command(.claude, cwd: dir, id: s.sessionId)
        moveDone = "已同步到 \((dir as NSString).abbreviatingWithTildeInPath)，可复制恢复命令继续会话"
    }

    func pickFolder(_ list: [EchoSession]) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "移动到此处"
        panel.message = "选择会话的新位置"
        if let p = list.first?.projectPath, FileManager.default.fileExists(atPath: p) { panel.directoryURL = URL(fileURLWithPath: p) }
        guard panel.runModal() == .OK, let u = panel.url else { return }
        doMove(list, u.path)
    }

    func link(_ list: [EchoSession]) {
        do {
            let c = try state.addCollection(list)
            picked = []
            collectionID = c.id
        } catch { editError = error.localizedDescription }
    }

    func unlink(_ c: EchoCollection) {
        do {
            try state.saveCollections(state.collections.filter { $0.id != c.id })
            if collectionID == c.id { collectionID = nil }
        } catch { editError = error.localizedDescription }
    }

    /// 右键菜单：选了几个时连起来看，单个时改名
    @ViewBuilder
    func sessionMenu(_ s: EchoSession) -> some View {
        let group = picked.contains(s.id) && picked.count > 1
            ? state.sessions.filter { picked.contains($0.id) } : []
        if group.count > 1 {
            Button("将 \(group.count) 个会话合并查看") { link(group) }
        }
        // 菜单在每次画行时就会构造，这里只按是不是本机的会话判断，不查文件；点下去时改名、删除、挪各自再查
        let local = s.computer == EchoPrefs.computerName
        let targets = group.count > 1 ? group : [s]
        // Claude 的会话在另一台电脑上、或本机原会话已被清理：「同步到本机」（EchoRestore），本机有同一个会话时比较新旧再决定
        let restorable = group.count < 2 && s.app.writesSessionFile && (!local || EchoRename.originalURL(for: s) == nil)
        if group.count < 2 {
            // 到会话所在的文件夹接着聊：Claude 用 claude --resume，Codex 用 codex resume
            if restorable {
                Button("同步到本机…") { startSync(s) }
            } else {
                Button(local ? "复制恢复命令" : "复制恢复命令（在 \(s.computer) 上）") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(EchoResume.command(s.app, cwd: s.meta.cwd, id: s.sessionId), forType: .string)
                }
                    .disabled(!local || s.meta.cwd.isEmpty)
            }
            // 换电脑接着聊：本机还在的 Claude 会话
            if local, s.app.writesSessionFile, !restorable {
                Button("交给另一台电脑…") { startHandoff(s) }
            }
        }
        // Codex 的会话在 Codex 里改名；能移动（只改 Codex 记录里的文件夹，EchoCodexMove）
        if s.app.writesSessionFile || group.count > 1 {
            Button(local ? "改名…" : "改名…（在 \(s.computer) 上）") { startRename(.session(s)) }
                .disabled(!local || targets.contains { !$0.app.writesSessionFile })
        }
        let movable = targets.allSatisfy { $0.computer == EchoPrefs.computerName }
        Menu(!movable ? "移动到（在 \(s.computer) 上）" : group.count > 1 ? "将 \(group.count) 个会话移动到" : "移动到") {
            ForEach(recentDirs(except: targets), id: \.self) { d in
                Button((d as NSString).abbreviatingWithTildeInPath) { doMove(targets, d) }
            }
            Divider()
            Button("选择文件夹…") { pickFolder(targets) }
        }
        .disabled(!movable)
        // 在访达中选中回响的备份文件：原会话可能已被清理、在别的电脑上，备份一直在
        Button(group.count > 1 ? "在访达中显示 \(group.count) 个备份" : "在访达中显示备份") {
            NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.url))
        }
        Divider()
        if group.count > 1 {
            Button("将 \(group.count) 个会话移到废纸篓…") { confirmDelete(group) }
        } else {
            Button("移到废纸篓…") { confirmDelete([s]) }   // 原会话不在本机时只删回响的备份
        }
        if group.count < 2 {
            Divider()
            Text("按住 ⌘ 点选可多选")
        }
    }
}
