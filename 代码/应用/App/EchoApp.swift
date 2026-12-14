// 回响：程序坞应用（照伙伴云NAS应用 v0.5.0 起的做法），关掉窗口在后台照常运行，默认每小时自动备份一次会话；菜单栏也有图标（EchoMenuBar.swift）。
// 入口、备份状态、主菜单。浏览窗口见 EchoBrowser.swift，设置见 EchoSettings.swift。
import AppKit
import Combine
import ServiceManagement
import SwiftUI

// MARK: - 状态

@MainActor
final class EchoState: ObservableObject {
    static let shared = EchoState()

    /// 首次启动准备阶段（驱动 EchoLaunchProgressView 的进度条与步骤文字）
    enum LaunchStage: Equatable {
        case idle
        case scanning
        case backingUp(done: Int, total: Int)
        case indexing
        case buildingOverview
        case ready
    }

    @Published var running = false
    @Published var launchStage: LaunchStage = .idle
    /// 下好了更新、等这次备份跑完就退出换程序包：不再开始新的备份
    var updating = false

    var launchProgress: Double {
        switch launchStage {
        case .idle: return 0.04
        case .scanning: return 0.12
        case .backingUp(let d, let t):
            guard t > 0 else { return 0.18 }
            return 0.14 + 0.60 * Double(min(d, t)) / Double(t)
        case .indexing: return 0.82
        case .buildingOverview: return 0.94
        case .ready: return 1.0
        }
    }

    var launchTitle: String {
        switch launchStage {
        case .idle, .scanning: return "正在扫描本机 AI 会话"
        case .backingUp: return "正在备份与精简会话"
        case .indexing: return "正在建立检索索引"
        case .buildingOverview: return "正在整理会话与数据总览"
        case .ready: return "准备完成"
        }
    }

    var launchDetail: String {
        switch launchStage {
        case .idle, .scanning: return "检测 Claude Code、Codex 与 Antigravity 记录"
        case .backingUp(let d, let t):
            return t > 0 ? "已处理 \(d) / \(t) 个文件 · 以后增量备份仅需一两秒" : "准备写入备份目录…"
        case .indexing: return "建立全文与分支检索索引"
        case .buildingOverview: return "汇总近期会话列表与用量趋势"
        case .ready: return "即将进入回响"
        }
    }
    @Published var done = 0
    @Published var total = 0
    @Published var lastSuccess: Date?
    /// 整个备份没跑起来的原因（备份目录写不进去等）
    @Published var error: String?
    @Published var failures: [String] = []
    @Published var cleanupDays: Int?
    @Published var sessions: [EchoSession] = []
    @Published var scanning = false
    /// 备份拷完了，正在更新索引
    @Published var indexing = false
    /// 只在 iCloud 云端、列表、索引、总览这次没读的文件（见 EchoCloud），下载完补进来
    @Published var waitList: [String] = []
    @Published var waitIndex: [String] = []
    @Published var waitStats: [String] = []
    var cloudWaiting: Set<String> { Set(waitList + waitIndex + waitStats) }
    private var cloudTimer: Timer?
    private var refreshing = false
    @Published var recent: [EchoTrashed] = EchoRecentDeleted.load()   // 最近删除（还在废纸篓里的），浏览窗口左栏点「最近删除」后显示
    @Published var showTrash = 0                                       // 点了菜单里的「最近删除」：浏览窗口左栏换成最近删除列表
    @Published var restored: [String: String] = [:]                    // 恢复了的：废纸篓里那份的路径 → 放回的路径，浏览窗口开着那份时跟过去
    @Published var lastTrash: (id: UUID, items: [EchoTrashed])?        // 刚删的一批：底部提示条带「撤销」，⌘Z 也能撤销
    /// 总览的数据（EchoStats 整理好的 JSON），会话列表变了重新整理
    @Published var overview: Data?
    /// 总览里点了某个会话：浏览窗口打开它
    @Published var openSessionID: String?
    /// 菜单栏点了「全局搜索…」：浏览窗口的搜索框获得焦点（每点一次加 1）
    @Published var focusSearch = 0
    /// 同时给了时间（毫秒）：打开后跳到那个时间的位置（总览里点了版本或提交）
    var openAt: Double?
    var openVer: String?          // 总览点的版本号：对话页先按它找要点，找不到再按 openAt 的时间
    private var buildingOverview = false
    private var overviewAgain = false
    /// 上次跑备份的时间（成功失败都算），打开窗口时 5 分钟内跑过就不再跑
    var lastBackupRun: Date?

