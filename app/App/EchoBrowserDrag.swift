// 浏览窗口的拖动：会话拖到目录上移动
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension EchoBrowserView {
    // MARK: 拖动：照 NAS 网站的拖放公共层（lib/dnd.js）。开始拖记下拖的是什么；拖过某行判断能不能放，只重画那一行的标记和底部提示（状态在 EchoDragState，左栏的树不跟着重画）；松开再判断一次、收掉，能放才执行

    func startDrag(_ item: EchoDragItem) {
        drag.item = item
        drag.set(nil)
        // 拖到窗口外松手时收不到放下：鼠标松开后稍等一下（让放下先处理）再清掉
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { t in
            guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
            t.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { drag.clear() }
        }
    }

    func leave(_ key: String) { if drag.hint?.key == key { drag.set(nil) } }

    /// 目录行：会话拖来是移动到这个文件夹。目录、会话都按最近用过排，不能拖动排序
    func dirHover(_ d: EchoDir) {
        guard let it = drag.item, !it.sessions.isEmpty else { drag.set(nil); return }
        drag.set(moveHint(it.sessions, to: d))
    }

    /// 会话拖到目录上能不能放：本机的会话能移动（Claude、Codex），文件夹要在本机，已在这个文件夹里的不算
    func moveHint(_ list: [EchoSession], to d: EchoDir) -> EchoDropHint {
        let name = "「\(d.name)」"
        func no(_ t: String) -> EchoDropHint { EchoDropHint(key: d.path, ok: false, text: t) }
        if EchoPath.isGroup(d.path) { return no("\(name)是分组，无法移入") }
        if let s = list.first(where: { $0.computer != EchoPrefs.computerName }) { return no("会话在 \(s.computer) 上，无法移动") }
        if list.allSatisfy({ EchoPath.real($0.projectPath) == d.path }) { return no("会话已在\(name)中") }
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: d.path, isDirectory: &isDir) || !isDir.boolValue { return no("\(name)已不存在，无法移入") }
        return EchoDropHint(key: d.path, ok: true, text: list.count > 1 ? "将 \(list.count) 个会话移动到\(name)" : "移动到\(name)")
    }

    func dropOnDir(_ d: EchoDir) -> Bool {
        defer { drag.clear() }
        guard let it = drag.item, let h = drag.hint, h.key == d.path, h.ok, !it.sessions.isEmpty else { return false }
        // 先让放下结束（拖影收回），再弹确认
        let list = it.sessions.filter { EchoPath.real($0.projectPath) != d.path }
        DispatchQueue.main.async { confirmMove(list, to: d) }
        return true
    }

    /// 拖影：名字小卡片，照 NAS 的 .ui-dnd-ghost
    func dragGhost(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).lineLimit(1).frame(maxWidth: 260, alignment: .leading)
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8).fill(EchoColor.surface).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
            .foregroundStyle(EchoColor.fg)
    }
}

/// 正在拖的会话（⌘ 点选了几个就是那几个），放到目录上是移动
struct EchoDragItem {
    var sessions: [EchoSession]
}

struct EchoDropHint: Equatable {
    var key: String
    var ok: Bool
    var text: String
}

/// 行上的放下：拖过时更新提示，松开时交给行处理
/// 照 NAS 网站 dnd.js 的 dragover：每次判断能不能放，能放是「移动」，不能放光标显示禁止（dropEffect none）
struct EchoRowDrop: DropDelegate {
    let drag: EchoDragState
    let update: (CGPoint) -> Void
    let exit: () -> Void
    let perform: () -> Bool
    func dropEntered(info: DropInfo) { update(info.location) }
    func dropUpdated(info: DropInfo) -> DropProposal? { update(info.location); return DropProposal(operation: drag.hint?.ok == true ? .move : .forbidden) }
    func dropExited(info: DropInfo) { exit() }
    func performDrop(info: DropInfo) -> Bool { perform() }
}

/// 拖动的状态单独放一个对象：只有下面几个小视图订阅它，鼠标每动一下只重画插入线、描边、提示条，左栏的树不动
@MainActor final class EchoDragState: ObservableObject {
    @Published var item: EchoDragItem?
    @Published var hint: EchoDropHint?
    func set(_ h: EchoDropHint?) { if hint != h { hint = h } }   // 一样就不发通知
    func clear() { if item != nil { item = nil }; set(nil) }
}

/// 行上的拖动标记（照 NAS 网站的拖放）：能放进的目录浅主色底加主色边，拖着的那行盖一层左栏底色变淡
struct EchoDropMark: View {
    @ObservedObject var drag: EchoDragState
    let key: String
    let dragged: (EchoDragItem) -> Bool

    var body: some View {
        ZStack {
            if let it = drag.item, dragged(it) { RoundedRectangle(cornerRadius: 8).fill(EchoColor.side.opacity(0.55)) }
            if let h = drag.hint, h.key == key, h.ok {
                RoundedRectangle(cornerRadius: 8).fill(EchoColor.sel)
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(EchoColor.accent, lineWidth: 1.5))
            }
        }
        .allowsHitTesting(false)
    }
}

/// 底部居中的提示条：深底浅字，写清松开会怎样、不能放的原因
struct EchoDropTip: View {
    @ObservedObject var drag: EchoDragState

    var body: some View {
        if drag.item != nil, let h = drag.hint, !h.text.isEmpty {
            Text(h.text).font(.system(size: 12)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 8).fill(EchoColor.fg).shadow(color: .black.opacity(0.18), radius: 6, y: 2))
                .foregroundStyle(EchoColor.surface)
                .padding(.bottom, 24)
                .allowsHitTesting(false)
        }
    }
}
