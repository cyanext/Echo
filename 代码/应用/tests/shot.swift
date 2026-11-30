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
            EchoState.shared.collections = EchoCollections.load(URL(fileURLWithPath: ProcessInfo.processInfo.environment["ECHO_SHOT_ROOT"] ?? "/tmp"))
            EchoState.shared.lastSuccess = Date(timeIntervalSinceNow: -600)   // 底部写「10 分钟前备份」
            if let id = ProcessInfo.processInfo.environment["ECHO_SHOT_OPEN"] {   // 打开这个会话（左栏显示选中）
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { EchoState.shared.openSessionID = id }
            }
            let env = ProcessInfo.processInfo.environment   // 窗口大小，默认 1100×720
            view = AnyView(EchoBrowserView().environmentObject(EchoState.shared).frame(width: Double(env["ECHO_SHOT_W"] ?? "") ?? 1100, height: Double(env["ECHO_SHOT_H"] ?? "") ?? 720))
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
        case let x where x.hasPrefix("onboarding-"): view = AnyView(EchoOnboardingView(start: Int(x.dropFirst(11)) ?? 0) {})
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