    private var timer: Timer?

    func start(initialLaunch: Bool = false) {
        EchoPrefs.pinBackupRoot()
        if let warn = EchoMigrate.runPending() { error = warn }
        overview = EchoStats.loadLast()   // 先显示上次整理好的总览，后台再刷新
        EchoPrices.refreshIfDue()
        lastSuccess = EchoPrefs.lastSuccess
        cleanupDays = EchoBackup.cleanupDays()
        if initialLaunch {
            launchStage = .scanning
            if EchoPrefs.enabledSources.isEmpty {
                reloadSessions(forInitialLaunch: true)
            } else {
                backupNow(isInitial: true)
            }
        } else {
            backupIfNeeded()
        }
        // 每小时看一次：到了设置的间隔就备份；选「每天」时电脑每天第一次开机或唤醒后备份，不用固定时间点
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            Task { @MainActor in EchoState.shared.backupIfNeeded() }
        }
        // ech backup 在终端里备份过：切回回响时重读上次备份的时间（只读两个备份记录文件）
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                let s = EchoState.shared
                if !s.running { s.lastSuccess = EchoPrefs.lastSuccess }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))   // 刚唤醒时 iCloud 和网络还没就绪
                EchoState.shared.backupIfNeeded()
            }
        }
    }

    func backupIfNeeded() {
        guard !EchoPrefs.enabledSources.isEmpty else { return }
        if let d = lastSuccess {
            let h = EchoPrefs.backupHours
            if h >= 24 ? Calendar.current.isDateInToday(d) : Date().timeIntervalSince(d) < Double(h) * 3600 - 60 { return }
        }
        backupNow()
    }

    func backupNow(isInitial: Bool = false) {
        guard !running, !updating else { return }
        running = true
        lastBackupRun = Date()
        error = nil
        done = 0
        total = 0
        if isInitial { launchStage = .scanning }
        cleanupDays = EchoBackup.cleanupDays()
        Task.detached(priority: .utility) {
            var last = Date.distantPast
            let job = EchoBackupJob.run { done, total in
                guard done == 0 || done == total || Date().timeIntervalSince(last) > 0.2 else { return }
                last = Date()
                Task { @MainActor in
                    let s = EchoState.shared
                    s.done = done; s.total = total
                    if isInitial { s.launchStage = .backingUp(done: done, total: total) }
                }
            }
            let r = job.result
            // 备份完更新 ech 的索引（只处理变了的备份文件），扫出的列表直接给左栏用，不再扫一遍
            var fresh: (EchoScanResult, [String])?
            if case .success = r {
                await MainActor.run {
                    EchoState.shared.indexing = true
                    if isInitial { EchoState.shared.launchStage = .indexing }
                }
                fresh = EchoState.scanAndIndex(EchoPrefs.backupRoot)
            }
            let settled = fresh
            await MainActor.run {
                let s = EchoState.shared
                s.running = false
                s.indexing = false
                switch r {
                case .success(let res):
                    s.failures = res.failures.map(\.path)
                    s.lastSuccess = EchoPrefs.lastSuccess
                    NSLog("回响备份：共 %d 个文件，写入 %d，跳过 %d，失败 %d，%.1f 秒", res.total, res.copied, res.skipped, res.failures.count, res.seconds)
                    for f in res.failures { NSLog("回响备份失败：%@：%@", f.path, f.message) }
                case .failure(let e):
                    s.error = e.localizedDescription
                }
                if let settled {
                    if isInitial { s.launchStage = .buildingOverview }
                    s.apply(settled.0, waitIndex: settled.1, markLaunchReady: isInitial)
                    // Git 仓库提交扫描拆到后台低优先级异步执行，不阻塞首次进入主界面
                    let dirs = EchoGitLog.dirs(settled.0.sessions)
                    Task.detached(priority: .background) {
                        EchoGitLog.write(dirs)
                        await MainActor.run { EchoState.shared.rebuildOverview() }
                    }
                } else {
                    s.reloadSessions(forInitialLaunch: isInitial)
                }
            }
        }
    }

    /// 扫列表、更新索引，在后台线程调用。只在 iCloud 云端的文件先跳过
    nonisolated static func scanAndIndex(_ root: URL) -> (EchoScanResult, [String]) {
        let scan = EchoLibrary.scan(backupRoot: root, skipCloud: true)
        var waitIndex: [String] = []
        do { waitIndex = try EchoIndex.update(scan).waiting } catch { NSLog("回响：更新索引失败：%@", error.localizedDescription) }
        return (scan, waitIndex)
    }

    /// 用扫好的列表刷新左栏，再整理总览
    private func apply(_ scan: EchoScanResult, waitIndex: [String]? = nil, markLaunchReady: Bool = false) {
        sessions = scan.sessions
        waitList = scan.waiting
        if let waitIndex { self.waitIndex = waitIndex }
        watchCloud()
        rebuildOverview(markLaunchReady: markLaunchReady)
    }

    /// 有文件在等 iCloud 下载时，每 15 秒看一眼；有下完的就重扫列表、更新索引和总览（读过的有缓存，只读新到的）
    private func watchCloud() {
        if cloudWaiting.isEmpty { cloudTimer?.invalidate(); cloudTimer = nil; return }
        guard cloudTimer == nil else { return }
        cloudTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            Task { @MainActor in EchoState.shared.checkCloud() }
        }
    }

    private func checkCloud() {
        guard !running, !refreshing, !scanning else { return }
        let paths = cloudWaiting, root = EchoPrefs.backupRoot
        refreshing = true
        Task.detached(priority: .utility) {
            let fresh = paths.contains { !EchoCloud.isPlaceholder($0) } ? EchoState.scanAndIndex(root) : nil
            await MainActor.run {
                let s = EchoState.shared
                s.refreshing = false
                if let fresh { s.apply(fresh.0, waitIndex: fresh.1) }
            }
        }
    }


    func reloadSessions(skipIndex: Bool = false, forInitialLaunch: Bool = false) {
        guard !scanning else { return }
        scanning = true
        let root = EchoPrefs.backupRoot
        Task.detached(priority: .userInitiated) {
            let scan = EchoLibrary.scan(backupRoot: root, skipCloud: true)
            await MainActor.run {
                EchoState.shared.scanning = false
                if forInitialLaunch { EchoState.shared.launchStage = .buildingOverview }
                EchoState.shared.apply(scan, markLaunchReady: forInitialLaunch)
                EchoState.shared.recent = EchoRecentDeleted.load()   // 废纸篓清倒了的去掉
                if !EchoState.shared.running { EchoState.shared.lastSuccess = EchoPrefs.lastSuccess }
            }
            if !skipIndex {
                // 列表先出来，索引随后跟上：删掉的会话不再被 ech 搜到，改了名、移了文件夹的按新的写（文件没变时只是查一遍大小和时间）
                do { try EchoIndex.update(scan) } catch { NSLog("回响：更新索引失败：%@", error.localizedDescription) }
            }
        }
    }

    /// 后台整理总览；正在整理时又来一次，整理完再跑一遍
    func rebuildOverview(markLaunchReady: Bool = false) {
        guard !buildingOverview else { overviewAgain = true; return }
        buildingOverview = true
        let list = sessions, root = EchoPrefs.backupRoot
        Task.detached(priority: .utility) {
            let (data, waiting) = EchoStats.build(list, deleted: EchoDeleted.loadAll(root), skipCloud: true)
            await MainActor.run {
                let s = EchoState.shared
                s.overview = data
                s.waitStats = waiting
                s.watchCloud()
                s.buildingOverview = false
                if markLaunchReady || s.launchStage == .buildingOverview { s.launchStage = .ready }
                if s.overviewAgain { s.overviewAgain = false; s.rebuildOverview() }
            }
        }
    }

    // MARK: 改名、移动

    /// 写回原会话后立刻增量备份，列表里马上看到新名字
    func rename(_ s: EchoSession, to title: String) throws {
        guard s.app.writesSessionFile else { throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "Codex 会话请在 Codex 中改名"]) }
        guard let u = EchoRename.originalURL(for: s) else {
            throw CocoaError(.fileWriteNoPermission, userInfo: [NSLocalizedDescriptionKey: "此会话在 \(s.computer) 上，请在该电脑上改名"])
        }
        try EchoRename.appendTitle(to: u, sessionId: s.sessionId, title: title)
        lastSuccess = nil
        backupNow()
    }

    /// 删会话：原会话在就和备份一起移到废纸篓，不在（清理了、在另一台电脑上）就只移备份。
    /// keepStats：先把按天的数记进「已删除统计」，总览照算（记不下来就不删）；不保留时连统计一起删。一个个删，出错的跳过，最后报第一个错
    /// purge：移完再从废纸篓里删掉（删除确认框里点了「彻底删除」），不进最近删除、不能撤销
    func delete(_ list: [EchoSession], keepStats: Bool = true, purge: Bool = false) throws {
        if keepStats { try EchoDeleted.add(list.map { try EchoDeleted.make($0) }, EchoPrefs.computerDir) }
        else { EchoDeleted.forget(Set(list.map { $0.computer + "/" + $0.sessionId }), EchoPrefs.backupRoot) }
        var firstError: Error?, done: [EchoTrashed] = [], codexRemoved: [String] = []
        for s in list {
            do {
                let paths = EchoDelete.paths(for: s)
                let undo = try EchoDelete.trash(paths)
                done.append(EchoTrashed(s, undo: undo))
                if s.app == .codex, paths.original != nil { codexRemoved.append(s.sessionId) }
            } catch { firstError = firstError ?? error }
        }
        if !codexRemoved.isEmpty { _ = try? EchoCodexMove.removeThreads(codexRemoved) }
        if purge {
            for t in done { do { try EchoDelete.purge(t.undo) } catch { firstError = firstError ?? error } }
        } else if !done.isEmpty {
            EchoRecentDeleted.add(done)
            recent = EchoRecentDeleted.load()
            lastTrash = (UUID(), done)
        }
        reloadSessions()
        if let e = firstError { throw e }
    }

    /// 恢复（「最近删除」右键、删完提示条的「撤销」）：放回原处、补回备份记录，「已删除统计」里去掉（会话回来了，照常统计）。
    /// 废纸篓里已一项不剩的从最近删除里去掉；放回一部分的留着，能再试
    func restore(_ list: [EchoTrashed]) throws {
        if let l = lastTrash, l.items.contains(where: { t in list.contains { $0.id == t.id } }) { lastTrash = nil }
        var firstError: Error?
        for t in list {
            do {
                try EchoDelete.undo(t.undo)
                if let v = t.view, let m = t.undo.moves.first(where: { $0.to == v }) { restored[v] = m.from }
            } catch { firstError = firstError ?? error }
        }
        EchoDeleted.forget(Set(list.map { $0.computer + "/" + $0.sid }), EchoPrefs.backupRoot)
        EchoRecentDeleted.remove(Set(list.filter { !$0.alive }.map(\.id)))
        recent = EchoRecentDeleted.load()
        reloadSessions()
        if let e = firstError { throw e }
    }

    /// 恢复，出错弹窗说明（最近删除列表、对话页的「恢复」、删完的「撤销」都走这里）
    func restoreUI(_ list: [EchoTrashed]) {
        do { try restore(list) } catch {
            let a = NSAlert()
            a.messageText = "没有全部恢复"
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    /// 对话页里「在废纸篓里，只能查看」的「恢复」「彻底删除」：path 是废纸篓里那份
    func restoreViewed(_ path: String) {
        if let t = recent.first(where: { $0.view == path }) { restoreUI([t]) }
    }
    func purgeViewed(_ path: String) {
        if let t = recent.first(where: { $0.view == path }) { purgeUI([t]) }
    }

    /// 彻底删除（最近删除右键、「全部删除」、对话页的按钮）：先确认，再从废纸篓里删掉，最近删除里去掉；总览的已删除统计不动
    func purgeUI(_ list: [EchoTrashed]) {
        guard !list.isEmpty else { return }
        let a = NSAlert()
        a.messageText = list.count == 1 ? "彻底删除「\(EchoSession.displayTitle(list[0].meta.title, id: list[0].sid))」？" : "彻底删除 \(list.count) 个会话？"
        a.informativeText = "会话文件和回响的备份从废纸篓里删掉，无法恢复。"
        let b = a.addButton(withTitle: "彻底删除")
        b.hasDestructiveAction = true
        a.addButton(withTitle: "取消")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        var firstError: Error?
        for t in list {
            do { try EchoDelete.purge(t.undo) } catch { firstError = firstError ?? error }
        }
        if let l = lastTrash, l.items.contains(where: { t in list.contains { $0.id == t.id } }) { lastTrash = nil }
        EchoRecentDeleted.remove(Set(list.filter { !$0.alive }.map(\.id)))
        recent = EchoRecentDeleted.load()
        if let e = firstError {
            let w = NSAlert()
            w.messageText = "没有全部删掉"
            w.informativeText = e.localizedDescription
            w.runModal()
        }
    }

    /// 总览里点了已删除会话的「删除统计」：先确认（网页里的 confirm 在 WKWebView 弹不出来，由这里弹）
    func forgetStats(_ id: String) {
        let a = NSAlert()
        a.messageText = "删除此会话的统计数据？"
        a.informativeText = "删除后，总览将不再计入该会话的消息数、Token 和时长。此操作无法撤销。"
        a.addButton(withTitle: "删除")
        a.addButton(withTitle: "取消")
        a.buttons[0].hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        EchoDeleted.forget([id], EchoPrefs.backupRoot)
        rebuildOverview()
    }

    /// 挪到 dir：一个个挪，出错的跳过。挪成的记进移动记录。返回挪成的和第一个错
    func move(_ list: [EchoSession], to dir: String) -> (done: [EchoSession], error: Error?) {
        let r = EchoMove.moveSessions(list, to: dir)
        reloadSessions()
        return r
    }

    /// 超过 3 天没成功备份
    var staleDays: Int? {
        guard let d = lastSuccess else { return nil }
        let n = Calendar.current.dateComponents([.day], from: d, to: Date()).day ?? 0
        return n > 3 ? n : nil
    }

    var needsAttention: Bool { error != nil || !failures.isEmpty || staleDays != nil || cleanupDays != nil }
}

// MARK: - 窗口

@MainActor
enum EchoWindows {
    private static var browser: NSWindow?
    private static var settings: NSWindow?

    static func showBrowser() {
        if browser == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = "回响"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: EchoBrowserView().environmentObject(EchoState.shared))
            w.setContentSize(NSSize(width: 1280, height: 820))
            w.center()
            w.setFrameAutosaveName("EchoBrowser")
            browser = w
        }
        // 浏览读的是备份：打开窗口时顺手增量备份一次，今天的会话也能看到（只写变过的文件，一两秒）
        let s = EchoState.shared
        // 正在首次/增量备份时不再并发扫盘和抢索引锁；已有备份且不在备份中时先快速显示列表
        let needBackup = !s.running && (s.lastBackupRun == nil || Date().timeIntervalSince(s.lastBackupRun!) >= 300)
        if s.sessions.isEmpty && !s.running { s.reloadSessions(skipIndex: needBackup) }
        if needBackup { s.backupNow() }
        else if !s.running && !s.sessions.isEmpty { s.reloadSessions() }
        EchoMenuBar.shared.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        browser?.makeKeyAndOrderFront(nil)
    }

    /// 菜单栏「全局搜索…」：打开浏览窗口，等窗口出来再聚焦搜索框
    /// 菜单里的「最近删除」：打开浏览窗口，左栏换成最近删除列表
    static func showRecentDeleted() {
        if let w = browser, w.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
        } else {
            showBrowser()
        }
        EchoState.shared.recent = EchoRecentDeleted.load()   // 废纸篓清倒了的去掉
        EchoState.shared.showTrash += 1
    }

    static func showSearch() {
        if let w = browser, w.isVisible {   // 窗口开着：拿到前面聚焦搜索框，不顺手备份
            NSApp.activate(ignoringOtherApps: true)
            w.makeKeyAndOrderFront(nil)
            EchoState.shared.focusSearch += 1
            return
        }
        showBrowser()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { EchoState.shared.focusSearch += 1 }
    }

    /// page：打开到哪一页（菜单栏的状态行点进来时用）；不给就停在上次那一页
    static func showSettings(_ page: EchoSettingsView.Page? = nil) {
        if let page, let w = settings { w.contentView = NSHostingView(rootView: EchoSettingsView(start: page)) }
        if settings == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 720),
                             styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "回响设置"
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: EchoSettingsView(start: page ?? .general))
            w.center()
            settings = w
        }
        EchoMenuBar.shared.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - 入口

