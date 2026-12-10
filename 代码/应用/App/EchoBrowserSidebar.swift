// 浏览窗口的左栏：合集、总览一行、多级目录和会话、搜索结果
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension EchoBrowserView {
    // MARK: 合集

    @ViewBuilder
    var collectionSection: some View {
        let list = state.collections.sorted { $0.created > $1.created }
        if !list.isEmpty {
            HStack(spacing: 8) {
                EchoIcon(kind: .stack).foregroundStyle(EchoColor.fg2)
                Text("合集").font(.system(size: 13, weight: .semibold)).foregroundStyle(EchoColor.fg)
            }
            .padding(.horizontal, 10).frame(height: 30)
            ForEach(list) { c in
                let members = EchoCollections.sessions(c, in: state.sessions, root: EchoPrefs.backupRoot)
                let on = !showOverview && c.id == collectionID
                EchoRow(fill: nil) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(c.title).font(.system(size: 13)).lineLimit(1)
                            .foregroundStyle(on ? EchoColor.accentText : EchoColor.fg)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 6) {
                            Text("\(members.count) 个会话")
                            Spacer(minLength: 4)
                            Text(EchoTime.short(members.compactMap(\.endDate).max()))
                        }
                        .font(.system(size: 12)).foregroundStyle(EchoColor.fg3).monospacedDigit()
                    }
                    .padding(.leading, 24).padding(.vertical, 5)
                } action: {
                    collectionID = c.id
                    picked = []
                    jumpAt = nil; jumpQuery = nil; jumpVer = nil
                    showOverview = false
                }
                .contextMenu {
                    Button("改名…") { startRename(.collection(c, members)) }
                    Button("拆开") { unlink(c) }
                }
            }
        }
    }

    /// 左栏顶上一行「总览」（设计稿 设计/总览/）
    var overviewRow: some View {
        EchoRow(fill: nil) {
            HStack(spacing: 6) {
                Image(systemName: "house").font(.system(size: 12, weight: .medium)).frame(width: 12)
                    .foregroundStyle(showOverview ? EchoColor.accent : EchoColor.fg2)
                Text("总览").font(.system(size: 13))
                    .foregroundStyle(showOverview ? EchoColor.accentText : EchoColor.fg)
                Spacer()
            }
            .frame(height: 32)
        } action: {
            picked = []
            showOverview = true
        }
        .padding(.bottom, 6)
    }

    func regroup() {
        let range = EchoDateFilter.range(dateFilter)
        shown = state.sessions.filter { (computer.isEmpty || $0.computer == computer) && (appFilter.isEmpty || $0.app.rawValue == appFilter) }
        tree = EchoLibrary.dirTree(shown.filter { range == nil || range!.contains($0.endDate ?? .distantPast) })
        if !query.trimmed.isEmpty { search.run(query, in: shown) }
        months = Set(state.sessions.compactMap { $0.endDate.map(EchoDateFilter.monthKey) })
        multiApp = Set(state.sessions.map(\.app)).count > 1
        multiComputer = Set(state.sessions.map(\.computer)).count > 1
        handed = EchoHandoff.handedOff()
        currentID = session?.id
        openState = dirState
        var seen = Set<String>(), dirs: [String] = []
        for s in state.sessions.filter({ $0.computer == EchoPrefs.computerName }).sorted(by: { ($0.endDate ?? .distantPast) > ($1.endDate ?? .distantPast) }) {
            let p = s.projectPath
            guard p.hasPrefix("/"), seen.insert(p).inserted, FileManager.default.fileExists(atPath: p) else { continue }
            dirs.append(p)
            if dirs.count == 12 { break }
        }
        recentLocalDirs = dirs
        // 本机路径（家目录下）已经不存在的目录；归出来的目录（Codex 后台任务等）、只有另一台电脑会话的目录不算
        var gone = Set<String>()
        let pending = pendingDirs, me = EchoPrefs.computerName
        func walk(_ ds: [EchoDir]) {
            for d in ds {
                let waiting = pending.contains { d.path == $0 || d.path.hasPrefix($0 + "/") }
                if !waiting, d.path.hasPrefix(NSHomeDirectory() + "/"), d.sessions.contains(where: { $0.computer == me }), !FileManager.default.fileExists(atPath: d.path) { gone.insert(d.path) }
                walk(d.children)
            }
        }
        walk(tree)
        missingDirs = gone
    }

    /// 目录展开收起：点过的按点的来；没点过的，顶层默认展开，当前会话所在的那几级也展开
    func isOpen(_ d: EchoDir, level: Int) -> Bool {
        if let v = openState[d.path] { return v }
        return level == 0 || (collectionID == nil && d.contains(currentID))
    }

    /// 展开收起 0.15 秒（规范「动效」）：openState 在同一次动画里改，不等 onChange
    func toggle(_ d: EchoDir, level: Int) {
        var st = openState
        st[d.path] = !isOpen(d, level: level)
        withAnimation(EchoMotion.show) {
            openState = st
            dirStateRaw = st.map { "\($0.key)\t\($0.value ? 1 : 0)" }.sorted().joined(separator: "\n")
        }
    }

    // MARK: 左栏：多级目录和会话

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 右上角筛选：电脑、应用、日期，只放图标，点了出小菜单（设计稿 设计/多应用/）；只有一台电脑、一个应用时不显示那一个，日期一直在
            // 左栏较窄时隐藏日期按钮的文字只留图标，避免筛选栏撑破左栏宽度把左侧留白挤掉
            let dateLabelLimit: Double = 186 + (computers.count > 1 ? 36 : 0) + (multiApp ? 36 : 0)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                if !trashMode {
                if computers.count > 1 {
                    EchoPickButton(on: !computer.isEmpty, help: computer.isEmpty ? "全部电脑" : computer) {
                        Image(systemName: "macbook").symbolRenderingMode(.monochrome).font(.system(size: 13))
                    } action: { pickMenu = pickMenu == "computer" ? nil : "computer" }
                }
                if multiApp {
                    EchoPickButton(on: false, help: EchoSource(rawValue: appFilter)?.title ?? "全部应用") {
                        if let a = EchoSource(rawValue: appFilter), let i = EchoSettingsStyle.appIcon(a) {
                            EchoAppLogo(image: i, size: 16)
                        } else {
                            Image(systemName: "square.grid.2x2").font(.system(size: 12.5))
                        }
                    } action: { pickMenu = pickMenu == "app" ? nil : "app" }
                }
                // 图标后写当前范围，默认近 30 天；左栏太窄时只留图标，悬停仍显示范围
                EchoPickButton(on: false, help: "按最后使用时间筛选（\(EchoDateFilter.title(dateFilter))）", label: sideW >= dateLabelLimit ? EchoDateFilter.short(dateFilter) : nil) {
                    Image(systemName: "calendar").font(.system(size: 13))   // 从几组候选里选的（试过时钟、漏斗、三条线、滑杆）
                } action: { pickMenu = pickMenu == "date" ? nil : "date" }
                }
            }
            .padding(.leading, 80).padding(.trailing, 16)
            .frame(width: sideW, height: 56)
            .background(EchoWindowDrag())                                     // 红绿灯那一行，按住能拖窗口

            if trashMode {
                trashList.transition(.opacity)
            } else {
            if !state.sessions.isEmpty {
                EchoSearchField(text: $query, focused: $searchFocus) { if let g = search.groups.first { if let h = g.hits.first { openHit(g.session, h) } else { openSession(g.session) } } }
                    .padding(.horizontal, 16).padding(.bottom, 8)   // ⌥⌘F 聚焦搜索框：顶部菜单栏「编辑 → 全局搜索…」
            }

            if state.sessions.isEmpty {
                empty
            } else if !query.trimmed.isEmpty {
                ScrollView {
                    searchResults.padding(.horizontal, 16).padding(.bottom, 12)
                }
                .scrollIndicators(.never)
                .transition(.opacity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        overviewRow
                        collectionSection
                        ForEach(tree) { d in dirSection(d, level: 0) }
                        if tree.isEmpty {
                            Text(dateFilter.isEmpty ? "没有符合筛选条件的会话" : "\(EchoDateFilter.title(dateFilter))没有用过的会话")
                                .font(.system(size: 12)).foregroundStyle(EchoColor.fg3).padding(.leading, 10).padding(.top, 14)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)   // 左右留白 16（多一些）
                }
                .scrollIndicators(.never)
                .transition(.opacity)
            }
            }
            footer
        }
        .animation(EchoMotion.show, value: trashMode)
        .animation(EchoMotion.show, value: query.trimmed.isEmpty)   // 目录和搜索结果之间淡入淡出
    }

    // MARK: 左栏：最近删除

    /// 菜单里点了「最近删除」：左栏换成还在废纸篓里的会话，新删的在前；顶上「‹ 最近删除」回到目录，右边「全部删除」。
    /// 点一行在右边打开（读废纸篓里那份，标题下面有「彻底删除」「恢复」）；⌘、⇧ 多选，右键恢复、在访达中显示、彻底删除
    var trashList: some View {
        VStack(alignment: .leading, spacing: 0) {
            EchoRow(fill: nil) {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold)).foregroundStyle(EchoColor.fg2).frame(width: 12)
                    Text("最近删除").font(.system(size: 13, weight: .semibold)).foregroundStyle(EchoColor.fg)
                    if !state.recent.isEmpty { Text("\(state.recent.count)").font(.system(size: 12)).foregroundStyle(EchoColor.fg3).monospacedDigit() }
                    Spacer(minLength: 4)
                    if !state.recent.isEmpty {   // 右边「全部删除」：红字，点了先确认
                        Button("全部删除") { state.purgeUI(state.recent) }
                            .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(EchoColor.bad)
                    }
                }
                .frame(height: 34)
            } action: { closeTrash() }
            .echoTip { ["回到目录"] }
            .padding(.horizontal, 16).padding(.bottom, 4)
            if state.recent.isEmpty {
                Text("没有删除的会话").font(.system(size: 12)).foregroundStyle(EchoColor.fg3).padding(.leading, 44).padding(.top, 10)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(state.recent) { t in trashRow(t) }
                        Text("在系统废纸篓里，清倒后从这里消失").font(.system(size: 12)).foregroundStyle(EchoColor.fg3)
                            .padding(.leading, 28).padding(.top, 10)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: state.recent) { _, r in trashPicked.formIntersection(r.map(\.id)) }
    }

    func closeTrash() {
        trashPicked = []
        withAnimation(EchoMotion.show) { trashMode = false }
    }

    func trashRow(_ t: EchoTrashed) -> some View {
        let on = trashPicked.contains(t.id) || (trashPicked.isEmpty && !showOverview && collectionID == nil && t.view != nil && t.view == session?.id)
        let dir = (EchoStats.localized(t.meta.cwd) as NSString).lastPathComponent
        return EchoRow(fill: nil) {
            VStack(alignment: .leading, spacing: 2) {
                Text(EchoSession.displayTitle(t.meta.title, id: t.sid)).font(.system(size: 13)).lineLimit(1)
                    .foregroundStyle(on ? EchoColor.accentText : EchoColor.fg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text([dir, EchoTime.short(t.deleted)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(EchoColor.fg3).lineLimit(1).monospacedDigit()
            }
            .padding(.leading, 18).padding(.vertical, 7)   // 和顶上「最近删除」的字对齐
        } action: { trashClick(t) }
        .contextMenu {
            let list = trashPicked.contains(t.id) && trashPicked.count > 1 ? state.recent.filter { trashPicked.contains($0.id) } : [t]
            Button(list.count > 1 ? "恢复 \(list.count) 个" : "恢复") { restoreTrashed(list) }
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting(list.compactMap { $0.view ?? $0.undo.moves.first?.to }.map { URL(fileURLWithPath: $0) })
            }
            Divider()
            Button(list.count > 1 ? "彻底删除 \(list.count) 个…" : "彻底删除…") { state.purgeUI(list) }
        }
    }

    /// 普通点击打开；⌘ 加减，⇧ 连选（从上次点的那个到这个）
    func trashClick(_ t: EchoTrashed) {
        let mods = NSEvent.modifierFlags
        if mods.contains(.command) {
            if trashPicked.isEmpty, let cur = state.recent.first(where: { $0.view != nil && $0.view == session?.id }) { trashPicked.insert(cur.id) }
            if trashPicked.contains(t.id) { trashPicked.remove(t.id) } else { trashPicked.insert(t.id) }
            trashAnchor = t.id
        } else if mods.contains(.shift), let a = trashAnchor ?? state.recent.first(where: { $0.view == session?.id })?.id,
                  let i = state.recent.firstIndex(where: { $0.id == a }), let j = state.recent.firstIndex(where: { $0.id == t.id }) {
            trashPicked = Set(state.recent[min(i, j)...max(i, j)].map(\.id))
        } else {
            trashPicked = []
            trashAnchor = t.id
            if let s = t.session { openSession(s) }
        }
    }

    // MARK: 左栏：搜索结果

    /// 搜索结果：顶上一行写找到几处，下面按会话分组，每组先列最近的 3 处
    var searchResults: some View {
        let q = query.trimmed
        return LazyVStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(searchHead(q))
                if !search.groups.isEmpty, let n = search.note { Text(n) }   // 会话名搜到了、对话搜不了
                if search.groups.isEmpty, search.note == nil, !search.running, let u = search.updated {
                    Text("索引更新于 " + EchoCLI.bj(u, "M月d日 HH:mm") + "，之后的内容要等下一次备份")
                }
            }
            .font(.system(size: 12)).foregroundStyle(EchoColor.fg3)
            .padding(.leading, 10).padding(.top, 2).padding(.bottom, 4)
            ForEach(search.groups) { g in searchGroup(g, q) }
        }
    }

    func searchHead(_ q: String) -> String {
        if search.groups.isEmpty, let n = search.note { return n }
        if search.groups.isEmpty { return search.running ? "正在搜索…" : "没有找到「\(q)」" }
        return "\(search.groups.count) 个会话" + (search.total > 0 ? "，\(search.total) 处" : "") + (search.capped ? "（对话只列前 \(EchoSearchText.limit) 处）" : "")
    }

    func searchGroup(_ g: EchoSearchGroup, _ q: String) -> some View {
        let s = g.session, anchor = EchoIndex.anchor(q)
        let list = searchMore.contains(g.id) ? g.hits : Array(g.hits.prefix(3))
        return VStack(alignment: .leading, spacing: 0) {
            EchoRow(fill: nil) {
                VStack(alignment: .leading, spacing: 2) {
                    let title = s.displayTitle
                    Text(g.titleHit ? EchoSearchModel.marked(title, q, size: 13) : AttributedString(title)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .foregroundStyle(EchoColor.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text((s.projectPath as NSString).lastPathComponent).lineLimit(1)
                        if multiComputer { Text(s.computer).lineLimit(1) }
                        Spacer(minLength: 4)
                        Text(EchoTime.short(s.endDate))
                    }
                    .font(.system(size: 12)).foregroundStyle(EchoColor.fg3).monospacedDigit()
                }
                .padding(.vertical, 6)
            } action: { openSession(s) }
            .echoTip { [(EchoStats.localized(s.projectPath) as NSString).abbreviatingWithTildeInPath] }   // 行里只写了最后一级，悬停写全
            .contextMenu { sessionMenu(s) }   // 和左栏会话一样的右键菜单：复制恢复命令、同步到本机、改名、移动……
            ForEach(list, id: \.line) { h in searchHitRow(h, s, q: q, anchor: anchor).contextMenu { sessionMenu(s) } }
            if g.hits.count > list.count {
                Text("还有 \(g.hits.count - list.count) 处").font(.system(size: 12)).foregroundStyle(EchoColor.accentText)
                    .padding(.leading, 22).padding(.vertical, 5)
                    .contentShape(Rectangle())
                    .onTapGesture { searchMore.insert(g.id) }
            }
        }
        .padding(.top, 6)
    }

    /// 一处命中：谁说的（灰）加关键词附近的一截，关键词主色；悬停写时间
    func searchHitRow(_ h: EchoIndex.Hit, _ s: EchoSession, q: String, anchor: String) -> some View {
        let key = "\(h.fid):\(h.line)", on = key == searchPick && !showOverview
        return EchoRow(fill: nil) {
            // 谁说的占一列，摘句折行时第二行和第一行对齐
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(h.role).foregroundStyle(on ? EchoColor.accentText : EchoColor.fg3).frame(width: 26, alignment: .leading)
                Text(EchoSearchModel.marked(EchoSearchText.cut(h.text, around: anchor), q)).foregroundStyle(on ? EchoColor.fg : EchoColor.fg2).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: 12))
            .padding(.leading, 12).padding(.vertical, 5)
        } action: { openHit(s, h) }
        .echoTip { [EchoCLI.hm(h.ts)] }
    }

    /// 点会话（左栏的会话行、搜索结果里会话那一行）：打开会话，停在最底下一条（会话名命中不算聊天里的命中，不跳）；已开着、翻到上面时也回到最底下
    func openSession(_ s: EchoSession) {
        picked = []
        collectionID = nil
        sessionID = s.id
        jumpAt = nil; jumpQuery = nil; jumpVer = nil
        jumpSeq += 1
        searchPick = nil
        showOverview = false
    }

    /// 打开命中的会话，跳到那一处：按那一行的时间找到它所在的一段，页面里查找关键词，停在那一段之后的第一个
    func openHit(_ s: EchoSession, _ h: EchoIndex.Hit) {
        picked = []
        collectionID = nil
        sessionID = s.id
        jumpAt = EchoTime.fastEpoch(h.ts).map { $0 * 1000 }
        jumpQuery = EchoIndex.anchor(query.trimmed)
        jumpVer = nil
        jumpSeq += 1
        searchPick = "\(h.fid):\(h.line)"
        showOverview = false
    }

    /// 树的竖线：每一级祖先的小三角正下方一条 1px 竖线，从上一级展开处一直连到这一级最后一行
    func guides(_ level: Int) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<max(0, level), id: \.self) { k in
                Rectangle().fill(EchoColor.sideGuide).frame(width: 1).offset(x: 10 + CGFloat(k) * indentStep + 5.5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    /// 顶层目录里重名的名字，regroup 时算
    var dupRoots: Set<String> {
        var seen = Set<String>(), dup = Set<String>()
        for d in tree where !seen.insert(d.name).inserted { dup.insert(d.name) }
        return dup
    }

    /// 目录名字（可能是「项目代码/其他」这样几级接起来的）再上一级文件夹的名字，系统文件夹写中文（照访达）；在家目录下直接的写「~」
    static func parentName(_ d: EchoDir) -> String {
        var parent = d.path as NSString
        for _ in 0...d.name.filter({ $0 == "/" }).count { parent = parent.deletingLastPathComponent as NSString }
        let p = parent as String
        if p == NSHomeDirectory() { return "~" }
        let n = parent.lastPathComponent
        return ["Desktop": "桌面", "Documents": "文稿", "Downloads": "下载"][n] ?? n
    }

    /// 目录的悬停提示：完整路径（左栏省掉了外层和接起来的几级）；会话来自几台电脑时写是哪几台；文件夹已不存在时写怎么处理。归出来的分组不提示
    func dirTip(_ d: EchoDir) -> [String] {
        if EchoPath.isGroup(d.path) { return [] }
        let path = (d.path as NSString).abbreviatingWithTildeInPath
        if missingDirs.contains(d.path) {
            return ["文件夹已不存在", path, movableUnder(d).isEmpty ? "会话在其他电脑上，无法移动" : "右键「找到新位置…」把会话移过去"]
        }
        let pcs = Set(d.all.map(\.computer)).sorted()
        return pcs.count > 1 ? [path, "来自 " + pcs.joined(separator: "、")] : [path]
    }

    /// 每级缩进 18，正好是小三角加间距的宽度。下一级从上一级的文字起点开始：子目录的三角、会话的标题都和上一级目录名字对齐
    var indentStep: CGFloat { 18 }

    /// 一级目录：展开按钮（小三角）、名字、会话数，缩进 18 一级：下一级从上一级的名字起点开始。
    /// 不加文件夹、会话图标（靠留白区隔）；各级字重一样。
    /// 展开后子目录和直接在这一级开的会话混在一起，按最近用过排
    func dirSection(_ d: EchoDir, level: Int) -> AnyView {
        let open = isOpen(d, level: level)
        return AnyView(Group {
            EchoRow(fill: nil) {
                HStack(spacing: 6) {
                    // 展开按钮：照 NAS 网站目录树，收起朝右、展开朝下，自己有悬停底
                    EchoTwist(open: open) { toggle(d, level: level) }
                    let gone = missingDirs.contains(d.path)
                    // 几级接起来的名字（网站/需求文档/画板）只写最里面一级，前面几级在悬停提示的路径里
                    // 文件夹已不存在：名字灰掉，后面一个小图标，悬停写原路径和怎么处理（文字标签占地方）
                    Text((d.name as NSString).lastPathComponent).foregroundStyle(gone ? EchoColor.fg3 : EchoColor.fg)
                        .font(.system(size: 13)).lineLimit(1)
                    if gone {
                        Image(systemName: "exclamationmark.circle").font(.system(size: 12)).foregroundStyle(EchoColor.fg3)
                    }
                    // 顶层有同名目录（~/伙伴云NAS/客户文档 和 ~/Desktop/客户文档）：名字后面用灰色小字写上一级文件夹
                    if level == 0, dupRoots.contains(d.name) {
                        Text(Self.parentName(d)).font(.system(size: 12)).foregroundStyle(EchoColor.fg3).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text("\(d.count)").font(.system(size: 12)).foregroundStyle(EchoColor.fg3).monospacedDigit()
                }
                .padding(.leading, CGFloat(level) * indentStep)
                .frame(height: 34)
            } action: {
                toggle(d, level: level)
            }
            .background(guides(level))
            .overlay(EchoDropMark(drag: drag, key: d.path, dragged: { _ in false }))
            .onDrop(of: [.text], delegate: EchoRowDrop(drag: drag, update: { _ in dirHover(d) }, exit: { leave(d.path) }, perform: { dropOnDir(d) }))
            .padding(.top, level == 0 ? 8 : 0)   // 顶层目录之间多空一点，靠留白分组，不加图标
            .echoTip { dirTip(d) }
            .contextMenu { dirMenu(d) }

            if open { dirEntries(d, level: level + 1) }
        })
    }

    /// 展开后的下一级：会话先显示最近 5 个，下面「再显示 N 个」
    @ViewBuilder
    func dirEntries(_ d: EchoDir, level: Int) -> some View {
        let key = d.path, list = d.sessions
        let limit = showAll.contains(key) ? list.count : 5
        ForEach(d.entries(limit: limit)) { e in
            switch e {
            case .dir(let c): dirSection(c, level: level)
            case .session(let s): sessionRow(s, indent: CGFloat(level - 1) * indentStep).background(guides(level))
            }
        }
        if list.count > limit {
            EchoRow(fill: nil) {
                Text("再显示 \(list.count - limit) 个").font(.system(size: 12)).foregroundStyle(EchoColor.fg3)
                    .padding(.leading, CGFloat(level - 1) * indentStep + 18).frame(height: 28)   // 和会话标题对齐
            } action: {
                showAll.insert(key)
            }
            .background(guides(level))
        }
    }

    func sessionRow(_ s: EchoSession, indent: CGFloat) -> some View {
        let on = picked.contains(s.id) || (!showOverview && picked.isEmpty && collectionID == nil && s.id == currentID)
        return EchoRow(fill: nil) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    // 选中不加色块、不加粗，只把标题换成主色字（色块去掉；加粗时字变宽，选中前后会抖）
                    Text(s.displayTitle).font(.system(size: 13)).lineLimit(1)
                        .foregroundStyle(on ? EchoColor.accentText : EchoColor.fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // 电脑、大小写在右边对话的标题栏
                    HStack(spacing: 6) {
                        Text(EchoTime.short(s.endDate))
                        if s.computer == EchoPrefs.computerName, handed.contains(s.sessionId) { Text("已交给另一台").lineLimit(1) }
                        if let m = s.merged { Text(m).lineLimit(1) }
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 12)).foregroundStyle(EchoColor.fg3).monospacedDigit()
                }
            }
            .padding(.leading, indent + 18).padding(.vertical, 7)   // 会话标题和上一级目录名字对齐
        } action: {
            // ⌘ 点选：挑几个会话连起来看；普通点击打开
            if NSEvent.modifierFlags.contains(.command) {
                if picked.isEmpty, collectionID == nil, let cur = session { picked.insert(cur.id) }
                if picked.contains(s.id) { picked.remove(s.id) } else { picked.insert(s.id) }
            } else {
                openSession(s)
            }
        }
        .contextMenu { sessionMenu(s) }
        .overlay(EchoDropMark(drag: drag, key: "s:" + s.id, dragged: { $0.sessions.contains { $0.id == s.id } }))
        .onDrag {
            // ⌘ 点选了几个、拖的是其中一个：几个一起拖
            let list = picked.contains(s.id) && picked.count > 1 ? state.sessions.filter { picked.contains($0.id) } : [s]
            startDrag(EchoDragItem(sessions: list))
            return NSItemProvider(object: s.id as NSString)
        } preview: { dragGhost(picked.contains(s.id) && picked.count > 1 ? "\(picked.count) 个会话" : s.displayTitle) }
    }
}
