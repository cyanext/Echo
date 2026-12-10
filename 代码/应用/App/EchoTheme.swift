// 原生外框的公共部分：颜色、左栏的行、图标按钮、拖动把手、窗口拖动区、自绘图标。
// 颜色和网页的 base.css、设计规范「颜色」一致。
import AppKit
import SwiftUI

/// 颜色照伙伴云NAS应用的 RailColor，和设计稿 设计/浏览窗口/设计稿.css 一致
enum EchoColor {
    static func dyn(_ light: UInt32, _ dark: UInt32, _ la: CGFloat = 1, _ da: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            let isDark = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let v = isDark ? dark : light
            return NSColor(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: isDark ? da : la)
        })
    }
    // 颜色令牌：界面里只引用这些名字，不写色值；和网页的 Web/base.css、overview.css 同名同值
    static let side = dyn(0xfafbfb, 0x17191c)           // 左栏纯色兜底（拖拽遮罩等复用）
    static let sideTop = dyn(0xf7f9f9, 0x1a1c20)        // 左栏微渐变起点：极轻近白 / 极轻深炭（不发绿）
    static let sideMid = dyn(0xfafbfb, 0x17191c)        // 左栏微渐变中段：纯净近白 / 中性深炭
    static let sideBot = dyn(0xfdfefe, 0x151619)        // 左栏微渐变落点：柔白 / 沉静墨底
    static var sideGradient: LinearGradient {
        LinearGradient(
            stops: [
                .init(color: sideTop, location: 0.0),
                .init(color: sideMid, location: 0.50),
                .init(color: sideBot, location: 1.0),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
    static let sideGuide = dyn(0xeceff0, 0x282b31)      // 左栏目录树的竖线：极轻中性细线
    static let sideFg = dyn(0x4b5468, 0xb4b9c5)
    static let surface = dyn(0xffffff, 0x1d1e23)
    static let fg = dyn(0x1f2329, 0xe6e8ec)
    static let fg2 = dyn(0x646a73, 0x9aa0ab)
    static let fg3 = dyn(0x8f959e, 0x6f7581)
    static let line = dyn(0xe3e5ec, 0x2c2e35)
    static let accent = dyn(0x00898a, 0x4ccaca)          // 回响主色青绿（11-21 定，和 NAS 的靛蓝分开；11-22 调亮一档，选 B）
    static let accentText = dyn(0x008081, 0x3fc0c0)      // 主色写字：深一档，浅色对白底 4.8:1（主色本身 3.8:1 偏淡），深色也收一点亮度
    static let sel = dyn(0x00898a, 0x4ccaca, 0.10, 0.16)
    static let hover = dyn(0x1f2329, 0xffffff, 0.05, 0.06)
    static let sideHover = dyn(0x1f2329, 0xffffff, 0.04, 0.06)     // 左栏行悬停、搜索框底：左栏几乎白了，浅色改成 4% 的深色（原来半透明白看不出）
    static let onSideHover = dyn(0x1f2329, 0xffffff, 0.08, 0.08)   // 左栏里小按钮（目录展开箭头）的悬停，照 NAS 网站 --bg-on-side-hover
    static let accentSoft = dyn(0x00898a, 0x4ccaca, 0.08, 0.14)
    static let onAccent = dyn(0xffffff, 0x10292a)                  // 主色实心底上的字：浅色白字，深色深字（和网页 --on-dark、--on-light 一样）
    static let chrome = dyn(0xf6f7f7, 0x232529)
    static let subtle = dyn(0xf2f4f4, 0x292e2f)
    static let card = dyn(0xf3f9f6, 0x232b29)          // 设置、首次设置的卡片底：和你的消息气泡同一个淡绿
    // 主色由浅到深的色阶（深色模式反过来，q4 最亮），和网页 overview.css 的 --q1…--q4 一致；mute 两档灰
    static let q2 = dyn(0x64c3c3, 0x006d6d)
    static let q3 = dyn(0x009fa0, 0x009a9b)
    static let q4 = dyn(0x007677, 0x5ecbcb)
    static let mute = dyn(0xd3dbdb, 0x364042)
    static let mute2 = dyn(0xe6ebeb, 0x2c3536)
    static let media = dyn(0xa9dcdc, 0x21494a)          // 存储里「图片和文件」：主色最浅一档，和保留的几类一家、又和灰色的「不备份」两类分开
    static let tipBg = dyn(0x1f2a2b, 0xe9eeee)          // 悬停提示：深底浅字，深色模式反过来（和网页 --tip-bg、--tip-fg 一样）
    static let tipFg = dyn(0xf2f5f5, 0x1c2223)
    static let good = dyn(0x12a150, 0x3ccf7e)
    static let warn = dyn(0xe08a00, 0xf0a63a)
    static let bad = dyn(0xd4383e, 0xf0686d)            // 删不能恢复的：红，和网页 --bad 一样
}

/// 左栏右边缘的拖动条，照 NAS 网站 .ui-split：平时看不见，悬停或拖动时在右边缘显示 2 宽的竖线（上下各缩 20）；
/// 用 AppKit 视图做：左栏的滚动列表和对话网页都是原生视图，叠在上面的 SwiftUI 收不到悬停；光标用光标区域，不会被网页改掉。
/// 点按区是左栏最右边 10 宽。左栏宽 200 到 420，记在本机
struct EchoResizeHandle: NSViewRepresentable {
    @Binding var width: Double

    final class V: NSView {
        var width: Binding<Double>?
        private var start: (x: CGFloat, w: Double)?
        private var hover = false { didSet { needsDisplay = true } }
        static let line = NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x3e / 255, green: 0x41 / 255, blue: 0x4a / 255, alpha: 1)
            : NSColor(srgbRed: 0xd5 / 255, green: 0xd8 / 255, blue: 0xde / 255, alpha: 1) }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }   // 窗口不在前台时第一下就能拖
        override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseEntered(with e: NSEvent) { hover = true }
        override func mouseExited(with e: NSEvent) { hover = false }
        override func mouseDown(with e: NSEvent) { start = (e.locationInWindow.x, width?.wrappedValue ?? 0); needsDisplay = true }
        override func mouseDragged(with e: NSEvent) {
            guard let s = start else { return }
            width?.wrappedValue = min(420, max(200, s.w + Double(e.locationInWindow.x - s.x)))
        }
        override func mouseUp(with e: NSEvent) { start = nil; needsDisplay = true }
        override func draw(_ dirtyRect: NSRect) {
            guard hover || start != nil, bounds.height > 40 else { return }
            Self.line.setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.maxX - 2, y: 20, width: 2, height: bounds.height - 40), xRadius: 1, yRadius: 1).fill()
        }
    }

    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) { v.width = $width }
}

