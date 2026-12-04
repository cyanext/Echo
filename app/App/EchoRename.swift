// 改名：写回原会话，在 ~/.claude 里的会话文件末尾追加一行 custom-title（和 Claude Code 自己 /rename 一样），已有的行一行不动；
// 会话目录里有 custom-title.json 时一并改。只能改本机的会话。
import Foundation

enum EchoRename {
    /// 本机会话的原文件（~/.claude 或 ~/.codex 里）；另一台电脑的会话、原文件已被删的返回 nil。
    /// Codex 的可能还在 sessions/年/月/日/，也可能被压成 .zst、挪进 archived_sessions/
    static func originalURL(for s: EchoSession) -> URL? {
        guard s.computer == EchoPrefs.computerName else { return nil }
        let fm = FileManager.default
        switch s.app {
        case .codex:
            let name = s.url.lastPathComponent, day = s.url.deletingLastPathComponent().pathComponents.suffix(3).joined(separator: "/")
            return ["sessions/\(day)/\(name)", "sessions/\(day)/\(name).zst", "archived_sessions/\(name)", "archived_sessions/\(name).zst"]
                .map { s.app.origin.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
        case .claude:
            let u = s.app.origin.appendingPathComponent(s.url.deletingLastPathComponent().lastPathComponent).appendingPathComponent(s.url.lastPathComponent)
            return fm.fileExists(atPath: u.path) ? u : nil
        }
    }

    /// 2 分钟内还在写的会话：Claude Code 可能再写一次旧标题，把名字改回去
    /// 每次现查修改时间：URL 会记住上次读到的值，名单里的 URL 过一阵再问拿到的还是旧的
    static func isActive(_ url: URL) -> Bool {
        let m = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return m.map { Date().timeIntervalSince($0) < 120 } ?? false
    }

    /// 追加一行 custom-title。文件末尾不是换行（Claude Code 正写到一半）时不写，报错让用户稍后再试
    static func appendTitle(to url: URL, sessionId: String, title: String) throws {
        let t = title.trimmed
        guard !t.isEmpty else { return }
        // 用追加方式打开、一次写完：系统保证这一行落在当时的文件末尾。先找末尾再写是两步，Claude Code 正好在中间写了一行的话会被盖住开头
        let fd = open(url.path, O_RDWR | O_APPEND)
        guard fd >= 0 else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        defer { close(fd) }
        let end = lseek(fd, 0, SEEK_END)
        if end > 0 {
            var last: UInt8 = 0
            guard pread(fd, &last, 1, end - 1) == 1, last == 0x0A else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "会话正在写入，稍后再试"])
            }
        }
        let line = Array("{\"type\":\"custom-title\",\"customTitle\":\(jsonString(t)),\"sessionId\":\(jsonString(sessionId))}\n".utf8)
        guard write(fd, line, line.count) == line.count else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "没有写完，请再试一次"])
        }
        // 会话目录里的 custom-title.json 是同一个名字的副本，有才改
        let side = url.deletingPathExtension().appendingPathComponent("custom-title.json")
        if FileManager.default.fileExists(atPath: side.path) {
            try Data("{\"customTitle\":\(jsonString(t))}".utf8).write(to: side, options: .atomic)
        }
    }

    static func jsonString(_ s: String) -> String {
        let d = try! JSONSerialization.data(withJSONObject: [s], options: [.withoutEscapingSlashes])
        return String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
    }
}
