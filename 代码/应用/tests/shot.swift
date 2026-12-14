// 离屏截界面（不弹窗口、不装应用）：只在 tests/shot.sh 里和带界面的文件一起编译（-D SHOT），回归测试不编界面
import AppKit
import SwiftUI

extension EchoTests {
    @MainActor static func shot(_ what: String, to out: URL, dark: Bool, wait: Double) throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let view: AnyView
        switch what {
        case "settings-general": view = AnyView(EchoSettingsView(start: .general))
        case "browser":   // 浏览窗口：读 ECHO_SHOT_ROOT 这个备份目录；ECHO_SHOT_MENU=computer、app 时展开那个筛选菜单
            UserDefaults.standard.set(ProcessInfo.processInfo.environment["ECHO_SHOT_APP"] ?? "", forKey: "filterApp")   // 先选好的应用筛选
            EchoState.shared.sessions = EchoLibrary.scan(backupRoot: URL(fileURLWithPath: ProcessInfo.processInfo.environment["ECHO_SHOT_ROOT"] ?? "/tmp"))
            EchoState.shared.lastSuccess = Date(timeIntervalSinceNow: -600)   // 底部写「10 分钟前备份」
            if ProcessInfo.processInfo.environment["ECHO_SHOT_TRASH"] != nil {   // 左栏换成最近删除：拿前 5 个会话当删掉的
                EchoState.shared.recent = EchoState.shared.sessions.prefix(5).enumerated().map { i, s in
                    EchoTrashed(s, undo: .init(moves: [], record: nil, entries: [:]), at: Date(timeIntervalSinceNow: -Double(i) * 50_000 - 600))
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { EchoState.shared.showTrash += 1 }
            }
            if let id = ProcessInfo.processInfo.environment["ECHO_SHOT_OPEN"] {   // 打开这个会话（左栏显示选中）
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { EchoState.shared.openSessionID = id }
            }
            let env = ProcessInfo.processInfo.environment   // 窗口大小，默认 1100×720
            view = AnyView(EchoBrowserView().environmentObject(EchoState.shared).frame(width: Double(env["ECHO_SHOT_W"] ?? "") ?? 1100, height: Double(env["ECHO_SHOT_H"] ?? "") ?? 720))
        case "tip":   // 悬停提示的几种样子：一行、几台电脑、文件夹已不存在、长路径折行
            view = AnyView(VStack(alignment: .leading, spacing: 16) {
                ForEach([["~/code/回响"],
                         ["~/文档/示例客户/项目 A", "来自 Mac mini、MacBook Air"],
                         ["文件夹已不存在", "~/Desktop/项目代码/旧项目", "右键「找到新位置…」把会话移过去"],
                         ["~/文档/示例客户/项目 A/02 二期项目/02 项目文档/1.地图/代码文件-录入工具"]], id: \.self) { EchoTipCard(lines: $0) }
            }.padding(24).frame(width: 420, alignment: .leading).background(EchoColor.side))
        case "menubar-icon":   // 菜单栏图标的三种样子：平常、正在备份、出了问题，放大 4 倍，浅色菜单栏上一排、深色一排
            view = AnyView(VStack(spacing: 0) {
                ForEach([false, true], id: \.self) { dark in
                    HStack(spacing: 24) {
                        ForEach(0..<3) { i in
                            Image(nsImage: EchoMenuBar.icon(phase: i == 1 ? 1 : nil, dot: i == 2)).renderingMode(.template)
                                .resizable().interpolation(.high).frame(width: 72, height: 72).foregroundStyle(dark ? .white : .black)
                        }
                    }
                    .padding(24).background(dark ? Color(white: 0.16) : Color(white: 0.93))
                }
            })
        case let x where x.hasPrefix("onboarding-"):
            view = AnyView(EchoOnboardingView(start: Int(x.dropFirst(11)) ?? 0) {}.frame(width: 1100, height: 720))
        case "launch-progress":
            EchoState.shared.launchStage = .backingUp(done: 142, total: 320)
            view = AnyView(EchoLaunchProgressView(onEnter: {}).environmentObject(EchoState.shared).frame(width: 1100, height: 720))
        default: view = AnyView(EchoSettingsView(start: .storage))
        }
        let host = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 680, height: 760), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.appearance = NSApp.appearance
        w.contentView = host
        let end = Date(timeIntervalSinceNow: wait)
        while Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1)) }
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: out)
        print("  截图 \(out.lastPathComponent)")
    }
}