/// 动效（规范「动效」，要统一）：悬停 0.12 秒；出现、消失、展开收起 0.15 秒；内容切换 0.2 秒；都是先快后慢。
/// 系统设置里开了「减少动态效果」时 SwiftUI 自己会减弱
enum EchoMotion {
    static let hover = Animation.easeOut(duration: 0.12)
    static let show = Animation.easeOut(duration: 0.15)
    static let swap = Animation.easeOut(duration: 0.2)
}

/// 左栏的行：悬停半透明白圆角底（0.12 秒渐变），选中时由调用方给白底
struct EchoRow<Content: View>: View {
    var fill: Color?
    var shadow = false
    @ViewBuilder let content: Content
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        content
            .padding(.horizontal, 10)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(fill ?? (hover ? EchoColor.sideHover : .clear))
                    .shadow(color: .black.opacity(shadow ? 0.06 : 0), radius: 1, y: 1)
                    .animation(EchoMotion.hover, value: hover)
            )
            .contentShape(Rectangle())
            .onHover { hover = $0 }
            .onTapGesture(perform: action)
    }
}

/// 回响 logo 的三根竖条（照 icon/AppIcon.svg 的比例），淡灰，由深到浅；底栏右下角的菜单按钮用
struct EchoLogoMark: View {
    var height: CGFloat = 14
    var body: some View {
        let k = height / 440, w = 100 * k
        HStack(alignment: .center, spacing: 46 * k) {
            Capsule().frame(width: w, height: 440 * k)
            Capsule().opacity(0.75).frame(width: w, height: 300 * k)
            Capsule().opacity(0.5).frame(width: w, height: 170 * k)
        }
        .foregroundStyle(EchoColor.fg3)
    }
}

/// SwiftUI 按钮点了弹原生菜单，能往上弹（SwiftUI 的 Menu 只往下弹）：按钮背后垫一个 EchoMenuAnchorView 记下位置。
/// 菜单第一次弹时才建，之后复用；能不能点由 EchoAction 的 enabled 每次弹前问
@MainActor final class EchoMenuAnchor {
    weak var view: NSView?
    private let build: @MainActor () -> [NSMenuItem]
    private var menu: NSMenu?
    init(_ build: @escaping @MainActor () -> [NSMenuItem]) { self.build = build }

