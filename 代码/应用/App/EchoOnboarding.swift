// 首次设置与首次启动进度页（纯白/纯炭画布，无外框、无分割线、无阴影，全靠亲密性、留白与对齐组织层次）：
// 1. 首次设置收口为两步：第 1 步选备份来源与位置，第 2 步配自动清理、备份频率与开机自启（ech 默认静默安装）；
// 2. 首次启动进度页同窗同画布原地衔接：展示三步阶段进度与「后台继续，先进入」。
import AppKit
import ServiceManagement
import SwiftUI

enum EchoOnboarding {
    private static var window: NSWindow?

    /// 引导或首次启动进度页还开着：点程序坞图标时提到前面，不开空白浏览窗口
    @MainActor static func bringFront() -> Bool {
        guard let window else { return false }
        EchoMenuBar.shared.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return true
    }

    /// 已经有备份记录的（老用户）直接算完成过
    static var needed: Bool {
        let d = UserDefaults.standard
        if d.bool(forKey: "onboarded") { return false }
        let dir = EchoPrefs.computerDir
        let roots = [dir] + EchoSource.allCases.map { EchoLayout.dir(dir, $0) }
        if roots.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent("备份记录.json").path) }) {
            d.set(true, forKey: "onboarded")
            return false
        }
        return true
    }

    @MainActor private static func ensureWindow() -> NSWindow {
        if let w = window { return w }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = "回响"
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 780, height: 600)
        w.center()
        window = w
        return w
    }

    @MainActor static func show(done: @escaping () -> Void) {
        let w = ensureWindow()
        w.contentView = NSHostingView(rootView: EchoOnboardingView {
            UserDefaults.standard.set(true, forKey: "onboarded")
            done()
        })
        EchoMenuBar.shared.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// 首次启动准备进度页：复用同一大窗原地平滑切换，跑完自动进入主界面
    @MainActor static func showLaunchProgress(onEnter: @escaping () -> Void) {
        let w = ensureWindow()
        var entered = false
        let enter: () -> Void = {
            guard !entered else { return }
            entered = true
            window?.close()
            window = nil
            onEnter()
        }
        w.contentView = NSHostingView(rootView: EchoLaunchProgressView(onEnter: enter).environmentObject(EchoState.shared))
        EchoMenuBar.shared.windowWillShow()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    /// 点「开始使用」：执行默认勾选的开机自动启动与静默安装命令行工具 ech
    static func finish() {
        let d = UserDefaults.standard
        d.set(true, forKey: "loginItemAsked")
        d.set(true, forKey: "cliAsked")
        if d.object(forKey: "wantLogin") as? Bool ?? true {
            do { try SMAppService.mainApp.register() } catch { NSLog("回响：设置开机自动启动失败：%@", error.localizedDescription) }
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        }
        if d.object(forKey: "wantCLI") as? Bool ?? true {
            do { try EchoCLIInstall.install() } catch { NSLog("回响：安装命令行工具失败：%@", error.localizedDescription) }
        }
    }

    /// 触发系统对原会话目录与备份目录的访问授权（仅做轻量探测，不做全盘扫描）
    static func askAccess() {
        for p in EchoProviders.all where p.isInstalled && p.backupEnabled {
            _ = try? FileManager.default.contentsOfDirectory(atPath: p.origin.path)
        }
        let dir = EchoPrefs.computerDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let probe = dir.appendingPathComponent("回响-写入测试.tmp")
        try? Data().write(to: probe)
        try? FileManager.default.removeItem(at: probe)
    }
}

// MARK: - 极简视觉元素（纯白/纯炭画布，无外框、无分割线、无阴影）

private enum EchoCanvasStyle {
    static let bg = EchoColor.dyn(0xffffff, 0x18191d)
    static let track = EchoColor.dyn(0xedf0f2, 0x2a2d35)
    static let brand = EchoColor.dyn(0x00898a, 0x29a3a3)
    static let brandDot = EchoColor.dyn(0x00898a, 0x4ccaca)
    static let brandSoft = EchoColor.dyn(0x00898a, 0x4ccaca, 0.08, 0.14)
}

/// 裸露纯矢量回响声波徽标（无外框、无底块、无阴影）
private struct EchoBrandMark: View {
    @Environment(\.colorScheme) private var scheme
    var height: CGFloat = 34

    var body: some View {
        let isDark = scheme == .dark
        let w = height * 0.27
        HStack(spacing: height * 0.16) {
            Capsule().fill(isDark ? Color(red: 0.13, green: 0.65, blue: 0.65) : Color(red: 0.00, green: 0.44, blue: 0.45))
                .frame(width: w, height: height)
            Capsule().fill(isDark ? Color(red: 0.30, green: 0.79, blue: 0.79) : Color(red: 0.00, green: 0.60, blue: 0.60))
                .frame(width: w, height: height * 0.70)
            Capsule().fill(isDark ? Color(red: 0.58, green: 0.89, blue: 0.88) : Color(red: 0.42, green: 0.80, blue: 0.80))
                .frame(width: w, height: height * 0.42)
        }
        .frame(height: height)
    }
}

/// 底部四项核心亮点（严格对齐 440pt 栏宽，无框线，大白话一眼看懂）
private struct EchoHighlightsStrip: View {
    var body: some View {
        let cols = [GridItem(.flexible(), spacing: 22, alignment: .topLeading),
                    GridItem(.flexible(), spacing: 22, alignment: .topLeading)]
        LazyVGrid(columns: cols, alignment: .leading, spacing: 14) {
            item(icon: "checkmark.icloud", title: "自动备份", desc: "精简存储节省空间，密钥自动脱敏")
            item(icon: "magnifyingglass", title: "全局检索", desc: "支持页面与 AI 查找，快速定位原话")
            item(icon: "arrow.uturn.backward", title: "跨机续聊", desc: "一键恢复历史会话，跨电脑继续对话")
            item(icon: "chart.bar", title: "数据分析", desc: "统计 Token 用量与 Git 提交记录")
        }
        .frame(width: 440)
    }

    private func item(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(EchoCanvasStyle.brandDot)
                .frame(width: 16, alignment: .center)
                .padding(.top, 1.5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(EchoColor.fg)
                Text(desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(EchoColor.fg3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 全画布两步安装引导（纯留白、亲密性与严格对齐）

struct EchoOnboardingView: View {
    let done: () -> Void
    @State private var step: Int
    @State private var backupRoot = EchoPrefs.backupRoot.path
    @AppStorage("wantLogin") private var wantLogin = true
    @AppStorage("autoDelete") private var autoDeleteClaude = false
    @AppStorage("autoDeleteCodex") private var autoDeleteCodex = false
    @AppStorage("autoDeleteDays") private var autoDeleteDays = 30
    @AppStorage("autoDeleteCodexDays") private var autoDeleteCodexDays = 30
    @AppStorage("backupHours") private var backupHours = 1
    @State private var enabledCount = EchoProviders.all.filter(\.backupEnabled).count

    init(start: Int = 0, done: @escaping () -> Void) {
        _step = State(initialValue: min(max(start, 0), 1))
        self.done = done
    }

    private var friendlyBackupName: String {
        if backupRoot.contains("com~apple~CloudDocs") { return "iCloud 云盘" }
        let docs = NSHomeDirectory() + "/Documents/"
        if backupRoot.hasPrefix(docs) { return "本机文稿" }
        let name = URL(fileURLWithPath: backupRoot).lastPathComponent
        return name.isEmpty ? "本地备份目录" : name
    }

    var body: some View {
        ZStack {
            EchoCanvasStyle.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack { EchoWindowDrag() }.frame(height: 36)

                Spacer(minLength: 20).frame(maxHeight: .infinity)

                VStack(spacing: 0) {
                    // 顶部品牌区（居中留白，无外框）
                    VStack(spacing: 0) {
                        EchoBrandMark(height: 34)
                        Text(step == 0 ? "欢迎使用回响" : "配置清理与备份")
                            .font(.system(size: 27, weight: .semibold))
                            .tracking(-0.5)
                            .foregroundStyle(EchoColor.fg)
                            .padding(.top, 18)
                        Text(step == 0 ? "你和 AI 聊过的，回响都记得" : "默认保留所有原始会话，随时可在设置中调整")
                            .font(.system(size: 14))
                            .foregroundStyle(EchoColor.fg2)
                            .padding(.top, 6)
                    }

                    // 内容区：严格 440pt 左右边对齐，用段距和组内亲密性自然分组，零框线
                    Group {
                        if step == 0 {
                            pageSources
                        } else {
                            pagePreferences
                        }
                    }
                    .frame(width: 440, alignment: .leading)
                    .padding(.top, 42)

                    // 底部操作栏：与内容区严格同宽对齐
                    HStack {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                ForEach(0..<2, id: \.self) { i in
                                    Capsule()
                                        .fill(step == i ? EchoCanvasStyle.brandDot : EchoColor.fg3.opacity(0.26))
                                        .frame(width: step == i ? 18 : 6, height: 6)
                                }
                            }
                            Text("第 \(step + 1) 步，共 2 步")
                                .font(.system(size: 12))
                                .foregroundStyle(EchoColor.fg3)
                        }
                        Spacer()
                        if step == 0 {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) { step = 1 }
                            } label: {
                                Text("下一步")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 112, height: 38)
                                    .background(
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(enabledCount == 0 ? EchoColor.fg3.opacity(0.35) : EchoCanvasStyle.brand)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(enabledCount == 0)
                        } else {
                            HStack(spacing: 18) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) { step = 0 }
                                } label: {
                                    Text("上一步")
                                        .font(.system(size: 13.5, weight: .medium))
                                        .foregroundStyle(EchoColor.fg2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    EchoOnboarding.askAccess()
                                    done()
                                } label: {
                                    Text("开始使用")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(Color.white)
                                        .frame(width: 116, height: 38)
                                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(EchoCanvasStyle.brand))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(width: 440)
                    .padding(.top, 38)

                    // 底部核心亮点：与主区保持宽裕留白
                    EchoHighlightsStrip()
                        .padding(.top, 40)
                }

                // 光学居中：底部留白略大于顶部
                Spacer(minLength: 24).frame(maxHeight: .infinity)
                Spacer(minLength: 10).frame(maxHeight: 28)
            }
        }
        .frame(minWidth: 780, minHeight: 600)
    }

    // MARK: 第 1 步：备份来源与位置（零外框、零分割线）

    private var pageSources: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 组 1：备份来源
            Text("备份来源")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EchoColor.fg3)
                .padding(.bottom, 10)

            VStack(spacing: 4) {
                ForEach(EchoProviders.all, id: \.source) { p in
                    EchoSourceRow(provider: p) {
                        enabledCount = EchoProviders.all.filter(\.backupEnabled).count
                    }
                }
            }

            // 组间宽留白（32pt）自然分隔两组信息
            Text("备份位置")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EchoColor.fg3)
                .padding(.top, 32)
                .padding(.bottom, 10)

            HStack(spacing: 12) {
                Image(systemName: backupRoot.contains("com~apple~CloudDocs") ? "icloud" : "folder")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(EchoCanvasStyle.brandDot)
                    .frame(width: 24, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(friendlyBackupName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(EchoColor.fg)
                    Text((backupRoot as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 12))
                        .foregroundStyle(EchoColor.fg3)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 12)
                Button { pickBackupRoot() } label: {
                    Text("更改…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(EchoCanvasStyle.brandDot)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 第 2 步：自动清理与运行偏好（零外框、零分割线）

    private var pagePreferences: some View {
        let anyClean = autoDeleteClaude || autoDeleteCodex
        return VStack(alignment: .leading, spacing: 0) {
            // 组 1：自动清理
            VStack(alignment: .leading, spacing: 3) {
                Text("自动清理非活跃原会话")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(EchoColor.fg3)
                Text("仅清理已完整备份的旧会话并移至废纸篓，需要续聊时可一键恢复")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoColor.fg3.opacity(0.85))
            }
            .padding(.bottom, 12)

            VStack(spacing: 6) {
                cleanRow(source: .claude, title: "Claude Code", isOn: $autoDeleteClaude)
                cleanRow(source: .codex, title: "Codex", isOn: $autoDeleteCodex)

                HStack {
                    Text("非活跃期限")
                        .font(.system(size: 13))
                        .foregroundStyle(anyClean ? EchoColor.fg2 : EchoColor.fg3)
                        .padding(.leading, 32)
                    Spacer()
                    EchoInlineChoice(
                        options: [(30, "30 天"), (60, "60 天"), (90, "90 天"), (180, "180 天")],
                        selection: Binding(get: { autoDeleteDays }, set: { autoDeleteDays = $0; autoDeleteCodexDays = $0 })
                    )
                    .opacity(anyClean ? 1 : 0.42)
                    .disabled(!anyClean)
                }
                .padding(.vertical, 6)
            }

            // 组间宽留白（30pt）自然分隔
            Text("后台运行")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EchoColor.fg3)
                .padding(.top, 30)
                .padding(.bottom, 12)

            VStack(spacing: 12) {
                HStack {
                    Text("备份频率")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(EchoColor.fg)
                    Spacer()
                    EchoInlineChoice(
                        options: [(1, "每小时"), (6, "每 6 小时"), (24, "每天")],
                        selection: $backupHours
                    )
                }

                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("开机自动备份")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(EchoColor.fg)
                        Text("登录系统后在菜单栏静默运行，持续保存新对话")
                            .font(.system(size: 12))
                            .foregroundStyle(EchoColor.fg3)
                    }
                    Spacer()
                    EchoPillToggle(isOn: $wantLogin)
                }
            }
        }
    }

    private func cleanRow(source: EchoSource, title: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            if let img = EchoSettingsStyle.appIcon(source) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
            }
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(EchoColor.fg)
            Spacer()
            EchoPillToggle(isOn: isOn)
        }
        .padding(.vertical, 6)
    }

    private func pickBackupRoot() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = EchoPrefs.backupRoot
        guard p.runModal() == .OK, let picked = p.url else { return }
        let u = EchoLayout.sharedRoot(picked)
        EchoPrefs.backupRoot = u
        backupRoot = u.path
    }
}

