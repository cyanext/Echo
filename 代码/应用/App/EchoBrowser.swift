// 浏览窗口：左栏多级目录树（总览、目录、会话），右栏总览或对话（网页见 EchoWeb.swift）。
// 照设计稿 设计/浏览窗口/：外框照伙伴云NAS应用（左栏灰底、右边白区、青绿强调色），列表不用系统 List。
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EchoBrowserView: View {
    @EnvironmentObject var state: EchoState
    @AppStorage("filterComputer") var computer = ""           // 空表示全部电脑
    @AppStorage("filterApp") var appFilter = ""               // 空表示全部应用（EchoSource 的 rawValue）
    @State var dateFilter = ProcessInfo.processInfo.environment["ECHO_SHOT_DATE"] ?? EchoDateFilter.initial                                // 日期筛选：空是全部时间，「d7」最近 7 天，「m2026-11」某个月；不记住，每次打开窗口是近 30 天，按钮上写着范围，不会以为会话丢了
    @State var months: Set<String> = []                       // 有会话的月份「m2026-11」（月份选择器用），数据变了算一次
    @State var pickMenu: String? = ProcessInfo.processInfo.environment["ECHO_SHOT_MENU"]   // 左栏右上角展开的筛选菜单：computer、app、date（环境变量只给截图用）
    @State var multiApp = false                               // 有几个应用的会话，才显示应用筛选和会话行图标
    @AppStorage("dirState") var dirStateRaw = ""               // 用户点过的目录：一行「路径\t1」展开、「路径\t0」收起
    @State var sessionID: String?
    @State var picked: Set<String> = []                        // ⌘ 点选的会话，用来批量移动或删除
    @State var renaming: EchoTarget?
    @State var newTitle = ""
    @State var editError: String?
    @State var errorTitle = "操作未完成"
    @State var moveDone: String?                               // 挪好后的提示和恢复命令
    @State var moveCmd: String?
    @State var doneTitle = "已移动"                                // 移动、同步到本机完成后提示框的标题
    @State var syncing: String?                                // 同步到本机在后台做时盖住窗口的加载提示
    @State var drag = EchoDragState()                          // 拖动的状态：放在 @State 里不订阅，鼠标移动时左栏的树不重画
    @State var currentID: String?                              // 当前打开的会话；数据变了算一次，不在每行里找
    @State var multiComputer = false                           // 有几台电脑的会话，会话行才写电脑名
    @State var handed: Set<String> = []                        // 本机交给另一台电脑的会话 ID（交接副本还在的），会话行标「已交给另一台」
    @State var openState: [String: Bool] = [:]                 // dirStateRaw 解析好的展开状态
    @State var pendingDirs: Set<String> = []                   // 正在后台改名、移动的新位置：还没真的建好，不算「已不存在」
    @State var missingDirs: Set<String> = []                   // 访达里已经不存在的目录（改了名、挪走了），左栏标「已不存在」，数据变了算一次
    @State var recentLocalDirs: [String] = []                  // 本机最近用过的会话目录（「移动到」用），数据变了算一次
    @State var tree: [EchoDir] = []                            // 按最近用过分好的树，会话列表变了才重新分组，不在每次刷新时算
    @State var showAll: Set<String> = []                       // 点过「再显示」的项目
    @State var showOverview = true                             // 打开窗口默认停在总览
    @State var jumpAt: Double?                                 // 从总览点版本或提交进来：打开后跳到这个时间
    @State var jumpQuery: String?                              // 从搜索结果进来：跳到 jumpAt 那一处，页面里查找这个词
    @State var jumpVer: String?                                // 从总览点版本号进来：先按版本号找要点
    @State var jumpSeq = 0                                     // 同一处再点一次也要跳回去
    @StateObject var search = EchoSearchModel()
    @Environment(\.undoManager) var undoManager
    @State var trashMode = false                                 // 左栏换成「最近删除」列表（菜单里点了最近删除）
    @State var trashPicked: Set<String> = []                    // 最近删除里 ⌘、⇧ 点选的
    @State var trashAnchor: String?                             // ⇧ 连选的起点
    @State var trashTip: UUID?
    @State var logoMenu = EchoMenuAnchor {   // 底栏右下角回响 logo 的菜单
        [EchoAction.item("最近删除", "", enabled: { !EchoState.shared.recent.isEmpty }) { EchoWindows.showRecentDeleted() },
         .separator(),
         EchoAction.item("设置…", "") { EchoWindows.showSettings() },
         EchoAction.item("检查更新…", "") { EchoUpdate.shared.check(manual: true) }]
    }                                  // 底部「已移到废纸篓 撤销」提示条对应的那次删除，过 8 秒收起
    @State var query = ProcessInfo.processInfo.environment["ECHO_SHOT_QUERY"] ?? ""   // 左栏搜索框；有字时目录树换成搜索结果（环境变量只给截图用）
    @FocusState var searchFocus: Bool
    @State var shown: [EchoSession] = []                       // 按电脑、应用筛过的会话，搜索在这些里找；不管日期（默认只看近 30 天，搜索要找全部）
    @State var searchPick: String?                             // 搜索结果里点过的那一处「文件编号:行号」
    @State var searchMore: Set<String> = []                    // 点了「还有 N 处」的会话
    @AppStorage("sidebarWidth") var sideW: Double = 272        // 左栏宽，拖右边缘改，200 到 420（照 NAS 网站）

    var computers: [String] { Array(Set(state.sessions.map(\.computer))).sorted() }
    var apps: [EchoSource] { EchoSource.allCases.filter { a in state.sessions.contains { $0.app == a } } }
    var dirState: [String: Bool] {
        Dictionary(dirStateRaw.split(separator: "\n").compactMap { l -> (String, Bool)? in
            let f = l.split(separator: "\t"); return f.count == 2 ? (String(f[0]), f[1] == "1") : nil
        }, uniquingKeysWith: { _, b in b })
    }
    /// 没选过会话时打开最近的一个，右栏不空着。左栏按日期筛过，搜索不管日期：点了筛选范围外的搜索结果，到全部会话里找；
    /// 「最近删除」里点开的，读废纸篓里的备份
    var session: EchoSession? {
        if let id = sessionID {
            if let s = tree.lazy.flatMap(\.all).first(where: { $0.id == id }) { return s }
            if let s = state.sessions.first(where: { $0.id == id }) { return s }
            if let s = state.recent.lazy.compactMap(\.session).first(where: { $0.id == id }) { return s }
        }
        return tree.lazy.flatMap(\.all).max { ($0.endDate ?? .distantPast) < ($1.endDate ?? .distantPast) }
    }
    var target: EchoTarget? {
        session.map { .session($0) }
    }

    var body: some View {
        layout
        .overlay(alignment: .bottom) { EchoDropTip(drag: drag) }
        .overlay(alignment: .bottom) { trashBar }
        .animation(EchoMotion.show, value: trashTip)
        .onChange(of: state.lastTrash?.id) { _, id in
            trashTip = id
            guard let id, let t = state.lastTrash else { return }
            // ⌘Z（编辑 > 撤销删除）也能撤销，撤销过了或又删了别的就不再管用
            undoManager?.registerUndo(withTarget: state) { s in
                MainActor.assumeIsolated { if s.lastTrash?.id == id { undoTrash() } }
            }
            undoManager?.setActionName(t.items.count > 1 ? "删除 \(t.items.count) 个会话" : "删除会话")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { if trashTip == id { trashTip = nil } }
        }
        .overlay { if let t = syncing { EchoBusy(text: t) } }
        .overlay(alignment: .topLeading) {
            // 筛选菜单：盖在最上层，左栏右上角按钮下面；点外面任何地方收起。出现、收起淡入淡出 0.15 秒（规范「动效」）
            ZStack(alignment: .topLeading) {
                if pickMenu != nil {
                    Color.black.opacity(0.001).onTapGesture { pickMenu = nil }
                    pickMenuView.frame(width: CGFloat(sideW) - 10, alignment: .trailing).padding(.top, 48)
                        .transition(.opacity.combined(with: .offset(y: -4)))
                }
            }
            .animation(EchoMotion.show, value: pickMenu)
        }
        .onChange(of: state.focusSearch) { _, _ in searchFocus = true }
        .onChange(of: state.showTrash) { _, _ in
            query = ""
            pickMenu = nil
            withAnimation(EchoMotion.show) { trashMode = true }
        }
        .onChange(of: state.restored) { _, m in   // 开着的废纸篓里那份恢复了：跟到放回的位置
            if let id = sessionID, let to = m[id] { sessionID = to }
        }
        .onChange(of: state.openSessionID) { _, id in
            guard let id else { return }
            state.openSessionID = nil
            picked = []
            sessionID = id
            jumpAt = state.openAt
            jumpVer = state.openVer
            jumpQuery = nil
            state.openVer = nil
            state.openAt = nil
            showOverview = false
        }
        .alert("改名", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("名字", text: $newTitle)
            Button("取消", role: .cancel) {}
            Button("改名", action: commitRename)
        } message: {
            if case .session(let s) = renaming, let u = EchoRename.originalURL(for: s), EchoRename.isActive(u) {
                Text("会话仍在进行，Claude Code 可能改回原名，建议在会话中用 /rename")
            }
        }
        .alert(doneTitle, isPresented: Binding(get: { moveDone != nil }, set: { if !$0 { moveDone = nil; moveCmd = nil } })) {
            if let c = moveCmd {
                Button("复制恢复命令") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c, forType: .string) }
            }
            Button("好", role: .cancel) {}
        } message: {
            Text(moveDone ?? "")
        }
        .alert(errorTitle, isPresented: Binding(get: { editError != nil }, set: { if !$0 { editError = nil; errorTitle = "操作未完成" } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(editError ?? "")
        }
    }

    /// 左侧目录卡片：纯白底，右侧上下两角收圆角 12，以与总览卡片同档的柔和阴影分割右侧主区
    var sidePane: some View {
        let shape = UnevenRoundedRectangle(bottomTrailingRadius: 12, topTrailingRadius: 12)
        return sidebar
            .frame(width: sideW, alignment: .leading)
            .frame(maxHeight: .infinity)
            .clipShape(shape)
            .background(
                shape
                    .fill(EchoColor.side)
                    .overlay(shape.strokeBorder(EchoColor.sideEdge, lineWidth: 1))
                    .shadow(color: EchoColor.sideShadow, radius: 6, x: 1.5, y: 0)
            )
            .overlay(alignment: .trailing) { EchoResizeHandle(width: $sideW).frame(width: 10) }
    }

    /// 左栏纯白圆角阴影卡片浮在纯白右侧主区之上；修饰链拆成两段，免得编译器推导类型超时
    var layout: some View {
        ZStack(alignment: .leading) {
            ZStack {
                // 总览和对话之间淡入淡出 0.2 秒（规范「动效」）
                if showOverview { EchoOverview().transition(.opacity) }
                else if let t = target { EchoConversation(target: t, at: jumpAt, q: jumpQuery, ver: jumpVer, seq: jumpSeq).transition(.opacity) }
            }
            .animation(EchoMotion.swap, value: showOverview)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 网页顶上一条 10 高的透明拖动带（照伙伴云NAS应用 v0.9.3 的 WindowDragArea）：网页把鼠标吃掉，右边顶上也要能拖窗口、双击放大。
            // 对话标题栏的按钮从 12 开始（上内边距 8 加 4），总览的按钮从 17 开始，10 以内没有可点的东西
            .overlay(alignment: .top) { EchoWindowDrag().frame(height: 10) }
            .padding(.leading, sideW)
            .background(EchoColor.surface)

            sidePane.zIndex(1)
        }
        .background(EchoColor.surface)
        .foregroundStyle(EchoColor.fg)
        .ignoresSafeArea()
        .frame(minWidth: 860, minHeight: 560)
        .onAppear { regroup() }
        .onChange(of: state.sessions) { _, _ in regroup() }
        .onChange(of: computer) { _, _ in regroup() }
        .onChange(of: appFilter) { _, _ in regroup() }
        .onChange(of: dateFilter) { _, _ in regroup() }
        .onChange(of: sessionID) { _, _ in currentID = session?.id }
        .onChange(of: dirStateRaw) { _, _ in openState = dirState }
        .onChange(of: query) { _, q in searchPick = nil; searchMore = []; search.run(q, in: shown) }
    }

    var empty: some View {
        VStack(spacing: 10) {
            if state.scanning || state.running || !state.cloudWaiting.isEmpty {
                ProgressView().controlSize(.small)
                if !state.cloudWaiting.isEmpty, !state.scanning, !state.running {
                    Text("正在从 iCloud 下载备份").font(.system(size: 13)).foregroundStyle(EchoColor.fg2)
                }
            } else {
                Text("还没有备份").font(.system(size: 13)).foregroundStyle(EchoColor.fg2)
                Button("立即备份") { state.backupNow() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// 筛选菜单：白底细框，一项一行（图标、名字），选中的文字用主色、右边一个小勾（设计稿 设计/多应用/）。点外面收起
    @ViewBuilder
    var pickMenuView: some View {
        if pickMenu == "computer" {
            EchoPickMenu(width: 220, items: [("", AnyView(Image(systemName: "macbook").symbolRenderingMode(.monochrome)), "全部电脑")]
                         + computers.map { ($0, AnyView(Image(systemName: "macbook").symbolRenderingMode(.monochrome)), $0) },
                         selected: computer) { computer = $0; pickMenu = nil }
        } else if pickMenu == "app" {
            EchoPickMenu(width: 176, items: [("", AnyView(Image(systemName: "square.grid.2x2")), "全部")]
                         + apps.map { a in (a.rawValue, AnyView(Group { if let i = EchoSettingsStyle.appIcon(a) { EchoAppLogo(image: i, size: 16) } }), a.title) },
                         selected: appFilter) { appFilter = $0; pickMenu = nil }
        } else if pickMenu == "date" {
            EchoDateMenu(selected: dateFilter, months: months) { dateFilter = $0; pickMenu = nil }
        }
    }

    /// 删完后底部的提示条：深底浅字（和拖动的提示条一样），写删了什么，右边「撤销」
    @ViewBuilder
    var trashBar: some View {
        if let id = trashTip, let t = state.lastTrash, t.id == id {
            HStack(spacing: 14) {
                Text(t.items.count > 1 ? "已将 \(t.items.count) 个会话移到废纸篓" : "已将「\(EchoSession.displayTitle(t.items[0].meta.title, id: t.items[0].sid))」移到废纸篓")
                    .lineLimit(1).truncationMode(.middle)
                Button("撤销") { undoTrash() }
                    .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(EchoColor.tipFg)
                    .keyboardShortcut("z", modifiers: .command)
            }
            .font(.system(size: 12))
            .padding(.leading, 14).padding(.trailing, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(EchoColor.tipBg).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
            .foregroundStyle(EchoColor.tipFg.opacity(0.85))
            .frame(maxWidth: 420)
            .padding(.bottom, 24)
            .transition(.opacity.combined(with: .offset(y: 6)))
        }
    }

    func undoTrash() {
        trashTip = nil
        guard let t = state.lastTrash else { return }
        restoreTrashed(t.items)
    }

    func restoreTrashed(_ list: [EchoTrashed]) {
        state.restoreUI(list)
    }

    /// 左下角：备份状态和立即备份
    var footer: some View {
        HStack(spacing: 8) {
            if state.running {
                ProgressView().controlSize(.mini).frame(width: 6, height: 6)
            } else if !state.cloudWaiting.isEmpty, state.error == nil, state.failures.isEmpty {
                Image(systemName: "icloud.and.arrow.down").font(.system(size: 13)).foregroundStyle(EchoColor.fg3)
            } else {
                Image(systemName: state.needsAttention ? "exclamationmark.icloud" : "checkmark.icloud")
                    .font(.system(size: 13)).foregroundStyle(state.needsAttention ? EchoColor.warn : EchoColor.good)
            }
            Text(statusText).font(.system(size: 12)).foregroundStyle(EchoColor.fg3).lineLimit(1)
                .help(state.cleanupDays != nil ? "在 ~/.claude/settings.json 把 cleanupPeriodDays 设成 36500 可永久保留" : state.failures.joined(separator: "\n"))
            // 立即备份紧跟在状态后面，右下角是回响菜单（设计稿 设计/底栏/）
            Button { state.backupNow() } label: {
                Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12)).foregroundStyle(EchoColor.fg2).frame(width: 26, height: 26)
            }
            .buttonStyle(EchoIconButton())
            .disabled(state.running)
            .echoTip { ["立即备份"] }
            .padding(.leading, -2)
            Spacer(minLength: 4)
            // 点了往上弹原生菜单（底栏在窗口最下面，往下弹会贴着屏幕边）
            Button { logoMenu.popUp(above: true) } label: { EchoLogoMark().frame(width: 26, height: 26) }
                .buttonStyle(EchoIconButton())
                .background(EchoMenuAnchorView(anchor: logoMenu))
                .echoTip { ["回响"] }
        }
        .padding(.leading, 26).padding(.trailing, 14)
        .frame(height: 44)
    }

    var statusText: String {
        if state.running, state.indexing { return "正在更新索引" }
        if state.running { return state.total > 0 ? "正在备份 \(state.done)/\(state.total)" : "正在备份" }
        if state.error != nil { return "备份失败，点右边重试" }
        if !state.failures.isEmpty { return "\(state.failures.count) 个文件备份失败" }
        if !state.cloudWaiting.isEmpty { return "正在从 iCloud 下载 \(state.cloudWaiting.count) 个文件" }
        if let n = state.staleDays { return "已 \(n) 天未备份" }
        if let n = state.cleanupDays { return "Claude Code 会删除 \(n) 天前的会话" }
        if let d = state.lastSuccess { return "上次备份：\(EchoTime.short(d))" }
        return "尚未备份"
    }
}

/// 后台在做、要等的事（同步到本机）：窗口上盖一层浅遮罩挡住点击，中间一张小卡片写在做什么
struct EchoBusy: View {
    let text: String

    var body: some View {
        ZStack {
            Color.black.opacity(0.12).contentShape(Rectangle()).onTapGesture {}
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(text).font(.system(size: 13)).foregroundStyle(EchoColor.fg)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(RoundedRectangle(cornerRadius: 10).fill(EchoColor.surface).shadow(color: .black.opacity(0.18), radius: 10, y: 3))
        }
        .transition(.opacity)
    }
}