    func popUp(above: Bool) {
        guard let v = view else { return }
        let m = menu ?? { let m = NSMenu(); build().forEach(m.addItem); menu = m; return m }()
        m.update()
        let gap: CGFloat = 4
        let y = v.isFlipped ? (above ? -gap - m.size.height : v.bounds.height + gap) : (above ? v.bounds.height + gap + m.size.height : -gap)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: v)
    }
}

struct EchoMenuAnchorView: NSViewRepresentable {
    let anchor: EchoMenuAnchor
    func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}

struct EchoIconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }
    private struct Styled: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var enabled
        @State private var hover = false
        var body: some View {
            configuration.label
                .foregroundStyle(EchoColor.fg)
                .opacity(enabled ? 1 : 0.4)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover || configuration.isPressed ? EchoColor.hover : .clear))
                .onHover { hover = $0 }
        }
    }
}

/// 目录展开按钮：照 NAS 网站目录树的 .tw，14 的箭头放在 22 见方的按钮里，悬停深色 8% 圆角底，展开时转 90° 朝下。
/// 排版上只占 12 宽（左右各收 5），不挤动后面的名字
struct EchoTwist: View {
    let open: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            EchoGlyph(kind: .chevron)
                .stroke(style: StrokeStyle(lineWidth: 2.2 * 14 / 24, lineCap: .round, lineJoin: .round))
                .frame(width: 14, height: 14)
                .rotationEffect(.degrees(open ? 90 : 0))
                .foregroundStyle(EchoColor.fg)
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover ? EchoColor.onSideHover : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(EchoMotion.hover, value: hover)
        .animation(EchoMotion.show, value: open)
        .padding(.horizontal, -5)
        .help(open ? "收起" : "展开")
    }
}

/// 拖窗口的区域：窗口没有标题栏，红绿灯那一行按住能拖，双击放大或还原（照伙伴云NAS应用 WindowDragArea）
struct EchoWindowDrag: NSViewRepresentable {
    final class V: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with e: NSEvent) {
            if e.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: e) }
        }
    }
    func makeNSView(context: Context) -> NSView { V() }
    func updateNSView(_ v: NSView, context: Context) {}
}

// MARK: - 线性图标

/// 和对话页（Web/app.js 的 ICON）同一套画法，24 格画、圆角端点。目录展开箭头在这里画（线宽 2.2，照 NAS 网站）
struct EchoGlyph: Shape {
    enum Kind { case chevron }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        switch kind {
        case .chevron:
            // 展开箭头：朝右，和 NAS 网站的 i-tri 一样（m10 8 4 4-4 4）
            path.move(to: p(10, 8)); path.addLine(to: p(14, 12)); path.addLine(to: p(10, 16))
        }
        return path
    }
}

/// 图标视图：按规范的大小和线宽画，颜色跟着前景色
struct EchoIcon: View {
    let kind: EchoGlyph.Kind
    var size: CGFloat = 16

    var body: some View {
        EchoGlyph(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.8 * size / 24 * 1.33, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
    }
}

/// 错位填色线性图标（Offset-Fill / 色块偏移风）：干净细线描边 + 局部小色块向右下轻微错开溢出，仅用于左栏总览、搜索、日历
struct EchoDuotoneIcon: View {
    enum Kind { case home, search, calendar }
    let kind: Kind
    var active = false
    var size: CGFloat = 16

    private func offsetFill(_ rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        switch kind {
        case .home:
            // 只填「门」这一小块，向右侧微微错开落在屋子内部，严格不溢出外框底线
            path.move(to: p(11.2, 20.2))
            path.addLine(to: p(11.2, 15.4))
            path.addQuadCurve(to: p(12.5, 14.1), control: p(11.2, 14.1))
            path.addLine(to: p(14.9, 14.1))
            path.addQuadCurve(to: p(16.2, 15.4), control: p(16.2, 14.1))
            path.addLine(to: p(16.2, 20.2))
            path.closeSubpath()
        case .search:
            // 只在镜片右下半区垫一小块偏心圆斑，严格留在镜片圆内不溢出
            path.addEllipse(in: CGRect(origin: p(8.5, 8.5), size: CGSize(width: 6.6 * k, height: 6.6 * k)))
        case .calendar:
            // 只在日历右下角填一小块圆角日期格，严格收在日历外框内部不溢出
            path.addRoundedRect(in: CGRect(origin: p(13.2, 13.4), size: CGSize(width: 6.0 * k, height: 5.8 * k)), cornerSize: CGSize(width: 1.6 * k, height: 1.6 * k))
        }
        return path
    }