/// 紧凑品牌色开关
private struct EchoPillToggle: View {
    @Binding var isOn: Bool
    private let trackOff = EchoColor.dyn(0xdce0e5, 0x353942)

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(isOn ? EchoCanvasStyle.brand : trackOff)
                    .frame(width: 36, height: 20)
                Circle()
                    .fill(Color.white)
                    .frame(width: 16, height: 16)
                    .padding(2)
            }
        }
        .buttonStyle(.plain)
    }
}

/// 无框行内选项组（纯文字 + 选中态轻青胶囊，零灰槽、零边框）
private struct EchoInlineChoice: View {
    let options: [(Int, String)]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.0) { val, label in
                let active = selection == val
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) { selection = val }
                } label: {
                    Text(label)
                        .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? EchoCanvasStyle.brandDot : EchoColor.fg2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? EchoCanvasStyle.brandSoft : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// 第 1 步无框来源行（严格左对齐图标与名称、右对齐勾选状态）
private struct EchoSourceRow: View {
    let provider: any EchoProvider
    let onChange: () -> Void
    @AppStorage private var on: Bool

    init(provider: any EchoProvider, onChange: @escaping () -> Void) {
        self.provider = provider
        self.onChange = onChange
        _on = AppStorage(wrappedValue: true, provider.backupPrefKey)
    }

    var body: some View {
        let installed = provider.isInstalled
        Button {
            on.toggle()
            onChange()
        } label: {
            HStack(spacing: 12) {
                if let img = EchoSettingsStyle.appIcon(provider.source) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 24, height: 24)
                        .opacity(installed && on ? 1 : 0.42)
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(provider.display.title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(installed && on ? EchoColor.fg : EchoColor.fg2)
                    Text(installed ? "已就绪" : "未安装")
                        .font(.system(size: 12))
                        .foregroundStyle(EchoColor.fg3)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(on ? EchoCanvasStyle.brandDot : EchoColor.fg3.opacity(0.32))
            }
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 全画布首次启动准备进度页（纯白/纯炭画布，无外框、无分割线）

struct EchoLaunchProgressView: View {
    @EnvironmentObject var state: EchoState
    let onEnter: () -> Void
    @State private var entered = false

    private var stageStep: Int {
        switch state.launchStage {
        case .idle, .scanning: return 0
        case .backingUp: return 1
        case .indexing, .buildingOverview: return 2
        case .ready: return 3
        }
    }

    var body: some View {
        ZStack {
            EchoCanvasStyle.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                ZStack { EchoWindowDrag() }.frame(height: 36)

                Spacer(minLength: 20).frame(maxHeight: .infinity)

                VStack(spacing: 0) {
                    EchoBrandMark(height: 36)

                    Text("正在准备你的回响")
                        .font(.system(size: 25, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(EchoColor.fg)
                        .padding(.top, 20)

                    // 行内三步阶段指示
                    HStack(spacing: 12) {
                        stageItem("扫描来源", idx: 0)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(EchoColor.fg3.opacity(0.4))
                        stageItem("备份与精简", idx: 1)
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(EchoColor.fg3.opacity(0.4))
                        stageItem("建立索引", idx: 2)
                    }
                    .padding(.top, 18)

                    // 极细确定进度条
                    GeometryReader { geo in
                        let ratio = max(0.04, min(1.0, state.launchProgress))
                        ZStack(alignment: .leading) {
                            Capsule().fill(EchoCanvasStyle.track)
                            Capsule()
                                .fill(EchoCanvasStyle.brandDot)
                                .frame(width: max(12, geo.size.width * ratio))
                                .animation(.easeOut(duration: 0.28), value: state.launchProgress)
                        }
                    }
                    .frame(width: 340, height: 4.5)
                    .padding(.top, 30)

                    VStack(spacing: 5) {
                        Text(state.launchTitle)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(EchoColor.fg)
                        Text("\(Int((state.launchProgress * 100).rounded()))% · \(state.launchDetail)")
                            .font(.system(size: 12.5).monospacedDigit())
                            .foregroundStyle(EchoColor.fg3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.top, 18)
                    .frame(height: 44)

                    // 无框纯文字轻操作
                    Button { triggerEnter() } label: {
                        Text("后台继续，先进入")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(EchoCanvasStyle.brandDot)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 24)

                    EchoHighlightsStrip()
                        .padding(.top, 44)
                }

                Spacer(minLength: 24).frame(maxHeight: .infinity)
                Spacer(minLength: 10).frame(maxHeight: 28)
            }
        }
        .frame(minWidth: 780, minHeight: 600)
        .onChange(of: state.launchStage) { _, stage in
            if stage == .ready {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { triggerEnter() }
            }
        }
    }

    private func stageItem(_ label: String, idx: Int) -> some View {
        let done = stageStep > idx
        let active = stageStep == idx
        return HStack(spacing: 5) {
            if done {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EchoCanvasStyle.brandDot)
            } else {
                Circle()
                    .fill(active ? EchoCanvasStyle.brandDot : EchoColor.fg3.opacity(0.32))
                    .frame(width: active ? 6 : 5, height: active ? 6 : 5)
            }
            Text(label)
                .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                .foregroundStyle(active ? EchoColor.fg : (done ? EchoColor.fg2 : EchoColor.fg3))
        }
    }

    private func triggerEnter() {
        guard !entered else { return }
        entered = true
        onEnter()
    }
}