final class EchoAppDelegate: NSObject, NSApplicationDelegate {
    private var badge: AnyCancellable?
    /// 开机自动启动时不弹窗口，在后台备份
    private var quietLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // 只在菜单栏显示时，启动前就设好，程序坞里不闪一下图标
        if EchoPrefs.iconPlace == "menubar" { NSApp.setActivationPolicy(.accessory) }
        let e = NSAppleEventManager.shared().currentAppleEvent
        quietLaunch = e?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        EchoTheme.apply()
        MainActor.assumeIsolated {
            NSApp.mainMenu = Self.mainMenu()
            EchoMenuBar.shared.apply()
            EchoUpdate.shared.start()
            DispatchQueue.global(qos: .utility).async { _ = EchoCLIInstall.inPath }   // 先在后台问好终端的 PATH，打开设置时不卡
            // 升级上来、走过首次设置的：第一次打开新版时设成开机自动启动，之后以设置里的开关为准。新装的在首次设置里选
            if !EchoOnboarding.needed, !UserDefaults.standard.bool(forKey: "loginItemAsked") {
                UserDefaults.standard.set(true, forKey: "loginItemAsked")
                try? SMAppService.mainApp.register()
            }
            // 备份出问题时程序坞图标加「!」
            badge = EchoState.shared.objectWillChange.sink { _ in
                DispatchQueue.main.async { NSApp.dockTile.badgeLabel = EchoState.shared.needsAttention ? "!" : nil }
            }
            // 第一次打开：先走精简首次设置，点「完成并开始备份」后先进入准备进度页，跑完自动打开主界面
            if EchoOnboarding.needed {
                EchoOnboarding.show {
                    EchoOnboarding.finish()
                    EchoOnboarding.showLaunchProgress { EchoWindows.showBrowser() }
                    EchoState.shared.start(initialLaunch: true)
                }
                return
            }
            // 升级到带 ech 的版本后第一次启动：已经走过首次设置的，自动装一次；之后以设置里的为准
            if !UserDefaults.standard.bool(forKey: "cliAsked") {
                UserDefaults.standard.set(true, forKey: "cliAsked")
                if !EchoCLIInstall.installed { try? EchoCLIInstall.install() }
            }
            EchoCLIInstall.refreshIfInstalled()
            let needProgress = !quietLaunch && EchoStats.loadLast() == nil && EchoPrefs.lastSuccess == nil
            if needProgress {
                EchoOnboarding.showLaunchProgress { EchoWindows.showBrowser() }
                EchoState.shared.start(initialLaunch: true)
            } else {
                EchoState.shared.start()
                if !quietLaunch { EchoWindows.showBrowser() }
            }
        }
    }

    /// 关掉窗口后照常在后台运行，按设置的间隔备份
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// 点程序坞图标、再打开一次时弹出浏览窗口
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { if !EchoOnboarding.bringFront() { EchoWindows.showBrowser() } } }
        return true
    }

    @MainActor static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle: "关于回响", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(EchoAction.item("检查更新…", "") { EchoUpdate.shared.check(manual: true) })
        app.addItem(.separator())
        app.addItem(EchoAction.item("设置…", ",") { EchoWindows.showSettings() })
        app.addItem(EchoAction.item("立即备份", "b") { EchoState.shared.backupNow() })
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏回响", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出回响", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        edit.addItem(EchoMenuBar.searchItem())
        let window = NSMenu(title: "窗口")
        window.addItem(EchoAction.item("浏览会话", "0") { EchoWindows.showBrowser() })
        window.addItem(EchoMenuBar.recentSessionsItem())
        window.addItem(EchoAction.item("最近删除", "", enabled: { !EchoState.shared.recent.isEmpty }) { EchoWindows.showRecentDeleted() })
        window.delegate = EchoMenuBar.shared   // 打开前填最近会话
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for m in [app, edit, window] {
            let i = NSMenuItem()
            i.submenu = m
            main.addItem(i)
        }
        NSApp.windowsMenu = window
        return main
    }
}

/// 菜单项直接带一个闭包
final class EchoAction: NSObject, NSMenuItemValidation {
    private static var keep: [EchoAction] = []
    private let run: () -> Void
    /// 能不能点：自动启用的菜单（顶部菜单栏）每次打开前问一次
    var enabled: (@MainActor () -> Bool)?
    private init(_ run: @escaping () -> Void) { self.run = run }
    @objc private func fire() { run() }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { MainActor.assumeIsolated { enabled?() ?? true } }

    @MainActor static func item(_ title: String, _ key: String, enabled: (@MainActor () -> Bool)? = nil, _ run: @escaping @MainActor () -> Void) -> NSMenuItem {
        let a = EchoAction { MainActor.assumeIsolated { run() } }
        a.enabled = enabled
        keep.append(a)
        let i = NSMenuItem(title: title, action: #selector(fire), keyEquivalent: key)
        i.target = a
        return i
    }
}

#if !TEST
@main
enum EchoMain {
    static let delegate = EchoAppDelegate()

    static func main() {
        // 用 ech 这个名字调用：命令行模式，不开窗口
        if EchoCLI.isCLI { exit(EchoCLI.main(Array(CommandLine.arguments.dropFirst()))) }
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
#endif