    private func strokeShape(_ rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * k, y: rect.minY + y * k) }
        var path = Path()
        switch kind {
        case .home:
            path.move(to: p(4, 10.5))
            path.addLine(to: p(12, 4))
            path.addLine(to: p(20, 10.5))
            path.addLine(to: p(20, 18.8))
            path.addQuadCurve(to: p(18, 20.8), control: p(20, 20.8))
            path.addLine(to: p(6, 20.8))
            path.addQuadCurve(to: p(4, 18.8), control: p(4, 20.8))
            path.closeSubpath()
            // 门框
            path.move(to: p(9.5, 20.8)); path.addLine(to: p(9.5, 14.6))
            path.addQuadCurve(to: p(10.8, 13.3), control: p(9.5, 13.3))
            path.addLine(to: p(13.2, 13.3))
            path.addQuadCurve(to: p(14.5, 14.6), control: p(14.5, 13.3))
            path.addLine(to: p(14.5, 20.8))
        case .search:
            path.addEllipse(in: CGRect(origin: p(4.5, 4.5), size: CGSize(width: 12 * k, height: 12 * k)))
            path.move(to: p(15.0, 15.0)); path.addLine(to: p(19.5, 19.5))
        case .calendar:
            path.addRoundedRect(in: CGRect(origin: p(3.5, 5.5), size: CGSize(width: 17 * k, height: 15 * k)), cornerSize: CGSize(width: 2.5 * k, height: 2.5 * k))
            path.move(to: p(3.5, 10.2)); path.addLine(to: p(20.5, 10.2))
            path.move(to: p(8.2, 3.5)); path.addLine(to: p(8.2, 7.0))
            path.move(to: p(15.8, 3.5)); path.addLine(to: p(15.8, 7.0))
        }
        return path
    }

    var body: some View {
        Canvas { ctx, sz in
            let rect = CGRect(origin: .zero, size: sz)
            let fillColor = EchoColor.accent.opacity(active ? 0.42 : 0.30)
            let strokeColor = active ? EchoColor.accent : EchoColor.fg2
            ctx.fill(offsetFill(rect), with: .color(fillColor))
            ctx.stroke(strokeShape(rect), with: .color(strokeColor), style: StrokeStyle(lineWidth: 1.55 * size / 16, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size, height: size)
    }
}

/// 左栏右上角的筛选按钮：一个图标加小箭头，悬停有底；筛着的时候图标用主色（设计稿 设计/多应用/）
struct EchoPickButton<Icon: View>: View {
    let on: Bool
    let help: String
    var label: String? = nil          // 图标后面写的字（日期筛选写当前范围）
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                icon()
                if let label { Text(label).font(.system(size: 12)).padding(.leading, 2) }
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(on ? EchoColor.accent : EchoColor.fg2)
            .padding(.horizontal, 6).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(hover ? EchoColor.sideHover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// 筛选菜单：白底细框、圆角 10、轻阴影；一项一行（图标栏 24 宽、名字），选中的文字用主色、右边一个小勾；没有分隔线
struct EchoPickMenu: View {
    let width: CGFloat
    let items: [(id: String, icon: AnyView, title: String)]
    let selected: String
    let pick: (String) -> Void
    @State private var hover: String?
    var body: some View {
        VStack(spacing: 0) {
            ForEach(items, id: \.id) { it in
                let on = it.id == selected
                HStack(spacing: 4) {
                    it.icon.font(.system(size: 13)).foregroundStyle(on ? EchoColor.accent : EchoColor.fg3).frame(width: 24, alignment: .leading)
                    Text(it.title).font(.system(size: 13, weight: on ? .medium : .regular)).lineLimit(1)
                        .foregroundStyle(on ? EchoColor.accentText : EchoColor.fg)
                    Spacer(minLength: 8)
                    if on { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(EchoColor.accent) }
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover == it.id ? EchoColor.onSideHover : .clear))
                .contentShape(Rectangle())
                .onHover { hover = $0 ? it.id : (hover == it.id ? nil : hover) }
                .onTapGesture { pick(it.id) }
            }
        }
        .padding(4)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 10).fill(EchoColor.surface))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(EchoColor.line, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }
}

/// 应用的官方 logo：圆角方块，不画线框；WorkBuddy 整块绿底，缩到 86% 和另两家视觉一样大（设计规范「应用图标」）
/// 主题：设置里的 EchoPrefs.theme 套到整个应用（左栏、设置和网页一起变：网页的深色跟着窗口的外观走）
enum EchoTheme {
    static func apply() {
        NSApp.appearance = EchoPrefs.theme == "light" ? NSAppearance(named: .aqua) : EchoPrefs.theme == "dark" ? NSAppearance(named: .darkAqua) : nil
    }
}

struct EchoAppLogo: View {
    let image: NSImage
    let size: CGFloat
    var scale: CGFloat = 1
    var body: some View {
        Image(nsImage: image).resizable().frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22))
            .scaleEffect(scale)
    }
}

// MARK: 悬停提示

/// 自绘的悬停提示（代替系统 .help，照网页的 .ui-tip）：深底浅字圆角 8，最宽 320，多行时第一行加粗、后面几行淡一点。
/// 停 0.5 秒出现在鼠标上方，上面放不下放下方；刚收起又移到下一行时马上出。点击、右键、滚动、按键都收起
extension View {
    func echoTip(_ lines: @escaping () -> [String]) -> some View {
        onHover { $0 ? EchoTip.shared.schedule(lines()) : EchoTip.shared.hide() }
    }
}

struct EchoTipCard: View {
    let lines: [String]
    init(lines: [String]) { self.lines = lines.enumerated().map { EchoTipCard.wrap($1, bold: $0 == 0 && lines.count > 1) } }

    static func font(_ bold: Bool) -> NSFont { NSFont.systemFont(ofSize: 12, weight: bold ? .semibold : .regular) }

    /// 路径太长时在「/」后面换行，不把一级文件夹的名字拆到两行
    static func wrap(_ t: String, bold: Bool) -> String {
        let f = font(bold), room: CGFloat = 300
        func w(_ x: String) -> CGFloat { (x as NSString).size(withAttributes: [.font: f]).width }
        guard t.contains("/"), w(t) > room else { return t }
        var rows: [String] = [], cur = ""
        for (i, seg) in t.split(separator: "/", omittingEmptySubsequences: false).enumerated() {
            let piece = (i == 0 ? "" : "/") + seg
            if !cur.isEmpty, w(cur + piece) > room { rows.append(cur); cur = String(piece) } else { cur += piece }
        }
        rows.append(cur)
        return rows.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(lines.indices, id: \.self) { i in
                let head = i == 0 && lines.count > 1
                Text(lines[i]).font(.system(size: 12, weight: head ? .semibold : .regular))
                    .foregroundStyle(EchoColor.tipFg.opacity(i == 0 ? 1 : 0.72))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(width: EchoTipCard.width(lines), alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(EchoColor.tipBg))
    }

    /// 宽度：最长一行的宽，最宽 320（长路径折行）
    static func width(_ lines: [String]) -> CGFloat {
        let w = lines.enumerated().flatMap { i, t in
            t.split(separator: "\n").map { (String($0) as NSString).size(withAttributes: [.font: font(i == 0 && lines.count > 1)]).width }
        }.max() ?? 0
        return min(ceil(w) + 21, 320)
    }
}

@MainActor final class EchoTip {
    static let shared = EchoTip()
    private var panel: NSPanel?
    private var work: DispatchWorkItem?
    private var monitor: Any?
    private var hiddenAt = Date.distantPast

    func schedule(_ lines: [String]) {
        work?.cancel()
        guard !lines.isEmpty else { hide(); return }
        let warm = panel?.isVisible == true || Date().timeIntervalSince(hiddenAt) < 0.4
        let w = DispatchWorkItem { [weak self] in self?.show(lines) }
        work = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (warm ? 0.05 : 0.5), execute: w)
    }

    func hide() {
        work?.cancel(); work = nil
        if panel?.isVisible == true { panel?.orderOut(nil); hiddenAt = Date() }
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
    }

    private func show(_ lines: [String]) {
        guard NSApp.isActive else { return }
        let p = panel ?? {
            let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
            p.level = .popUpMenu; p.ignoresMouseEvents = true; p.hidesOnDeactivate = true
            panel = p
            return p
        }()
        p.appearance = NSApp.keyWindow?.effectiveAppearance ?? NSApp.effectiveAppearance
        let host = NSHostingView(rootView: EchoTipCard(lines: lines))
        let size = host.fittingSize
        p.contentView = host
        let m = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(m) } ?? NSScreen.main)?.visibleFrame ?? .zero
        var y = m.y + 12                                                   // 鼠标上方
        if y + size.height > screen.maxY { y = m.y - 22 - size.height }   // 上面放不下：鼠标下方
        let x = min(max(m.x - 14, screen.minX + 4), screen.maxX - size.width - 4)
        p.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        p.orderFront(nil)
        p.invalidateShadow()
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { e in
                MainActor.assumeIsolated { EchoTip.shared.hide() }; return e
            }
        }
    }
}
