// 回归测试：备份、改名、删除、移动、ech、总览这些规则（test --rules），瘦身和消息显示对照预期文件（test --expect）。
// 由 tests/run.sh 编译运行
// 手动验收全量备份：test --backup <临时目录>（把本机会话备份到临时目录，跑两遍看耗时）
import Foundation

@main
enum EchoTests {
    static var failed = 0, checks = 0

    /// 一条断言：没过时写出在第几行
    static func check(_ ok: Bool, _ what: @autoclosure () -> String, line: UInt = #line) {
        checks += 1
        if !ok { failed += 1; print("  ✗ 第 \(line) 行：\(what())") }
    }

    /// 各组规则测试，按名字能只跑几组（test --rules <假会话> [组名…]）；一组中途抛错只记这一组失败，后面的照跑
    static func groups(fixture: URL) -> [(String, () throws -> Void)] {
        [("备份规则", { rules() }), ("改名删除移动", { try renameTest(fixture: fixture) }), ("总览统计", { try statsTest() }),
         ("提交挂会话", { try commitMatchTest() }), ("时间解析", { timeTest() }), ("清理", { try cleanTest() }), ("备份布局", { try layoutTest() }),
         ("备份位置", { try backupRootTest() }), ("目录路径", { try pathTest() }), ("ech mv 软链", { try mvLinkTest() }), ("ech", { try echTest() }),
         ("ech list", { try listTest() }), ("提交记录进备份", { try gitLogTest() }), ("上次备份之后的新内容", { try pendingTest() }), ("写操作的保护", { try guardTest() }),
         ("移动 Codex 会话", { try codexMoveTest() }), ("Codex 备份", { try codexBackupTest() }), ("自动删除", { try autoDeleteTest() }),
         ("改 Claude 设置", { try claudeSettingsTest() }), ("检查更新和默认位置", { try updateTest() }), ("空会话", { try emptySessionTest() }),
         ("菜单栏", { menuBarTest() }), ("恢复命令", { resumeTest() }), ("同步到本机", { try restoreTest() }), ("交给另一台电脑", { try handoffTest() }),
         ("几台电脑上的同一个会话", { mergeTest() }), ("图片和文件", { try mediaTest() }), ("iCloud 云端", { try cloudTest() }),
         ("打开窗口", { try openTest() }), ("记忆跟着移动", { try memoryMoveTest() }), ("只处理新增的行", { try appendTest(fixture: fixture) }),
         ("共享索引", { try sharedTest(fixture: fixture) }), ("Antigravity", { try antigravityTest(fixture: fixture) }),
         ("供应商架构", { try providerArchitectureTest(fixture: fixture) })]
    }

    static func main() throws {
        setvbuf(stdout, nil, _IONBF, 0)   // 不攒着输出：中途崩了也看得到崩之前哪些断言没过
        let a = CommandLine.arguments
        // 测试用自己的设置（EchoPrefs 在 TEST 下是单独的一份），每次从空的开始：备份位置指到缓存目录里一个空文件夹，电脑名固定
        EchoPrefs.resetForTests(root: EchoLibrary.supportDir.appendingPathComponent("空的备份"), computer: "测试机")
        // 截图、整理演示数据时把本机当成这台电脑（总览只统计本机会话所在文件夹的提交）
        if let c = ProcessInfo.processInfo.environment["ECHO_SHOT_COMPUTER"] { EchoPrefs.computerName = c }
        if a.count >= 2, a[1] == "--shot", let r = ProcessInfo.processInfo.environment["ECHO_SHOT_ROOT"] { EchoPrefs.backupRoot = URL(fileURLWithPath: r) }   // 设置页截图读这个备份目录
        if a.count >= 2, a[1] == "--ech" {   // 对着 ECHO_SHOT_ROOT 这个备份目录跑 ech 命令（README 里的示例输出），索引在测试用的临时目录
            if let r = ProcessInfo.processInfo.environment["ECHO_SHOT_ROOT"] { EchoPrefs.backupRoot = URL(fileURLWithPath: r) }
            exit(EchoCLI.main(Array(a.dropFirst(2))))
        }
        if a.count >= 3, a[1] == "--rules" {
            let only = Set(a.dropFirst(3))
            let all = groups(fixture: URL(fileURLWithPath: a[2]))
            if let bad = only.first(where: { n in !all.contains { $0.0 == n } }) { print("没有「\(bad)」这一组：" + all.map(\.0).joined(separator: "、")); exit(2) }
            for (name, body) in all where only.isEmpty || only.contains(name) {
                let c0 = checks, f0 = failed, t0 = Date()
                do { try body() } catch { failed += 1; print("  ✗ \(name) 中途出错：\(error)") }
                print(String(format: "  %@ %d 项%@  %.1f 秒", name, checks - c0, failed > f0 ? "，失败 \(failed - f0) 项" : "", Date().timeIntervalSince(t0)))
            }
        }
        else if a.count == 4, a[1] == "--overview" {   // 手动排查：按应用的方式整理总览数据，写到文件，看用了多久
            let t0 = Date()
            let list = EchoLibrary.scan(backupRoot: URL(fileURLWithPath: a[2]))
            let t1 = Date()
            let data = EchoStats.build(list, deleted: EchoDeleted.loadAll(URL(fileURLWithPath: a[2])))
            try data.write(to: URL(fileURLWithPath: a[3]))
            print(String(format: "  %d 个会话，扫列表 %.1f 秒，整理总览 %.1f 秒，%d KB", list.count, t1.timeIntervalSince(t0), Date().timeIntervalSince(t1), data.count / 1024))
        }
        else if a.count >= 5, a[1] == "--record-deleted" {   // 补记已删除统计：test --record-deleted <电脑备份目录> <删除时间 ISO> <会话.jsonl…>
            let dir = URL(fileURLWithPath: a[2]), when = EchoTime.parse(a[3]) ?? Date()
            var out: [EchoDeletedSession] = []
            for f in a.dropFirst(4) {
                let u = URL(fileURLWithPath: f), m = try EchoSessionScan.read(u)
                let s = EchoSession(url: u, sessionId: String(u.lastPathComponent.dropLast(6)), computer: dir.lastPathComponent, size: 0, meta: m)
                let r = try EchoDeleted.make(s, at: when)
                print("  \(r.sid.prefix(8))  \(r.t)  \(r.cwd)  \(r.days.count) 天")
                out.append(r)
            }
            try EchoDeleted.add(out, dir)
        }
        else if a.count == 3, a[1] == "--prices" {   // 手动排查：解析一份 LiteLLM 价格表，列出留下的模型
            let m = EchoPrices.parse(try Data(contentsOf: URL(fileURLWithPath: a[2])))
            print("  留下 \(m.count) 个模型")
            for k in m.keys.sorted() where ["gpt-6.1-sol", "gpt-5.5", "claude-opus-5-5", "claude-sonnet-5-5", "glm-5.2", "kimi-k3", "hy3"].contains(k) { print("  \(k)：\(m[k]!)") }
        }
        else if a.count == 3, a[1] == "--cat" {   // 按行读一个文件原样写到标准输出（.zst 边读边解压），和 zstd -dc 比对
            let out = FileHandle.standardOutput
            try EchoLines.each(URL(fileURLWithPath: a[2])) { l in autoreleasepool { out.write(Data(buffer: l)) } }
        }
        else if a.count == 3, a[1] == "--backup" { try backup(URL(fileURLWithPath: a[2])) }
        else if a.count == 3, a[1] == "--backup-codex" {   // 手动验收：本机 Codex 会话全量备份到 <目录>（不是电脑目录，是 codex 这一级），跑两遍
            for n in 1...2 {
                let r = try EchoBackup.run(items: EchoBackup.codexItems(EchoBackup.codexSource), computerDir: URL(fileURLWithPath: a[2]))
                print(String(format: "  第 %d 遍：%d 个文件，写入 %d，跳过 %d，失败 %d，%.0fMB → %.0fMB，%.1f 秒",
                             n, r.total, r.copied, r.skipped, r.failures.count, Double(r.bytesIn) / 1e6, Double(r.bytesOut) / 1e6, r.seconds))
                for f in r.failures.prefix(5) { print("    \(f.path)：\(f.message)") }
            }
        }
        else if a.count == 3, a[1] == "--time" { try timeExport(URL(fileURLWithPath: a[2])) }
        else if a.count == 3, a[1] == "--clean-estimate" {   // 手动排查：按默认保留期限估算一台电脑的备份能释放多少（只算不改）
            let t0 = Date()
            let r = try EchoClean.run(computerDir: URL(fileURLWithPath: a[2]), policy: EchoPolicy(), dryRun: true)
            print(String(format: "  %d 个文件，%.0fMB → %.0fMB，%.1f 秒", r.files, Double(r.bytesBefore) / 1e6, Double(r.bytesAfter) / 1e6, Date().timeIntervalSince(t0)))
        }
        else if a.count == 3, a[1] == "--clean-run" {   // 发版前验收：对一份备份的副本（别对真的）按默认期限真清理一遍，规则变了全部重过（和升级后第一次清理一样）
            let t0 = Date(), dir = URL(fileURLWithPath: a[2])
            var trashed: [String] = []
            let r = try EchoClean.run(computerDir: dir, policy: EchoPolicy(), force: true, remove: { u in
                trashed.append(String(u.path.dropFirst(dir.path.count + 1)))
                let to = dir.deletingLastPathComponent().appendingPathComponent("清理移走的").appendingPathComponent(UUID().uuidString + "-" + u.lastPathComponent)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: u, to: to); return to
            })
            print(String(format: "  %d 个文件，重写或移走 %d 个，%.0fMB → %.0fMB，失败 %d，%.1f 秒", r.files, r.rewritten, Double(r.bytesBefore) / 1e6, Double(r.bytesAfter) / 1e6, r.failures.count, Date().timeIntervalSince(t0)))
            let tool = trashed.filter { EchoBackupRule.isToolText($0) }
            print("  移走的旧文件 \(trashed.count) 个，其中到期的工具输出文本 \(tool.count) 个")
            for f in r.failures.prefix(5) { print("    失败 \(f.path)：\(f.message)") }
        }
        else if a.count == 5, a[1] == "--update-pick" {   // 发版前验收：拿真实的发版列表（gh api repos/cyanext/Echo/releases）看从某一版升级会先停在哪：test --update-pick <列表.json> <当前版本> <转换做到第几步>
            let list = EchoRelease.releases(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: a[2])))) ?? []
            let p = EchoRelease.pick(list, current: a[3], done: Int(a[4]) ?? 0)
            print("  \(list.count) 个发版；从 \(a[3])（转换做到第 \(a[4]) 步）：" + (p.map { "先到 \($0.next?.ver ?? "先不升")，最新 \($0.latest.ver)" } ?? "已是最新"))
        }
        else if a.count == 4, a[1] == "--autodelete-preview" {   // 手动排查：按期限列出会被自动删除的会话（只列不删）：test --autodelete-preview <电脑备份目录> <天数>
            let list = EchoAutoDelete.candidates(source: EchoBackup.source, computerDir: URL(fileURLWithPath: a[2]), days: Int(a[3]) ?? 30)
            for c in list { print(String(format: "  %@  %.1fMB", c.rel, Double(c.bytes) / 1e6)) }
            print(String(format: "  共 %d 个，%.0fMB", list.count, Double(list.reduce(0) { $0 + $1.bytes }) / 1e6))
        }
        else if a.count >= 4, a[1] == "--shot" {   // 离屏截图界面，不弹窗口：test --shot <settings-general|settings-storage|onboarding-N> <输出.png> [dark] [等几秒]
            #if SHOT
            try MainActor.assumeIsolated { try shot(a[2], to: URL(fileURLWithPath: a[3]), dark: a.contains("dark"), wait: Double(a.last!) ?? 3) }
            #else
            print("截图要带界面编译：zsh 代码/应用/tests/shot.sh " + a.dropFirst(2).joined(separator: " "))
            #endif
        }
        else if a.count == 4, a[1] == "--slim" {   // 手动排查：按默认保留期限瘦身一个文件，看用时和改了多少
            let t0 = Date()
            let s = try EchoSlim.slimFile(URL(fileURLWithPath: a[2]), to: URL(fileURLWithPath: a[3]))
            print(String(format: "  %.0fMB → %.0fMB，去掉 %d 行，改写 %d 行，%.1f 秒", Double(s.bytesIn) / 1e6, Double(s.bytesOut) / 1e6, s.droppedLines, s.changedLines, Date().timeIntervalSince(t0)))
        }
        else if a.count == 4, a[1] == "--scan" {   // 手动排查：按应用的方式扫备份目录，看某个会话在不在、归到哪
            let list = EchoLibrary.scan(backupRoot: URL(fileURLWithPath: a[2]))
            print("  扫到 \(list.count) 个会话")
            let fm = FileManager.default
            for c in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: a[2]), includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] {
                for p in EchoLayout.sessionRoots(c).flatMap({ (try? fm.contentsOfDirectory(at: $0.root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [] }) {
                    for f in (try? fm.contentsOfDirectory(at: p, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? [] where f.lastPathComponent.hasPrefix(a[3]) {
                        print("  目录里有：\(f.lastPathComponent)，扩展名 \(f.pathExtension)，属性 \(String(describing: try? f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]).fileSize))")
                        do { let m = try EchoSessionScan.read(f); print("  读出：标题「\(m.title)」开始 \(m.start)") } catch { print("  读出错：\(error)") }
                    }
                }
            }
            for s in list where s.url.lastPathComponent.hasPrefix(a[3]) { print("  \(s.url.lastPathComponent)：标题「\(s.meta.title)」，项目 \(s.projectPath)，开始 \(s.meta.start)") }
        }
        else if a.count >= 4, a[1] == "--expect" { try expectTest(URL(fileURLWithPath: a[2]), URL(fileURLWithPath: a[3]), update: a.contains("--update")) }
        else { print("用法：test --rules <假会话> [组名…] 或 test --expect <样例目录> <预期目录> [--update]"); exit(2) }
        if failed > 0 { print("失败 \(failed) 项"); exit(1) }
    }

    /// 总览的数：我的消息只算人打的字；同一次回复拆成几行按 requestId 只算一次；AI 干活取 turn_duration；写缓存分 5 分钟和 1 小时
    /// 空会话（只有一条 /resume 这类命令，没有你的消息也没有 AI 回复）不列出、不备份
    static func emptySessionTest() throws {
        let fm = FileManager.default, t = fm.temporaryDirectory.appendingPathComponent("回响空会话-" + UUID().uuidString)
        defer { try? fm.removeItem(at: t) }
        let src = t.appendingPathComponent("projects/-tmp-p"), comp = t.appendingPathComponent("备份/电脑/claude")
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let cmd = #"{"type":"user","uuid":"u1","timestamp":"2026-11-23T03:11:00.000Z","cwd":"/tmp/p","sessionId":"e","message":{"role":"user","content":"<command-name>/resume</command-name>\n<command-message>resume</command-message>\n<command-args>dc18a693</command-args>"}}"#
        let ask = #"{"type":"user","uuid":"u2","timestamp":"2026-11-23T03:12:00.000Z","cwd":"/tmp/p","sessionId":"n","origin":{"kind":"human"},"message":{"role":"user","content":"你好"}}"#
        try (cmd + "\n").write(to: src.appendingPathComponent("e.jsonl"), atomically: true, encoding: .utf8)
        try (ask + "\n").write(to: src.appendingPathComponent("n.jsonl"), atomically: true, encoding: .utf8)
        check(try EchoSessionScan.read(src.appendingPathComponent("e.jsonl")).empty == true, "只有 /resume 的会话应算空会话")
        check(try EchoSessionScan.read(src.appendingPathComponent("n.jsonl")).empty == nil, "有你的消息的会话不算空会话")
        _ = try EchoBackup.run(items: EchoBackup.claudeItems(t.appendingPathComponent("projects")), computerDir: comp)
        check(!fm.fileExists(atPath: comp.appendingPathComponent("projects/-tmp-p/e.jsonl").path), "空会话不该备份")
        check(fm.fileExists(atPath: comp.appendingPathComponent("projects/-tmp-p/n.jsonl").path), "正常会话应备份")
        let listed = EchoLibrary.scan(backupRoot: t.appendingPathComponent("备份")).map(\.sessionId)
        check(listed == ["n"], "列表只该有正常会话，实际 \(listed)")
    }

    /// 另一台电脑的备份只在 iCloud 云端时：列表、索引、总览都先跳过不读、记进等下载；改过的先照上次的显示，下完再读新的
    static func cloudTest() throws {
        let fm = FileManager.default, t = fm.temporaryDirectory.appendingPathComponent("回响云端-" + UUID().uuidString)
        defer { try? fm.removeItem(at: t); EchoCloud.fake = [] }
        let root = t.appendingPathComponent("备份"), dir = root.appendingPathComponent("另一台/claude/projects/-tmp-p")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func ask(_ text: String) -> String { #"{"type":"user","uuid":"\#(UUID().uuidString)","timestamp":"2026-11-20T02:59:00Z","cwd":"/tmp/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# }
        func reply(_ rid: String) -> String { #"{"type":"assistant","timestamp":"2026-11-20T03:00:00Z","requestId":"\#(rid)","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":10}}}"# }
        let a = dir.appendingPathComponent("a.jsonl"), b = dir.appendingPathComponent("b.jsonl"), c = dir.appendingPathComponent("c.jsonl")
        try [ask("第一句"), reply("a1")].joined(separator: "\n").write(to: a, atomically: true, encoding: .utf8)
        try [ask("别的"), reply("b1")].joined(separator: "\n").write(to: b, atomically: true, encoding: .utf8)
        func tokens(_ d: Data) -> [String: Double] {
            let o = try! JSONSerialization.jsonObject(with: d) as! [String: Any]
            return Dictionary(uniqueKeysWithValues: (o["sessions"] as! [[String: Any]]).map { x in
                (x["id"] as! String, ((x["days"] as! [String: Any]).values.first as! [String: Any])["k"].flatMap { ($0 as! [String: [Double]])["claude-opus-5-5"]?[1] } ?? 0)
            })
        }
        var s = EchoLibrary.scan(backupRoot: root, skipCloud: true)
        check(s.sessions.count == 2 && s.waiting.isEmpty, "云端：都下载了时照常列出")
        _ = try EchoIndex.update(s)
        _ = EchoStats.build(s.sessions, skipCloud: true)
        // 另一台电脑接着聊了 a，又新开了 c，两个都还没下载
        try [ask("第一句"), reply("a1"), ask("第二句"), reply("a2")].joined(separator: "\n").write(to: a, atomically: true, encoding: .utf8)
        try [ask("新的"), reply("c1")].joined(separator: "\n").write(to: c, atomically: true, encoding: .utf8)
        let real = s.sessions[0].url.deletingLastPathComponent()   // 扫出来的是 /private/var/… 这样的真实路径
        let pa = real.appendingPathComponent("a.jsonl").path, pc = real.appendingPathComponent("c.jsonl").path
        EchoCloud.fake = [pa, pc]
        s = EchoLibrary.scan(backupRoot: root, skipCloud: true)
        check(Set(s.sessions.map(\.sessionId)) == ["a", "b"], "云端：改过的先照上次的列出，新的等下完，实际 \(s.sessions.map(\.sessionId))")
        check(Set(s.waiting) == [pa, pc], "云端：没下载的记进等下载")
        check(try EchoIndex.update(s).waiting == [pa], "云端：索引先不做改过的")
        var (data, wait) = EchoStats.build(s.sessions, skipCloud: true)
        let ida = s.sessions.first { $0.sessionId == "a" }!.id
        check(wait == [pa] && tokens(data)[ida] == 10, "云端：总览先算上次的，实际 \(wait) \(tokens(data))")
        // 下完了
        EchoCloud.fake = []
        s = EchoLibrary.scan(backupRoot: root, skipCloud: true)
        check(s.sessions.count == 3 && s.waiting.isEmpty, "云端：下完补进列表")
        check(try EchoIndex.update(s).changed == 2, "云端：下完补进索引")
        (data, wait) = EchoStats.build(s.sessions, skipCloud: true)
        check(wait.isEmpty && tokens(data)[ida] == 20, "云端：下完总览算新的，实际 \(tokens(data))")
    }

    /// 同步到本机：本机没有时写回 projects/<文件夹编码>/，同名目录一起；修改时间改成现在；记移动记录；本机已有同一个 ID 不再新写；猜本机对应的文件夹；
    /// 本机有时按对话消息的 uuid 比新旧：备份接着聊了就替换（本机这份进废纸篓），本机已包含就不动，分叉了交给用户
    static func restoreTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响恢复-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: t) }
        let backup = t.appendingPathComponent("备份/另一台/claude/projects/-Users-other-p"), source = t.appendingPathComponent("projects"), claudeDir = t.appendingPathComponent("备份/本机/claude")
        try fm.createDirectory(at: backup.appendingPathComponent("s1/subagents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let line = #"{"type":"user","uuid":"u1","sessionId":"s1","timestamp":"2026-10-01T00:00:00Z","cwd":"/Users/other/p","origin":{"kind":"human"},"message":{"role":"user","content":"旧会话"}}"# + "\n"
        try line.write(to: backup.appendingPathComponent("s1.jsonl"), atomically: true, encoding: .utf8)
        try line.write(to: backup.appendingPathComponent("s1/subagents/agent-a.jsonl"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -86400 * 60)], ofItemAtPath: backup.appendingPathComponent("s1.jsonl").path)
        let s = EchoSession(url: backup.appendingPathComponent("s1.jsonl"), sessionId: "s1", computer: "另一台", size: 1, meta: EchoSessionMeta(title: "旧会话", cwd: "/Users/other/p", start: "", end: ""))
        let dir = t.appendingPathComponent("本机项目").path
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let f = try EchoRestore.restore(s, to: dir, source: source, claudeDir: claudeDir).resolvingSymlinksInPath()
        check(f.path == source.appendingPathComponent(EchoMove.projectDirName(EchoPath.resolve(dir)) + "/s1.jsonl").path, "恢复：写到新文件夹的真实路径对应的项目目录（临时目录是 /private/var/…，和 Claude Code 起的名一样），实际 \(f.path)")
        check((try? String(contentsOf: f, encoding: .utf8)) == line, "恢复：会话内容原样写回")
        check(fm.fileExists(atPath: f.deletingPathExtension().appendingPathComponent("subagents/agent-a.jsonl").path), "恢复：同名目录（子代理）一起写回")
        let mtime = (try? fm.attributesOfItem(atPath: f.path)[.modificationDate] as? Date) ?? .distantPast
        check(Date().timeIntervalSince(mtime) < 60, "恢复：修改时间改成现在，免得马上被自动清理")
        check(EchoMoved.load(claudeDir)["s1"] == EchoPath.resolve(dir), "恢复：记移动记录，按本机文件夹显示")
        check(EchoRestore.existing("s1", source: source) != nil, "恢复：恢复后本机能找到这个会话")
        do { try EchoRestore.restore(s, to: t.path, source: source, claudeDir: claudeDir); check(false, "恢复：本机已有同一个会话时应拒绝") } catch {}
        // 猜文件夹：原路径在本机就用它；另一台电脑的主目录换成本机的
        let home = t.appendingPathComponent("home").path
        try fm.createDirectory(atPath: home + "/Projects/订单服务", withIntermediateDirectories: true)
        check(EchoRestore.guessFolder(dir, home: home, spotlight: false) == dir, "恢复：原路径在本机就用它")
        check(EchoRestore.guessFolder("/Users/other/Projects/订单服务", home: home, spotlight: false) == home + "/Projects/订单服务", "恢复：换成本机主目录后找到")
        check(EchoRestore.guessFolder("/Users/other/没有的文件夹", home: home, spotlight: false) == nil, "恢复：找不到时让用户选")
        // 比新旧：本机这份（u1）、备份接着聊了（u1 u2）、本机也接着聊了另一句（u1 u3）
        func msg(_ id: String, _ text: String) -> String {
            #"{"type":"user","uuid":"\#(id)","sessionId":"s1","timestamp":"2026-10-01T00:00:00Z","cwd":"/Users/other/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# + "\n"
        }
        func st() -> EchoRestore.State {
            guard let state = try? EchoRestore.state(s, source: source) else { check(false, "同步：两边的会话应读得出来"); return .missing }
            switch state {   // 临时目录有 /var 和 /private/var 两种写法，比之前统一
            case .missing: return .missing
            case .upToDate(let u): return .upToDate(local: u.resolvingSymlinksInPath())
            case .newer(let u, let n): return .newer(local: u.resolvingSymlinksInPath(), added: n)
            case .diverged(let u, let a, let b): return .diverged(local: u.resolvingSymlinksInPath(), mine: a, theirs: b)
            }
        }
        check(st() == .upToDate(local: f), "同步：刚写回的和备份一样，已是最新")
        try (line + msg("u2", "另一台接着聊")).write(to: s.url, atomically: true, encoding: .utf8)
        check(st() == .newer(local: f, added: 1), "同步：备份多了 1 条，算新版本，实际 \(st())")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: f.path)   // 2 分钟内写过的不换
        try EchoRestore.replace(s, local: f, open: { _ in false }, trash: { try fm.removeItem(at: $0) }, now: Date())
        check((try? String(contentsOf: f, encoding: .utf8))?.contains("另一台接着聊") == true, "同步：用新版本替换本机这份")
        check(fm.fileExists(atPath: f.deletingPathExtension().appendingPathComponent("subagents/agent-a.jsonl").path), "同步：替换时同名目录也换成备份里的")
        try (line + msg("u3", "本机也聊了")).write(to: f, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: f.path)
        check(st() == .diverged(local: f, mine: 1, theirs: 1), "同步：两边各有新内容算分叉，实际 \(st())")
        do { try EchoRestore.replace(s, local: f, open: { _ in true }, trash: { try fm.removeItem(at: $0) }); check(false, "同步：会话开着时不该替换") } catch {}
        check(fm.fileExists(atPath: f.path), "同步：没替换成时本机这份还在")

        // Codex 恢复：兼容旧版瘦身把 base_instructions 压成字符串的备份、更新 state_5.sqlite、支持归档/新旧/分叉替换
        let cxOrigin = t.appendingPathComponent("codex-origin"), cxBackups = t.appendingPathComponent("codex-db-backups")
        let cxBackupDir = t.appendingPathComponent("备份/另一台/codex/sessions/2026/11/13")
        let cxLocalBackup = t.appendingPathComponent("备份/本机/codex")
        try fm.createDirectory(at: cxOrigin, withIntermediateDirectories: true)
        try fm.createDirectory(at: cxBackupDir, withIntermediateDirectories: true)
        let cxId = "019a0000-0000-7000-8000-000000000001"
        let cxName = "rollout-2026-11-13T08-00-00-\(cxId).jsonl"
        let cxBackupFile = cxBackupDir.appendingPathComponent(cxName)
        let oldMeta = #"{"timestamp":"2026-11-13T08:00:00.000Z","type":"session_meta","payload":{"id":"\#(cxId)","timestamp":"2026-11-13T08:00:00.000Z","cwd":"/Users/other/p","originator":"codex_cli_rs","source":"cli","base_instructions":"[已清理：系统记录，原 12.3 KB]"}}"# + "\n"
        func cxMsg(_ id: String, _ ts: String, _ role: String, _ text: String) -> String {
            #"{"timestamp":"\#(ts)","type":"response_item","payload":{"type":"message","id":"\#(id)","role":"\#(role)","content":[{"type":"\#(role == "user" ? "input_text" : "output_text")","text":"\#(text)"}]}}"# + "\n"
        }
        let cxBody1 = oldMeta + cxMsg("m1", "2026-11-13T08:00:01.000Z", "user", "第一句")
        try cxBody1.write(to: cxBackupFile, atomically: true, encoding: .utf8)
        let cxDB = cxOrigin.appendingPathComponent("state_5.sqlite")
        do {
            let conn = try EchoDB(cxDB)
            try conn.exec("CREATE TABLE threads (id TEXT PRIMARY KEY, rollout_path TEXT, cwd TEXT, archived INTEGER)")
            try conn.exec("INSERT INTO threads (id, rollout_path, cwd, archived) VALUES ('\(cxId)', '/old/archived/\(cxName).zst', '/Users/other/p', 1)")
        }
        let cxSession = EchoSession(url: cxBackupFile, sessionId: cxId, computer: "另一台", size: 1, meta: EchoSessionMeta(title: "Codex 旧会话", cwd: "/Users/other/p", start: "", end: ""), app: .codex)
        check(!EchoHandoff.mustHandOff(cxSession, root: t.appendingPathComponent("备份"), me: "本机"), "Codex 跨机恢复不应被交接规则拦住")
        check((try? EchoRestore.state(cxSession, source: cxOrigin)) == .missing, "Codex 恢复前应判为缺失")
        let cxDest = try EchoCodexRestore.restore(cxSession, to: dir, origin: cxOrigin, db: cxDB, backups: cxBackups, codexDir: cxLocalBackup).resolvingSymlinksInPath()
        check(cxDest.path == cxOrigin.resolvingSymlinksInPath().appendingPathComponent("sessions/2026/11/13/\(cxName)").path, "Codex 恢复：写到 sessions/YYYY/MM/DD/，实际 \(cxDest.path)")
        let restoredFirst = (try? String(contentsOf: cxDest, encoding: .utf8))?.split(separator: "\n").first.map(String.init) ?? ""
        let firstObj = (try? JSONSerialization.jsonObject(with: Data(restoredFirst.utf8))) as? [String: Any]
        let firstPayload = firstObj?["payload"] as? [String: Any]
        check((firstPayload?["base_instructions"] as? [String: Any])?["text"] as? String == "[已清理：系统记录，原 12.3 KB]", "Codex 恢复：旧备份字符串 base_instructions 应还原成 {\"text\":...} 对象")
        check(firstPayload?["cwd"] as? String == EchoPath.resolve(dir), "Codex 恢复：第一行 cwd 应同步写入目标目录")
        let cxMtime = (try? fm.attributesOfItem(atPath: cxDest.path)[.modificationDate] as? Date) ?? .distantPast
        check(Date().timeIntervalSince(cxMtime) < 60, "Codex 恢复：修改时间应更新为现在")
        check(EchoMoved.load(cxLocalBackup)[cxId] == EchoPath.resolve(dir), "Codex 恢复：应写入移动记录")
        check(((try? fm.contentsOfDirectory(at: cxBackups, includingPropertiesForKeys: nil)) ?? []).count == 1, "Codex 恢复：修改 state_5.sqlite 前应先备份")
        do {
            let conn = try EchoDB(cxDB, readonly: true)
            var row: (String, String, Int) = ("", "", -1)
            try conn.rows("SELECT rollout_path, cwd, archived FROM threads WHERE id = ?", [cxId]) { row = ($0.text(0), $0.text(1), $0.int(2)) }
            check(URL(fileURLWithPath: row.0).resolvingSymlinksInPath().path == cxDest.path && row.1 == EchoPath.resolve(dir) && row.2 == 0, "Codex 恢复：state_5.sqlite 应更新 rollout_path、cwd 并取消归档，实际 \(row)")
        }
        // 新版瘦身应保持 base_instructions 为对象且二次瘦身幂等
        let freshMeta = #"{"timestamp":"2026-09-01T02:00:00.000Z","type":"session_meta","payload":{"id":"cx-idem","cwd":"/tmp","source":"cli","base_instructions":{"text":"You are Codex."}}}"# + "\n"
        let slimIn = t.appendingPathComponent("cx-slim-in.jsonl"), slimOut1 = t.appendingPathComponent("cx-slim-1.jsonl"), slimOut2 = t.appendingPathComponent("cx-slim-2.jsonl")
        try freshMeta.write(to: slimIn, atomically: true, encoding: .utf8)
        let pastPolicy = EchoPolicy(toolUse: 30, toolResult: 30, thinking: 30, system: 30, media: 30, now: EchoTime.parse("2026-12-01T00:00:00Z")!)
        _ = try EchoSlim.slimFile(slimIn, to: slimOut1, policy: pastPolicy)
        let s1 = try String(contentsOf: slimOut1, encoding: .utf8)
        check(s1.contains(#""base_instructions":{"text":"[已清理：系统记录"#), "Codex 瘦身：base_instructions 应保留 {\"text\":...} 对象，实际 \(s1)")
        let st2 = try EchoSlim.slimFile(slimOut1, to: slimOut2, policy: pastPolicy)
        check(st2.changedLines == 0 && (try? String(contentsOf: slimOut2, encoding: .utf8)) == s1, "Codex 瘦身：再次瘦身应幂等不改动")
        // Codex 新旧比对、归档替换与 2 分钟活跃保护
        check((try? EchoRestore.state(cxSession, source: cxOrigin)) == .upToDate(local: EchoRestore.existing(cxId, app: .codex, source: cxOrigin)!), "Codex 比对：刚恢复应为最新")
        try (cxBody1 + cxMsg("m2", "2026-11-13T08:01:00.000Z", "assistant", "另一台接着回")).write(to: cxBackupFile, atomically: true, encoding: .utf8)
        if case .newer(_, let added) = try EchoRestore.state(cxSession, source: cxOrigin) {
            check(added == 1, "Codex 比对：备份多 1 条应判为 newer(1)，实际 \(added)")
        } else { check(false, "Codex 比对：应判为 newer") }
        do { _ = try EchoCodexRestore.replace(cxSession, local: cxDest, origin: cxOrigin, db: cxDB, backups: cxBackups, trash: { try fm.removeItem(at: $0) }); check(false, "Codex 替换：2 分钟内活跃文件应拦截") } catch {}
        // 模拟本机是 archived_sessions 里的旧版本，替换后应回到 sessions/YYYY/MM/DD/*.jsonl 且原归档移走
        let archivedLocal = cxOrigin.appendingPathComponent("archived_sessions/\(cxName)")
        try fm.createDirectory(at: archivedLocal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: cxDest, to: archivedLocal)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: archivedLocal.path)
        let replaced = try EchoCodexRestore.replace(cxSession, local: archivedLocal, origin: cxOrigin, db: cxDB, backups: cxBackups, trash: { try fm.removeItem(at: $0) }).resolvingSymlinksInPath()
        check(replaced.path == cxDest.path && !fm.fileExists(atPath: archivedLocal.path), "Codex 替换：归档文件替换后应写回 sessions/YYYY/MM/DD/ 并移走旧归档")
        check((try? String(contentsOf: replaced, encoding: .utf8))?.contains("另一台接着回") == true, "Codex 替换：内容应更新为新版本")
        // 跨机恢复（state_5.sqlite 中无此会话记录）不应报错
        let cxId2 = "019a0000-0000-7000-8000-000000000002"
        let cxBackupFile2 = cxBackupDir.appendingPathComponent("rollout-2026-11-13T09-00-00-\(cxId2).jsonl")
        try cxBody1.replacingOccurrences(of: cxId, with: cxId2).write(to: cxBackupFile2, atomically: true, encoding: .utf8)
        let cxSession2 = EchoSession(url: cxBackupFile2, sessionId: cxId2, computer: "另一台", size: 1, meta: EchoSessionMeta(title: "跨机 Codex", cwd: "/Users/other/p", start: "", end: ""), app: .codex)
        let cxDest2 = try EchoCodexRestore.restore(cxSession2, to: dir, origin: cxOrigin, db: cxDB, backups: cxBackups, codexDir: cxLocalBackup)
        check(fm.fileExists(atPath: cxDest2.path), "Codex 跨机恢复：DB 中无记录时也应正常写回")
        // Codex 清理同步删数据库行：先备份数据库再删除 threads 记录
        let removedRows = try EchoCodexMove.removeThreads([cxId, "不存在的id"], db: cxDB, backups: cxBackups)
        check(removedRows == 1, "Codex 清理同步数据库：应删除 1 条 threads 记录，实际 \(removedRows)")
        check((try EchoCodexMove.removeThreads([cxId], db: cxDB, backups: cxBackups)) == 0, "Codex 清理同步数据库：无匹配行时不重复删")

        // Antigravity 对话库瘦身压缩备份 + 恢复 + 比对 + 替换 + 默认不开启自动清理
        let agyOrigin = t.appendingPathComponent("agy-origin"), agyBakApp = t.appendingPathComponent("备份/另一台/antigravity")
        let agyLocalBak = t.appendingPathComponent("备份/本机/antigravity")
        let agyId = "019b0000-0000-7000-8000-000000000001"
        let agyOrigDB = agyOrigin.appendingPathComponent("conversations/\(agyId).db")
        try fm.createDirectory(at: agyOrigDB.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: agyBakApp.appendingPathComponent("sessions"), withIntermediateDirectories: true)
        try fm.createDirectory(at: agyBakApp.appendingPathComponent("conversations"), withIntermediateDirectories: true)
        // 构造一个包含遥测表 + step_type=14/15/132（含大参数、大输出、二进制图片与小文本密钥）的最小合法 protobuf SQLite 库
        func pbVarint(_ v: UInt64) -> [UInt8] {
            var x = v, o: [UInt8] = []
            while true { let b = UInt8(x & 0x7F); x >>= 7; if x != 0 { o.append(b | 0x80) } else { o.append(b); return o } }
        }
        func pbBytes(_ fn: Int, _ data: [UInt8]) -> [UInt8] { pbVarint(UInt64((fn << 3) | 2)) + pbVarint(UInt64(data.count)) + data }
        func pbInt(_ fn: Int, _ v: UInt64) -> [UInt8] { pbVarint(UInt64(fn << 3)) + pbVarint(v) }
        let bigArg = String(repeating: "A", count: 6000)
        let secretSmall = "token=sk-ant-api03-abcdefghijklmnopqrstuvwxyz1234567890"
        let f5_f4 = pbBytes(1, Array("call_test_1".utf8)) + pbBytes(2, Array("write_file".utf8)) + pbBytes(3, Array("{\"k\":\"\(bigArg)\"}".utf8))
        let f5 = pbBytes(4, f5_f4)
        let f140_f1_big = pbBytes(1, Array("Content".utf8)) + pbBytes(2, Array(bigArg.utf8))
        let f140_f1_sec = pbBytes(1, Array("Note".utf8)) + pbBytes(2, Array(secretSmall.utf8))
        let f140_f2 = pbBytes(1, Array(String(repeating: "R", count: 6000).utf8)) + pbBytes(4, Array(repeating: 0xFF, count: 5000)) + pbBytes(6, Array(repeating: 0x44, count: 5000))
        let payload132 = Data(pbInt(1, 132) + pbInt(4, 3) + pbBytes(5, f5) + pbBytes(140, pbBytes(1, f140_f1_big) + pbBytes(1, f140_f1_sec) + pbBytes(2, f140_f2)))
        do {
            let conn = try EchoDB(agyOrigDB)
            try conn.exec("CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, step_payload BLOB)")
            try conn.exec("CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
            try conn.exec("CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB)")
            try conn.exec("INSERT INTO gen_metadata VALUES (0, X'01020304')")
            try conn.exec("INSERT INTO executor_metadata VALUES (0, X'05060708')")
            let ins = try conn.prepare("INSERT INTO steps (idx, step_type, step_payload) VALUES (?, ?, ?)")
            try ins.run([0, 14, Data([0x08, 0x0E])])
            try ins.run([1, 15, Data([0x08, 0x0F])])
            try ins.run([2, 132, payload132])
        }
        let agyBakZst = agyBakApp.appendingPathComponent("conversations/\(agyId).db.zst")
        try EchoAntigravityDB.slimAndCompress(from: agyOrigDB, to: agyBakZst)
        check(fm.fileExists(atPath: agyBakZst.path), "Antigravity 备份：应生成瘦身压缩后的 .db.zst")
        // 备份侧 jsonl（含 step 0, 1）
        let agyBakJsonl = agyBakApp.appendingPathComponent("sessions/\(agyId).jsonl")
        let agyJ1 = #"{"step_index":0,"type":"USER_INPUT","created_at":"2026-12-10T01:00:00Z","content":"你好"}"# + "\n"
            + #"{"step_index":1,"type":"PLANNER_RESPONSE","created_at":"2026-12-10T01:00:02Z","content":"收到"}"# + "\n"
        try agyJ1.write(to: agyBakJsonl, atomically: true, encoding: .utf8)
        let agySession = EchoSession(url: agyBakJsonl, sessionId: agyId, computer: "另一台", size: 1, meta: EchoSessionMeta(title: "AGY 恢复测试", cwd: "/Users/other/p", start: "", end: ""), app: .antigravity)
        let agyTargetOrigin = t.appendingPathComponent("agy-target-origin")
        check((try? EchoRestore.state(agySession, source: agyTargetOrigin)) == .missing, "Antigravity 恢复前应判为缺失")
        let agyRestored = try EchoAntigravityRestore.restore(agySession, to: dir, origin: agyTargetOrigin, agyDir: agyLocalBak)
        check(fm.fileExists(atPath: agyRestored.path) && EchoMoved.load(agyLocalBak)[agyId] == EchoPath.resolve(dir), "Antigravity 恢复：应写回 conversations/<id>.db 并记移动记录")
        // 校验瘦身后的 DB：遥测表清空、3 条 steps 保留、call_id 保留、大载荷已替换、原密钥已打码
        do {
            let conn = try EchoDB(agyRestored, readonly: true, create: false)
            var genCnt = -1, execCnt = -1, stepCnt = -1
            try conn.rows("SELECT count(*) FROM gen_metadata") { genCnt = $0.int(0) }
            try conn.rows("SELECT count(*) FROM executor_metadata") { execCnt = $0.int(0) }
            try conn.rows("SELECT count(*) FROM steps") { stepCnt = $0.int(0) }
            var slimBlob = Data()
            try conn.rows("SELECT step_payload FROM steps WHERE idx = 2") { slimBlob = $0.blob(0) ?? Data() }
            let slimStr = String(decoding: slimBlob, as: UTF8.self)
            check(genCnt == 0 && execCnt == 0 && stepCnt == 3, "Antigravity 瘦身 DB：应清空遥测表并保留全部 steps，实际 gen=\(genCnt) exec=\(execCnt) steps=\(stepCnt)")
            check(slimStr.contains("call_test_1") && slimStr.contains("[已清理：工具参数") && slimStr.contains("[已清理：工具结果") && !slimStr.contains(secretSmall) && slimBlob.count < 2000,
                  "Antigravity 瘦身 DB：应保留 call_id、替换大载荷、打码密钥且大幅缩小，实际 \(slimBlob.count) B")
        }
        // 新旧比对与替换保护
        check((try? EchoRestore.state(agySession, source: agyTargetOrigin)) == .upToDate(local: agyRestored), "Antigravity 比对：刚恢复应为最新")
        try (agyJ1 + #"{"step_index":3,"type":"USER_INPUT","created_at":"2026-12-10T01:02:00Z","content":"继续"}"# + "\n").write(to: agyBakJsonl, atomically: true, encoding: .utf8)
        if case .newer(_, let added) = try EchoRestore.state(agySession, source: agyTargetOrigin) {
            check(added == 1, "Antigravity 比对：备份多 1 步应判为 newer(1)，实际 \(added)")
        } else { check(false, "Antigravity 比对：应判为 newer") }
        do { _ = try EchoAntigravityRestore.replace(agySession, local: agyRestored, trash: { try fm.removeItem(at: $0) }); check(false, "Antigravity 替换：2 分钟内活跃 .db 应拦截") } catch {}
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: agyRestored.path)
        _ = try EchoAntigravityRestore.replace(agySession, local: agyRestored, trash: { try fm.removeItem(at: $0) })
        check(fm.fileExists(atPath: agyRestored.path), "Antigravity 替换：非活跃 .db 应正常替换")
        // 缺少 .db.zst 的旧备份应报错提示
        let noDBSess = EchoSession(url: agyBakApp.appendingPathComponent("sessions/missing-db.jsonl"), sessionId: "missing-db", computer: "另一台", size: 1, meta: EchoSessionMeta(title: "", cwd: "", start: "", end: ""), app: .antigravity)
        do { _ = try EchoAntigravityRestore.restore(noDBSess, to: dir, origin: agyTargetOrigin, agyDir: agyLocalBak); check(false, "Antigravity 恢复：无 .db.zst 时应提示报错") } catch {}
        // 默认不打开自动清理
        let savedAuto = EchoPrefs.store.object(forKey: "autoDelete"), savedAutoCx = EchoPrefs.store.object(forKey: "autoDeleteCodex")
        EchoPrefs.store.removeObject(forKey: "autoDelete"); EchoPrefs.store.removeObject(forKey: "autoDeleteCodex")
        check(!EchoPrefs.autoDelete && !EchoPrefs.autoDeleteCodex && !EchoPrefs.isAutoDeleteEnabled(.claude) && !EchoPrefs.isAutoDeleteEnabled(.codex), "默认设置：新装不应默认开启自动清理")
        if let savedAuto { EchoPrefs.store.set(savedAuto, forKey: "autoDelete") }
        if let savedAutoCx { EchoPrefs.store.set(savedAutoCx, forKey: "autoDeleteCodex") }
    }

    /// 交给另一台电脑：原样复制成交接副本、本机这份移走；另一台同步时用交接副本；接手后、30 天后交接副本移走；git 有没提交没推送的拦下
    static func handoffTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响接力-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: t) }
        func msg(_ id: String, _ text: String) -> String {
            #"{"type":"user","uuid":"\#(id)","sessionId":"h1","timestamp":"2026-10-01T00:00:00Z","cwd":"/Users/a/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"},"thinking":"原样的思考"}"# + "\n"
        }
        let root = t.appendingPathComponent("备份"), srcA = t.appendingPathComponent("A/projects"), srcB = t.appendingPathComponent("B/projects")
        let claudeA = root.appendingPathComponent("A/claude"), claudeB = root.appendingPathComponent("B/claude")
        let orig = srcA.appendingPathComponent("-Users-a-p/h1.jsonl")
        try fm.createDirectory(at: orig.deletingPathExtension().appendingPathComponent("subagents"), withIntermediateDirectories: true)
        let body = msg("u1", "第一句") + msg("u2", "第二句")
        try body.write(to: orig, atomically: true, encoding: .utf8)
        try "子代理".write(to: orig.deletingPathExtension().appendingPathComponent("subagents/a.jsonl"), atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: orig.path)
        // A 的精简备份（只有 u1，模拟备份落后）
        let slimA = claudeA.appendingPathComponent("projects/-Users-a-p/h1.jsonl")
        try fm.createDirectory(at: slimA.deletingLastPathComponent(), withIntermediateDirectories: true)
        try msg("u1", "第一句").write(to: slimA, atomically: true, encoding: .utf8)
        let rm: (URL) throws -> Void = { try fm.removeItem(at: $0) }
        // 没交出的不能在另一台同步：A 最近备份过时拦，A 30 天没备份过时放行，本机自己的不拦
        let sA = EchoSession(url: slimA, sessionId: "h1", computer: "A", size: 1, meta: EchoSessionMeta(title: "", cwd: "/Users/a/p", start: "", end: ""))
        let recA = claudeA.appendingPathComponent("备份记录.json")
        try EchoBackupRecord(lastSuccess: Date(timeIntervalSinceNow: -40 * 86400)).save(recA)
        check(!EchoHandoff.mustHandOff(sA, root: root, me: "B"), "接力：那台 30 天没备份过时能直接同步")
        try EchoBackupRecord(lastSuccess: Date(timeIntervalSinceNow: -3600)).save(recA)
        check(EchoHandoff.mustHandOff(sA, root: root, me: "B"), "接力：A 上的会话没交出时 B 不能同步")
        check(!EchoHandoff.mustHandOff(sA, root: root, me: "A"), "接力：本机自己的会话不拦")
        do { try EchoHandoff.handOff(original: orig, sessionId: "h1", claudeDir: claudeA, open: { _ in true }, trash: rm); check(false, "接力：开着的会话不该交出") } catch {}
        check(fm.fileExists(atPath: orig.path), "接力：没交出时本机这份还在")
        let copy = try EchoHandoff.handOff(original: orig, sessionId: "h1", claudeDir: claudeA, open: { _ in false }, trash: rm)
        check(copy.path == claudeA.appendingPathComponent("接力/h1.jsonl").path, "接力：交接副本放在 claude/接力/，实际 \(copy.path)")
        check((try? String(contentsOf: copy, encoding: .utf8)) == body, "接力：交接副本和原文件一样")
        check(fm.fileExists(atPath: copy.deletingPathExtension().appendingPathComponent("subagents/a.jsonl").path), "接力：同名目录一起复制")
        check(!fm.fileExists(atPath: orig.path) && !fm.fileExists(atPath: orig.deletingPathExtension().path), "接力：本机这份和同名目录移走")
        check(EchoHandoff.handedOff(claudeA) == ["h1"], "接力：记得本机交出了哪些")
        check(!EchoHandoff.mustHandOff(sA, root: root, me: "B"), "接力：交出后 B 能同步")
        // B 同步：有交接副本时用它，原样写入
        let s = EchoSession(url: slimA, sessionId: "h1", computer: "A", size: 1, meta: EchoSessionMeta(title: "", cwd: "/Users/a/p", start: "", end: ""))
        check(EchoRestore.from(s, root: root).path == copy.path, "接力：同步时用交接副本")
        let dir = t.appendingPathComponent("B 的项目").path
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let got = try EchoRestore.restore(s, from: EchoRestore.from(s, root: root), to: dir, source: srcB, claudeDir: claudeB)
        check((try? String(contentsOf: got, encoding: .utf8)) == body, "接力：B 写入的是原样的交接副本")
        check(fm.fileExists(atPath: got.deletingPathExtension().appendingPathComponent("subagents/a.jsonl").path), "接力：B 写入时同名目录一起")
        // 自动接手：B 已包含时不动；B 是旧的时换成交接副本；B 没有时写到猜到的文件夹，猜不到不写；同一份只接一次
        func recv(_ done: Set<String> = [], guess: String? = nil) -> (got: [(title: String, from: String)], done: Set<String>) {
            EchoHandoff.receive(root: root, me: "B", source: srcB, claudeDir: claudeB, done: done, open: { _ in false }, trash: rm, guess: { _ in guess })
        }
        var r = recv()
        check(r.got.isEmpty && r.done.count == 1, "自动接手：本机已包含时不动，实际 \(r.got.count) 个")
        try msg("u1", "第一句").write(to: got, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: got.path)
        r = recv()
        check(r.got.count == 1 && r.got[0].from == "A" && (try? String(contentsOf: got, encoding: .utf8)) == body, "自动接手：本机是旧的时换成交接副本")
        try msg("u1", "第一句").write(to: got, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: got.path)
        check(recv(r.done).got.isEmpty && (try? String(contentsOf: got, encoding: .utf8)) == msg("u1", "第一句"), "自动接手：同一份交接副本只接一次")
        try fm.removeItem(at: got); try? fm.removeItem(at: got.deletingPathExtension())
        check(recv().got.isEmpty && EchoRestore.existing("h1", source: srcB) == nil, "自动接手：本机没有、找不到文件夹时不写")
        r = recv(guess: dir)
        check(r.got.count == 1 && (EchoRestore.existing("h1", source: srcB).flatMap { try? String(contentsOf: $0, encoding: .utf8) }) == body, "自动接手：本机没有时写到本机对应的文件夹")
        // 清理：B 的备份还没有它时不动；有了全部对话后移走
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 0 && fm.fileExists(atPath: copy.path), "接力：没人接手时交接副本留着")
        let slimB = claudeB.appendingPathComponent("projects/-x/h1.jsonl")
        try fm.createDirectory(at: slimB.deletingLastPathComponent(), withIntermediateDirectories: true)
        try msg("u1", "第一句").write(to: slimB, atomically: true, encoding: .utf8)
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 0, "接力：B 的备份少了对话时不移走")
        try (body + msg("u3", "B 接着聊")).write(to: slimB, atomically: true, encoding: .utf8)
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 1 && !fm.fileExists(atPath: copy.path), "接力：B 接手后交接副本移走")
        check(!fm.fileExists(atPath: copy.deletingPathExtension().path), "接力：交接副本的同名目录一起移走")
        check(EchoRestore.from(s, root: root) == slimA, "接力：没有交接副本时用备份")
        // 30 天没人接
        try body.write(to: orig, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: orig.path)
        let c2 = try EchoHandoff.handOff(original: orig, sessionId: "h1", claudeDir: claudeA, open: { _ in false }, trash: rm, now: Date(timeIntervalSinceNow: -86400 * 31))
        try fm.removeItem(at: slimB)
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 1 && !fm.fileExists(atPath: c2.path), "接力：30 天没人接的交接副本移走")
        // git：没提交的、没推送的拦下；干净的不拦；不是仓库的不查
        let repo = t.appendingPathComponent("仓库").path, remote = t.appendingPathComponent("远端.git").path
        func git(_ dir: String, _ a: String...) { _ = EchoHandoff.git(dir, a) }
        try fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        git(t.path, "init", "-q", "--bare", remote)
        git(repo, "init", "-q", "-b", "main"); git(repo, "config", "user.email", "t@t"); git(repo, "config", "user.name", "t")
        try "a".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        check(EchoHandoff.gitProblems(repo).contains { $0.contains("1 个文件没提交") }, "接力：没提交的文件拦下，实际 \(EchoHandoff.gitProblems(repo))")
        git(repo, "add", "."); git(repo, "commit", "-q", "-m", "a")
        check(EchoHandoff.gitProblems(repo).isEmpty, "接力：没有远端的仓库只查没提交的")
        git(repo, "remote", "add", "origin", remote)
        check(EchoHandoff.gitProblems(repo).contains { $0.contains("没推送到远端") }, "接力：分支没推送过拦下")
        git(repo, "push", "-q", "-u", "origin", "main")
        check(EchoHandoff.gitProblems(repo).isEmpty, "接力：推送完不拦，实际 \(EchoHandoff.gitProblems(repo))")
        try "b".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        git(repo, "commit", "-q", "-am", "b")
        check(EchoHandoff.gitProblems(repo).contains { $0.contains("1 个提交没推送") }, "接力：没推送的提交拦下")
        git(repo, "push", "-q")
        git(repo, "worktree", "add", "-q", "-b", "主题", repo + "/.worktrees/主题")
        try "c".write(toFile: repo + "/.worktrees/主题/c.txt", atomically: true, encoding: .utf8)
        let p = EchoHandoff.gitProblems(repo)
        check(p.contains { $0.contains("主题：1 个文件没提交") } && p.contains { $0.contains("「主题」没推送到远端") }, "接力：工作区一起查，实际 \(p)")
        check(EchoHandoff.gitProblems(t.path).isEmpty, "接力：不在仓库里的文件夹不查")
    }

    /// 几台电脑上的同一个会话：一份包含另一份只留多的，一样多留本机的；分叉都留并标注；只有一台的不动
    static func mergeTest() {
        func ses(_ sid: String, _ c: String, _ end: String = "2026-11-20T00:00:00Z") -> EchoSession {
            EchoSession(url: URL(fileURLWithPath: "/备份/\(c)/claude/projects/p/\(sid).jsonl"), sessionId: sid, computer: c, size: 1, meta: EchoSessionMeta(title: sid, cwd: "/p", start: "", end: end))
        }
        let ids: [String: Set<String>] = ["/备份/A/claude/projects/p/s1.jsonl": ["1", "2"], "/备份/B/claude/projects/p/s1.jsonl": ["1", "2", "3"],
                                          "/备份/A/claude/projects/p/s2.jsonl": ["1", "2"], "/备份/B/claude/projects/p/s2.jsonl": ["1", "3"],
                                          "/备份/A/claude/projects/p/s3.jsonl": ["1"], "/备份/B/claude/projects/p/s3.jsonl": ["1"],
                                          "/备份/A/claude/projects/p/s4.jsonl": ["1"]]
        let out = EchoMerge.apply([ses("s1", "A"), ses("s1", "B"), ses("s2", "A"), ses("s2", "B"), ses("s3", "A"), ses("s3", "B", "2026-11-25T00:00:00Z"), ses("s4", "A")],
                                  me: "A", ids: { ids[$0.path] ?? [] })
        let got = out.map { "\($0.sessionId)@\($0.computer):\($0.merged ?? "")" }
        check(got.contains("s1@B:在 B 上接着聊过") && !got.contains { $0.hasPrefix("s1@A") }, "归组：包含时只留多的，标在哪台接着聊过，实际 \(got)")
        check(got.contains("s2@A:分叉") && got.contains("s2@B:分叉"), "归组：分叉都留，都标分叉")
        check(got.contains("s3@A:") && !got.contains { $0.hasPrefix("s3@B") }, "归组：一样多时留本机的")
        check(got.contains("s4@A:"), "归组：只有一台的不动")
        check(out.count == 5, "归组：7 个里留 5 个，实际 \(out.count)")
    }

    /// 图片和文件：默认不备份（换成占位、图片文件跳过）；设了期限时没到期的原样留着，到期的换成占位，备份下来的图片文件到期移走
    static func mediaTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响图片-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: t) }
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        let img = String(repeating: "QUJD", count: 600)
        func line(_ ts: String) -> String {
            #"{"type":"user","uuid":"u","timestamp":"\#(ts)","message":{"role":"user","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(img)"}},{"type":"text","text":"看这张图"}]}}"# + "\n"
        }
        let now = EchoTime.parse("2026-11-24T00:00:00Z")!
        func slim(_ l: String, _ media: Int) throws -> String {
            let src = t.appendingPathComponent("s.jsonl"), dst = t.appendingPathComponent("o.jsonl")
            try l.write(to: src, atomically: true, encoding: .utf8)
            var p = EchoPolicy(); p.media = media; p.now = now
            _ = try EchoSlim.slimFile(src, to: dst, policy: p)
            return try String(contentsOf: dst, encoding: .utf8)
        }
        check(try !slim(line("2026-11-23T00:00:00Z"), 0).contains(img), "图片：默认不备份，换成占位")
        check(try slim(line("2026-11-23T00:00:00Z"), 7).contains(img), "图片：保留 7 天时，昨天的原样留着")
        check(try !slim(line("2026-11-10T00:00:00Z"), 7).contains(img), "图片：保留 7 天时，两周前的换成占位")
        check(try slim(line("2026-01-01T00:00:00Z"), -1).contains(img), "图片：永久保留时一直留着")
        let d = EchoPrefs.store, saved = d.object(forKey: "keepMedia")
        defer { if let saved { d.set(saved, forKey: "keepMedia") } else { d.removeObject(forKey: "keepMedia") } }
        EchoPrefs.keepMedia = 0
        check(EchoBackupRule.action(for: "-p/s1/tool-results/a.png") == .skip, "图片文件：不备份时跳过")
        EchoPrefs.keepMedia = 7
        check(EchoBackupRule.action(for: "-p/s1/tool-results/a.png") == .copy, "图片文件：设了期限时照原样复制")
        // 清理：备份里的图片文件按修改时间到期移走
        let comp = t.appendingPathComponent("电脑"), dir = comp.appendingPathComponent("claude/projects/-p/s1/tool-results")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("old.png"))
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("new.png"))
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-86400 * 10)], ofItemAtPath: dir.appendingPathComponent("old.png").path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-86400)], ofItemAtPath: dir.appendingPathComponent("new.png").path)
        var p = EchoPolicy(); p.media = 7; p.now = now
        _ = try EchoClean.run(computerDir: comp, policy: p, remove: { try fm.removeItem(at: $0); return nil })
        check(!fm.fileExists(atPath: dir.appendingPathComponent("old.png").path) && fm.fileExists(atPath: dir.appendingPathComponent("new.png").path), "清理：过期的图片文件移走，没到期的留着")
        p.media = 0
        _ = try EchoClean.run(computerDir: comp, policy: p, remove: { try fm.removeItem(at: $0); return nil })
        check(!fm.fileExists(atPath: dir.appendingPathComponent("new.png").path), "清理：改回不备份后，备份里的图片文件也移走")
    }

    /// 复制恢复命令：到会话的文件夹，路径里的单引号要转义
    /// 目录改名、移动时 Claude 记忆跟着移：没有记忆、新位置没有、新位置已有同名文件，只移会话、旧路径是软链、编码撞上的兄弟文件夹
    static func memoryMoveTest() throws {
        let fm = FileManager.default, t = URL(fileURLWithPath: EchoPath.real(fm.temporaryDirectory.path)).appendingPathComponent("回响记忆-" + UUID().uuidString)
        defer { try? fm.removeItem(at: t) }
        let projects = t.appendingPathComponent("projects"), code = t.appendingPathComponent("code")
        var n = 0
        func ok(_ b: Bool, _ what: String, line: UInt = #line) { n += 1; check(b, "记忆跟着移动：" + what, line: line) }
        func enc(_ p: String) -> String { EchoMove.projectDirName(p) }
        func mem(_ path: String) -> URL { projects.appendingPathComponent(enc(path)).appendingPathComponent("memory") }
        func put(_ path: String, _ files: [String: String]) throws {
            try fm.createDirectory(at: mem(path), withIntermediateDirectories: true)
            for (f, v) in files { try v.write(to: mem(path).appendingPathComponent(f), atomically: true, encoding: .utf8) }
        }
        func read(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }
        let old = code.appendingPathComponent("项目 A").path, new = t.appendingPathComponent("新/项目 A").path
        try fm.createDirectory(atPath: old + "/子目录", withIntermediateDirectories: true)

        // 没有记忆：会话文件夹在、memory/ 不在
        try fm.createDirectory(at: projects.appendingPathComponent(enc(old)), withIntermediateDirectories: true)
        var p = EchoDirMove.plan(from: old, to: new, sessions: [], moveFolder: true, projects: projects)
        ok(p.memories.isEmpty && p.memoryUnsure.isEmpty && !EchoDirMove.describe(p).contains("记忆"), "没有记忆时不提记忆")

        // 新位置没有：本目录和子目录的记忆整个移过去，旧的 memory/ 不留
        try put(old, ["MEMORY.md": "旧索引", "a.md": "甲"])
        try put(old + "/子目录", ["b.md": "乙"])
        p = EchoDirMove.plan(from: old, to: new, sessions: [], moveFolder: true, projects: projects)
        ok(p.memories.count == 2 && p.memories.allSatisfy(\.whole), "本目录和子目录各一份，新位置没有时整个移")
        ok(EchoDirMove.describe(p).contains("2 份 Claude 记忆将移到新位置"), "预览写明移几份")
        try fm.createDirectory(atPath: (new as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let r = try EchoDirMove.run(p)
        ok(r.memory.moved == 2 && r.memory.conflicts.isEmpty, "移了 2 份，没有冲突")
        ok(read(mem(new).appendingPathComponent("MEMORY.md")) == "旧索引" && read(mem(new + "/子目录").appendingPathComponent("b.md")) == "乙", "内容原样到了新位置")
        ok(!fm.fileExists(atPath: mem(old).path) && !fm.fileExists(atPath: mem(old + "/子目录").path), "旧的 memory/ 不留")

        // 新位置已有同名文件：只移对方没有的，同名的（含 MEMORY.md）不覆盖、不合并，列出来
        let old2 = code.appendingPathComponent("项目 B").path, new2 = t.appendingPathComponent("新/项目 B").path
        try fm.createDirectory(atPath: old2, withIntermediateDirectories: true)
        try put(old2, ["MEMORY.md": "旧", "c.md": "丙", "d.md": "旧丁"])
        try put(new2, ["MEMORY.md": "新", "d.md": "新丁"])
        p = EchoDirMove.plan(from: old2, to: new2, sessions: [], moveFolder: false, projects: projects)
        ok(p.memories.count == 1 && p.memories[0].files == ["c.md"] && p.memories[0].conflicts == ["MEMORY.md", "d.md"], "预览分出要移的和同名的")
        ok(EchoDirMove.describe(p).contains("1 份在新位置有同名文件"), "预览写明有冲突")
        let m = EchoDirMove.moveMemories(p.memories)
        ok(read(mem(new2).appendingPathComponent("c.md")) == "丙" && read(mem(new2).appendingPathComponent("MEMORY.md")) == "新" && read(mem(new2).appendingPathComponent("d.md")) == "新丁", "没有的移过去，同名的不覆盖")
        ok(Set(m.conflicts) == Set([mem(old2).appendingPathComponent("MEMORY.md").path, mem(old2).appendingPathComponent("d.md").path]) && read(mem(old2).appendingPathComponent("d.md")) == "旧丁", "同名的留在原处并列出来")

        // 只移会话（文件夹已在访达里改名）：按新路径下的子文件夹对回去
        let old3 = code.appendingPathComponent("项目 C").path, new3 = code.appendingPathComponent("项目 C 改名").path
        try fm.createDirectory(atPath: new3 + "/docs", withIntermediateDirectories: true)
        try put(old3 + "/docs", ["e.md": "戊"])
        p = EchoDirMove.plan(from: old3, to: new3, sessions: [], moveFolder: false, projects: projects)
        ok(p.memories.map(\.to) == [mem(new3 + "/docs")], "旧路径已不存在时按新路径的子文件夹对回去")

        // 旧路径是指向新路径的软链：软链路径编码下的记忆移到真实路径下
        let link = code.appendingPathComponent("快捷方式").path
        try fm.createSymbolicLink(atPath: link, withDestinationPath: new3)
        try put(link, ["f.md": "己"])
        p = EchoDirMove.plan(from: link, to: new3, sessions: [], moveFolder: false, projects: projects)
        ok(p.memories.contains { $0.from == mem(link) && $0.to == mem(new3) }, "软链路径的记忆移到真实路径下")

        // 相对路径的软链（两台电脑用户名不同，软链写 ../code/…）：记忆也跟着移
        let desk = t.appendingPathComponent("desk"), rel = desk.appendingPathComponent("软链测试").path
        try fm.createDirectory(at: desk, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: rel, withDestinationPath: "../code/项目 C 改名")
        try put(rel, ["h.md": "辛"])
        p = EchoDirMove.plan(from: rel, to: new3, sessions: [], moveFolder: false, projects: projects)
        ok(p.memories.contains { $0.from == mem(rel) && $0.to == mem(new3) } && p.memoryUnsure.isEmpty, "相对软链路径的记忆移到真实路径下")

        // 编码撞上：旁边有「项目 D-x」时，「…项目-D-x」的记忆分不清是谁的，不移
        let old4 = code.appendingPathComponent("项目 D").path
        try fm.createDirectory(atPath: old4, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: code.appendingPathComponent("项目 D-x").path, withIntermediateDirectories: true)
        try put(code.appendingPathComponent("项目 D-x").path, ["g.md": "庚"])
        p = EchoDirMove.plan(from: old4, to: t.appendingPathComponent("新/项目 D").path, sessions: [], moveFolder: true, projects: projects)
        ok(p.memories.isEmpty && p.memoryUnsure == [enc(code.appendingPathComponent("项目 D-x").path)], "兄弟文件夹的记忆不移，列为对不上")
    }

    static func resumeTest() {
        check(EchoResume.command(.claude, cwd: "/Users/a/项目 A", id: "s1") == "cd '/Users/a/项目 A' && claude --resume s1", "恢复命令：Claude 用 claude --resume")
        check(EchoResume.command(.codex, cwd: "/tmp/x", id: "019d") == "cd '/tmp/x' && codex resume 019d", "恢复命令：Codex 用 codex resume")
        check(EchoResume.command(.claude, cwd: "/tmp/it's", id: "s2") == #"cd '/tmp/it'\''s' && claude --resume s2"#, "恢复命令：路径里的单引号转义")
    }

    /// 菜单栏：状态行的文字、今天新增几个会话、最近会话
    static func menuBarTest() {
        func st(running: Bool = false, done: Int = 0, total: Int = 0, error: String? = nil, failures: Int = 0, stale: Int? = nil, cleanup: Int? = nil, last: Date? = nil,
                indexing: Bool = false, cloud: Int = 0) -> String {
            EchoMenuText.statusText(running: running, done: done, total: total, error: error, failures: failures, staleDays: stale, cleanupDays: cleanup, last: last,
                                   indexing: indexing, cloud: cloud)
        }
        check(st(running: true, done: 48, total: 48, indexing: true) == "正在更新索引…", "备份拷完在更新索引时说更新索引")
        // 只在菜单栏时开着窗口才算普通应用：显示着的、缩到程序坞的普通窗口算，没显示的、提示框不算
        let shown = EchoMenuText.Window(panel: false, titled: true, normal: true, shown: true)
        var hidden = shown; hidden.shown = false
        var panel = shown; panel.panel = true
        check(EchoMenuText.hasWindow([shown, hidden]) && !EchoMenuText.hasWindow([hidden, panel]), "开着窗口的判断不对：显示着的应算，没显示的、提示框不算")
        check(st(stale: 5, cloud: 12) == "正在从 iCloud 下载 12 个文件", "等 iCloud 下载时说下载几个文件")
        check(st(failures: 3, cloud: 12) == "3 个文件备份失败", "备份失败排在等 iCloud 下载前面")
        check(st(running: true, done: 12, total: 48, error: "x") == "正在备份 12/48", "正在备份时先说进度")
        check(st(running: true) == "正在备份…", "还没数出总数时只说正在备份")
        check(st(error: "备份文件夹无法写入", failures: 3) == "备份失败：备份文件夹无法写入", "备份失败写原因，排在文件失败前面")
        check(st(error: String(repeating: "长", count: 50)).count == "备份失败：".count + 41, "原因太长截到 40 个字")
        check(st(failures: 3, stale: 5) == "3 个文件备份失败", "有文件备份失败")
        check(st(stale: 5, cleanup: 30) == "已 5 天未备份", "多天没备份")
        check(st(cleanup: 30) == "Claude Code 会删除 30 天前的会话", "Claude Code 会删会话")
        check(st() == "尚未备份", "从没备份过")
        func s(_ id: String, start: String, end: String) -> EchoSession {
            var m = EchoSessionMeta(); m.title = id == "c" ? "c" : "会话 " + id; m.start = start; m.end = end
            return EchoSession(url: URL(fileURLWithPath: "/tmp/\(id).jsonl"), sessionId: id, computer: "电脑", size: 1, meta: m)
        }
        let list = [s("a", start: "2026-11-22T12:00:00.000Z", end: "2026-11-23T12:30:00.000Z"),
                    s("b", start: "2026-11-23T11:00:00.000Z", end: "2026-11-23T11:10:00.000Z"),
                    s("c", start: "2026-11-23T12:00:00.000Z", end: "2026-11-23T13:00:00.000Z")]
        check(EchoMenuText.todayCount(list, now: EchoTime.parse("2026-11-23T12:00:00.000Z")!) == 2, "今天新增按开始时间算")
        check(EchoMenuText.recent(list, limit: 2).map(\.sessionId) == ["c", "a"], "最近会话按最后使用时间排")
        check(EchoMenuText.title(list[2]) == "未命名会话", "没有标题的写未命名会话")
    }

    /// 检查更新的版本号比较，默认备份位置
    static func updateTest() throws {
        check(EchoRelease.version(fromTag: "app-v0.13.0") == "0.13.0", "发版标签去掉 app-v")
        check(EchoRelease.isNewer("0.13.0", than: "0.9.1"), "0.13.0 应比 0.9.1 新")
        check(!EchoRelease.isNewer("0.12.0", than: "0.12.0"), "同一版本不算新")
        check(EchoRelease.isNewer("1.0", than: "0.99.9") && !EchoRelease.isNewer("0.12", than: "0.12.1"), "段数不同时补 0 比")
        // 不能跳过的版本：本机转换做到第几步，挑删到的不超过它的最新那一版；转换没做完、新版又都删过头时先不升
        check(EchoRelease.migrateFloor("更新了什么\n\n<!-- echo-migrate-floor: 3 -->\n") == 3 && EchoRelease.migrateFloor("老的发版没写") == 0, "发版说明里删到第几步没认出")
        func rel(_ v: String, _ floor: Int, draft: Bool = false, zip: Bool = true) -> [String: Any] {
            ["tag_name": "app-v" + v, "draft": draft, "prerelease": false, "body": "v\(v) 的说明\n<!-- echo-migrate-floor: \(floor) -->",
             "assets": zip ? [["name": "Echo-\(v).zip", "browser_download_url": "https://example.com/Echo-\(v).zip"]] : []]
        }
        // 0.17 加了第 1 步，0.18 加了第 2 步，0.19 删掉第 1 步（floor 1），0.20 删掉第 2 步（floor 2）
        let list = EchoRelease.releases([rel("0.20.0", 2), rel("0.19.0", 1), rel("0.18.1", 0), rel("0.18.0", 0), rel("0.17.0", 0), rel("0.16.6", 0), rel("0.21.0", 9, draft: true), rel("0.20.1", 2, zip: false)]) ?? []
        check(list.map(\.ver) == ["0.20.0", "0.19.0", "0.18.1", "0.18.0", "0.17.0", "0.16.6"] && list.first?.notes == "v0.20.0 的说明", "发版列表：草稿、没有安装包的不算，说明里去掉删到第几步那一行：\(list.map(\.ver))")
        func hop(_ cur: String, _ done: Int) -> String { EchoRelease.pick(list, current: cur, done: done).map { "\($0.next?.ver ?? "先不升")→\($0.latest.ver)" } ?? "无" }
        check(hop("0.16.6", 0) == "0.18.1→0.20.0", "不能跳过的版本：一步转换都没做的，停在还带着第 1 步的最新一版 0.18.1：\(hop("0.16.6", 0))")
        check(hop("0.18.1", 1) == "0.19.0→0.20.0", "不能跳过的版本：做完第 1 步的，停在还带着第 2 步的 0.19.0：\(hop("0.18.1", 1))")
        check(hop("0.19.0", 2) == "0.20.0→0.20.0", "不能跳过的版本：转换都做完了直接到最新：\(hop("0.19.0", 2))")
        check(hop("0.18.1", 0) == "先不升→0.20.0", "不能跳过的版本：转换没做完、新版都删过头了，先不升：\(hop("0.18.1", 0))")
        check(hop("0.20.0", 2) == "无", "不能跳过的版本：已是最新时没有要升的")
        check(EchoRelease.releases(["不是列表"]) == nil && EchoRelease.releases(nil) == nil, "发版列表：读不出来时是 nil")
        let fm = FileManager.default, home = fm.temporaryDirectory.appendingPathComponent("回响默认位置-" + UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let name = Locale.preferredLanguages.first?.hasPrefix("zh") == false ? "Echo Backup" : "回响备份"
        check(EchoPrefs.defaultBackupRoot(home: home).path == home.path + "/Documents/" + name, "没有 iCloud 云盘时放文稿里")
        try fm.createDirectory(at: home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs"), withIntermediateDirectories: true)
        check(EchoPrefs.defaultBackupRoot(home: home).path == home.path + "/Library/Mobile Documents/com~apple~CloudDocs/" + name, "有 iCloud 云盘时放 iCloud 云盘里")
    }

    static func statsTest() throws {
        let rows = [
            #"{"type":"user","timestamp":"2026-11-20T02:00:00Z","message":{"role":"user","content":"做总览"},"origin":{"kind":"human"}}"#,
            #"{"type":"user","timestamp":"2026-11-20T02:00:01Z","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#,
            #"{"type":"user","timestamp":"2026-11-20T02:00:02Z","isMeta":true,"message":{"role":"user","content":"<command-name>/clear</command-name>"}}"#,
            #"{"type":"assistant","timestamp":"2026-11-20T02:00:03Z","requestId":"r1","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"output_tokens":100,"cache_read_input_tokens":1000,"cache_creation_input_tokens":50,"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":40}}}}"#,
            #"{"type":"assistant","timestamp":"2026-11-20T02:00:04Z","requestId":"r1","message":{"model":"claude-opus-5-5","usage":{"input_tokens":2,"output_tokens":100,"cache_read_input_tokens":1000,"cache_creation_input_tokens":50}}}"#,
            #"{"type":"assistant","timestamp":"2026-11-20T02:00:05Z","requestId":"r2","message":{"model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0}}}"#,
            #"{"type":"system","subtype":"turn_duration","timestamp":"2026-11-20T02:01:00Z","durationMs":60000}"#,
            #"{"type":"system","subtype":"turn_duration","timestamp":"2026-11-20T02:05:00Z","durationMs":30000}"#,
        ]
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("回响统计测试.jsonl")
        // 只读末尾新接的行：从哪一行接上，结果都和整个读一遍一样（同一个 requestId 跨在两段里也只算一次）
        try (rows.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
        let whole = try EchoStats.readAll(u)
        for k in 1..<rows.count {
            let head = rows[..<k].joined(separator: "\n") + "\n"
            try head.write(to: u, atomically: true, encoding: .utf8)
            let first = try EchoStats.readAll(u)
            try (rows.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
            let next = try EchoStats.readAll(u, from: UInt64(head.utf8.count), days: first.days, seen: first.ids)
            check(next.days == whole.days && next.ids == whole.ids, "总览统计：从第 \(k + 1) 行接着读，应和整个读一遍一样：\(next.days) \(whole.days)")
        }
        try rows.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: u) }
        let days = try EchoStats.read(u)
        let day = EchoStats.dayKey("2026-11-20T02:00:00Z")!
        let d = days[day]
        check(days.count == 1, "统计：应只有一天，实际 \(days.keys.sorted())")
        check(d?.m == 1, "统计：我的消息应 1 条（工具结果、命令不算），实际 \(d?.m ?? -1)")
        check(d?.k["claude-opus-5-5"] == [2, 100, 1000, 10, 40], "统计：同一 requestId 只算一次、写缓存分开，实际 \(d?.k ?? [:])")
        check(d?.k["<synthetic>"] == nil, "统计：<synthetic> 不算")
        check(d?.ms == 90000 && d?.lg == 60000, "统计：AI 干活 90 秒、最长 60 秒，实际 \(d?.ms ?? 0) \(d?.lg ?? 0)")
        // 家目录下不存在的路径：不看真实的家目录里有什么文件夹、软链、仓库
        let big = NSHomeDirectory() + "/回响测试甲-\(getpid())/回响测试乙"
        check(EchoStats.project(big + "/项目/子目录") == "项目", "统计：项目取大目录下一级")
        check(EchoStats.project(big + "/项目/.worktrees/主页") == "项目", "统计：.worktrees 算进上一级")
        // 已删除统计：删了照算，放回来不算两遍，同一个会话再删只留一条
        let cdir = FileManager.default.temporaryDirectory.appendingPathComponent("回响删除统计测试-\(UUID().uuidString)/机")
        defer { try? FileManager.default.removeItem(at: cdir.deletingLastPathComponent()) }
        let sess = EchoSession(url: u, sessionId: "s9", computer: "机", size: 0, meta: EchoSessionMeta(title: "删掉的", cwd: "/x/y", start: "2026-11-20T02:00:00Z", end: ""))
        try EchoDeleted.add([try EchoDeleted.make(sess)], cdir)
        try EchoDeleted.add([try EchoDeleted.make(sess)], cdir)
        let gone = EchoDeleted.loadAll(cdir.deletingLastPathComponent())
        check(gone.count == 1 && gone[0].days[day]?.m == 1 && gone[0].t == "删掉的", "已删除统计：应留一条、数不变，实际 \(gone.count) 条")
        func sessCount(_ live: [EchoSession]) -> (Int, Int) {
            let o = try! JSONSerialization.jsonObject(with: EchoStats.build(live, deleted: gone)) as! [String: Any]
            let ss = o["sessions"] as! [[String: Any]]
            return (ss.count, ss.filter { $0["x"] != nil }.count)
        }
        check(sessCount([]) == (1, 1), "已删除统计：删了以后总览应照算，实际 \(sessCount([]))")
        check(sessCount([sess]) == (1, 0), "已删除统计：放回来以后不应算两遍，实际 \(sessCount([sess]))")
        // 子代理的 Token 算进主会话；同一次请求在几个会话里只算一次，算给最早开始的
        let tdir = FileManager.default.temporaryDirectory.appendingPathComponent("回响跨会话统计-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tdir) }
        try FileManager.default.createDirectory(at: tdir.appendingPathComponent("a/subagents"), withIntermediateDirectories: true)
        func reply(_ rid: String, _ out: Int, _ ts: String = "2026-11-20T03:00:00Z") -> String {
            #"{"type":"assistant","timestamp":"\#(ts)","requestId":"\#(rid)","message":{"model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":\#(out)}}}"#
        }
        let ask = #"{"type":"user","timestamp":"2026-11-20T02:59:00Z","uuid":"u1","message":{"role":"user","content":"开始"},"origin":{"kind":"human"}}"#
        let ask2 = #"{"type":"user","timestamp":"2026-11-20T03:59:00Z","uuid":"u2","message":{"role":"user","content":"接着"},"origin":{"kind":"human"}}"#
        func took(_ uuid: String, _ ms: Int, _ ts: String) -> String {
            #"{"type":"system","subtype":"turn_duration","durationMs":\#(ms),"timestamp":"\#(ts)","uuid":"\#(uuid)"}"#
        }
        let tool = #"{"type":"user","timestamp":"2026-11-20T03:00:30Z","uuid":"x1","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#
        try [ask, reply("r1", 100), tool, took("t1", 60000, "2026-11-20T03:01:00Z")].joined(separator: "\n").write(to: tdir.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try reply("r9", 7).write(to: tdir.appendingPathComponent("a/subagents/agent-1.jsonl"), atomically: true, encoding: .utf8)
        try reply("r9", 7).write(to: tdir.appendingPathComponent("a/subagents/agent-2.jsonl"), atomically: true, encoding: .utf8)
        try [ask, reply("r1", 100), tool, took("t1", 60000, "2026-11-20T03:01:00Z"), ask2, reply("r3", 20, "2026-11-20T04:00:00Z"), took("t2", 30000, "2026-11-20T04:01:00Z")].joined(separator: "\n").write(to: tdir.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)
        check(try EchoStats.read(tdir.appendingPathComponent("a.jsonl"))[day]?.k["claude-opus-5-5"] == [2, 107, 0, 0, 0], "统计：子代理的 Token 算进主会话，两个子代理记录里同一次请求只算一次")
        let sa = EchoSession(url: tdir.appendingPathComponent("a.jsonl"), sessionId: "a", computer: "机", size: 0, meta: EchoSessionMeta(title: "原会话", cwd: "/x/y", start: "2026-11-20T02:59:00Z", end: ""))
        let sb = EchoSession(url: tdir.appendingPathComponent("b.jsonl"), sessionId: "b", computer: "机", size: 0, meta: EchoSessionMeta(title: "分叉出来的", cwd: "/x/y", start: "2026-11-20T03:30:00Z", end: ""))
        for _ in 0..<2 {   // 第二遍走缓存，结果要一样
            let o = try JSONSerialization.jsonObject(with: EchoStats.build([sb, sa])) as! [String: Any]
            let ds = Dictionary(uniqueKeysWithValues: (o["sessions"] as! [[String: Any]]).map { x in (x["t"] as! String, (x["days"] as! [String: Any])[day] as! [String: Any]) })
            let out = ds.mapValues { ($0["k"] as! [String: [Double]])["claude-opus-5-5"]! }
            check(out["原会话"] == [2, 107, 0, 0, 0] && out["分叉出来的"] == [1, 20, 0, 0, 0], "统计：分叉出来的会话不再算原会话的请求，实际 \(out)")
            let mm = ds.mapValues { [($0["m"] as! NSNumber).intValue, ($0["ms"] as! NSNumber).intValue] }
            check(mm["原会话"] == [1, 60000] && mm["分叉出来的"] == [1, 30000], "统计：分叉出来的会话不再算原会话的消息和 AI 干活时长，实际 \(mm)")
            let a = (ds["分叉出来的"]?["a"] as? NSNumber)?.doubleValue ?? 0
            check(a == ISO8601DateFormatter().date(from: "2026-11-20T03:59:00Z")!.timeIntervalSince1970, "统计：分叉出来的会话从自己的第一条算起止时间，实际 \(a)")
        }
        // Git：上级目录往下找两层里的仓库，.开头的不进；删掉的分支工作区换成主目录
        let fm = FileManager.default
        let top = fm.temporaryDirectory.appendingPathComponent("回响仓库测试-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: top) }
        for d in ["甲/.git", "乙/丙/.git", "乙/丙/丁/.git", "乙/.隐藏/.git", "戊/己/庚/.git"] {
            try fm.createDirectory(atPath: top + "/" + d, withIntermediateDirectories: true)
        }
        check(EchoStats.reposBelow(top).sorted() == [top + "/乙/丙", top + "/甲"], "统计：上级目录应找到两层内的仓库，实际 \(EchoStats.reposBelow(top))")
        check(EchoStats.reposBelow(NSHomeDirectory()).isEmpty, "统计：家目录不往下找")
        check(EchoStats.liveDir(top + "/甲/.worktrees/已删") == top + "/甲", "统计：删掉的分支工作区换成主目录")
        check(EchoStats.liveDir(top + "/没有") == nil, "统计：不存在的目录跳过")
    }

    /// 清理备份：到期的换成占位、行数不变；旧文件进废纸篓（这里换成临时目录）；再跑一遍不动；没到门槛不重写，第一次（force）照样重写；估算不改文件
    /// 手写的时间解析和本地日期，要和系统格式器、Calendar 算的一样
    static func timeTest() {
        // 时间筛选「昨天」：昨天 0 点到今天 0 点，跨月、跨年的第一天也对
        let cal = Calendar.current
        for (now, from) in [("2026-11-26 09:30", "2026-11-25"), ("2026-12-01 00:00", "2026-11-30"), ("2027-01-01 23:59", "2026-12-31")] {
            let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH:mm"; let n = df.date(from: now)!
            df.dateFormat = "yyyy-MM-dd"
            let r = EchoDateFilter.range("y1", now: n)
            check(r?.lowerBound == df.date(from: from) && r?.upperBound == cal.startOfDay(for: n), "昨天的范围不对：\(now) → \(String(describing: r))")
        }
        check(EchoDateFilter.title("y1") == "昨天" && EchoDateFilter.short("y1") == "昨天", "昨天的名字不对")
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let g = ISO8601DateFormatter()
        for s in ["2026-11-04T11:41:10.072Z", "2026-02-28T23:59:59.999Z", "2024-02-29T16:00:00Z", "2000-01-01T00:00:00.5Z", "2026-12-31T15:59:60Z",
                  "2026-11-30T10:27:33+08:00", "2026-03-01T01:00:00-05:30"] {
            let want = (f.date(from: s) ?? g.date(from: s))?.timeIntervalSince1970
            let got = EchoTime.fastEpoch(s)
            check(want == nil || abs((got ?? -1) - want!) < 0.001, "时间解析 \(s)：\(String(describing: got))，格式器 \(String(describing: want))")
            if let t = got {
                var o: [Int: Int] = [:]
                let c = Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: t))
                check(EchoStats.localDay(t, &o) == String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!), "本地日期 \(s) 不对")
            }
        }
        check(EchoTime.fastEpoch("2026-11-04 11:41:10") == nil && EchoTime.fastEpoch("2026-11-04T11:41:10+0800") == nil, "认不出的格式应返回 nil，退回格式器")
    }

    /// 总览把提交挂到会话：从会话里的 git commit 命令取说明（-m、-qm、单引号、heredoc），从输出取提交号
    static func commitMatchTest() throws {
        let fm = FileManager.default
        let f = fm.temporaryDirectory.appendingPathComponent("echo-commit-\(getpid()).jsonl")
        defer { try? fm.removeItem(at: f) }
        var n = 0
        func bash(_ cmd: String, result: String? = nil) -> String {
            n += 1
            let o: [String: Any] = ["type": "assistant", "timestamp": "2026-11-20T00:00:00Z", "uuid": "a\(n)", "message": ["id": "m\(n)", "role": "assistant", "content": [["type": "tool_use", "id": "t\(n)", "name": "Bash", "input": ["command": cmd]]]]]
            var out = String(data: try! JSONSerialization.data(withJSONObject: o), encoding: .utf8)! + "\n"
            if let result {
                let r: [String: Any] = ["type": "user", "timestamp": "2026-11-20T00:00:01Z", "uuid": "r\(n)", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t\(n)", "content": result]]]]
                out += String(data: try! JSONSerialization.data(withJSONObject: r), encoding: .utf8)! + "\n"
            }
            return out
        }
        let text = bash("cd /x && git add -A && git commit -qm \"总览：合计行不铺底，「合计」两个字用主色\n\nCo-Authored-By: x\"")
            + bash("git -C /y commit -m 'v0.7.1 整体提速'")
            + bash("git commit -m \"$(cat <<'EOF'\n修复 \\\"引号\\\" 的说明\n\n正文\nEOF\n)\"")
            + bash("echo git commit 不算")
            + bash("git commit -m \"改了点东西\"", result: "[main 9affe6e] 改了点东西\n 2 files changed, 3 insertions(+)")
        try text.write(to: f, atomically: true, encoding: .utf8)
        let turns = try EchoExport.conversation(f, computer: "x").turns
        let g = Set(EchoIndex.commitKeys(EchoIndex.commits(turns, cwd: "/x")))
        let want: Set<String> = ["m:总览：合计行不铺底，「合计」两个字用主色", "m:v0.7.1 整体提速", "m:修复 \\\"引号\\\" 的说明", "m:改了点东西", "9affe6e"]
        check(g == want, "提交挂会话：应取出 \(want.sorted())，实际 \(g.sorted())")
        check(EchoStats.commitKey("  一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十多出来\n正文") == "一二三四五六七八九十一二三四五六七八九十一二三四五六七八九十", "提交说明取第一行前 30 字")
        // 给网页的提交（要点栏用）：和 ech 同一套规则，说明取第一行；没提交成的、只是提到 git commit 的、合并提交不给
        func web(_ cmd: String, _ result: String = "", error: Bool = false) -> (String?, String?) {
            let t = EchoTranscript(meta: .init(cwd: "/x"), turns: [EchoTurn(role: .assistant, ts: "2026-11-20T01:00:00Z", blocks: [EchoBlock(kind: .tool, name: "Bash", input: ["command": cmd], result: result, isError: error, line: 1)], line: 1)])
            let b = (((t.webJSON()["turns"] as! [[String: Any]])[0]["blocks"]) as! [[String: Any]])[0]
            return (b["commit"] as? String, b["ver"] as? String)
        }
        let cases: [(String, String, Bool, String?, String?, String)] = [
            ("git -c core.quotepath=off commit -q -m \"立项：方案\n\n正文\" && git log", "", false, "立项：方案", nil, "-m 双引号取第一行"),
            ("git commit -qam '单引号说明'", "", false, "单引号说明", nil, "-am 单引号"),
            ("cd x && git add -A && git commit -q -m \"$(cat <<'EOF'\n0.4.0：heredoc\n\n正文\nEOF\n)\"", "", false, "0.4.0：heredoc", "0.4.0", "-m 里套 heredoc"),
            ("git commit -m \"x\"", "nothing to commit, working tree clean", false, nil, nil, "没东西可提交不算"),
            ("git commit -m \"x\"", "error", true, nil, nil, "出错的不算"),
            ("grep -c 'git commit' a.log", "", false, nil, nil, "参数里提到的 git commit 不算"),
            ("python3 - <<'EOF'\ns = '''\ngit commit -m \"假的\"\n'''\nEOF", "", false, nil, nil, "heredoc 脚本里写到的 git commit 不算"),
            ("git commit -F - <<EOF\n0.5.0：标准输入\nEOF", "", false, "0.5.0：标准输入", "0.5.0", "-F - heredoc"),
            ("git log --grep commit", "", false, nil, nil, "git log 不算"),
            ("for n in a b; do git commit -m \"$n：放进仓库\"; done", "", false, nil, nil, "说明是变量的不算"),
            ("git commit -m \"Merge origin/main into lib-v0.8.0\"", "", false, nil, nil, "合并提交不给"),
            ("git commit -m \"后台接口 v0.14.2：认人\"", "", false, "后台接口 v0.14.2：认人", "后台接口 0.14.2", "模块加版本号"),
            ("git commit -m \"统一文件查看页拆到文件管理 v0.4.0\"", "", false, "统一文件查看页拆到文件管理 v0.4.0", nil, "说明中间的版本号不算（和 ech 分段一样）"),
        ]
        for (cmd, result, error, msg, ver, what) in cases {
            let (m, v) = web(cmd, result, error: error)
            check(m == msg && v == ver, "给网页的提交 \(what)：\(String(describing: m)) \(String(describing: v))")
        }
        for (label, want) in [("0.1.0：备份和浏览会话", "0.1.0"), ("需求：v0.2.2 右键给同事授权", "0.2.2"), ("v0.3.1 回收站改为最近删除", "0.3.1"), ("NAS 网站 v0.3.1：回收站", "NAS 网站 0.3.1"),
                              ("site-v0.3.0 合并", "site 0.3.0"), ("方案：论文知识库 v0.1 架构方案", "论文知识库 0.1"), ("v0.2：初版跑通", "0.2"),
                              ("0.3.0：版本号兼容 v0.1，版本之后的无版本提交并进这个版本", "0.3.0")] {
            check(EchoIndex.versionKey(label) == want, "版本号「\(label)」应为 \(want)：\(String(describing: EchoIndex.versionKey(label)))")
        }
        for label in ["改注释", "模型从 3.5 升到 4.0", "方案：架构图箭头改为数据流向，v0.1 架构设计、v0.2 初版跑通"] {
            check(EchoIndex.versionKey(label) == nil, "「\(label)」不该认出版本号")
        }
    }

    static func cleanTest() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("echo-clean-\(getpid())")
        defer { try? fm.removeItem(at: dir) }
        let proj = dir.appendingPathComponent("claude/projects/-p")
        let bin = dir.appendingPathComponent("废纸篓")
        try fm.createDirectory(at: proj, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        func line(_ o: [String: Any]) -> String { String(data: try! JSONSerialization.data(withJSONObject: o, options: [.sortedKeys]), encoding: .utf8)! + "\n" }
        let big = String(repeating: "旧参数", count: 2000)
        let a = line(["type": "assistant", "uuid": "a", "timestamp": "2026-09-01T00:00:00Z", "message": ["id": "m", "content": [["type": "tool_use", "id": "t", "name": "Read", "input": ["x": big]]]]])
            + line(["type": "user", "uuid": "b", "timestamp": "2026-11-20T00:00:00Z", "message": ["role": "user", "content": "新消息"]])
            + line(["type": "assistant", "uuid": "e", "timestamp": "2026-11-20T00:00:00Z", "message": ["id": "m3", "content": [["type": "tool_use", "id": "t3", "name": "Read", "input": ["x": "新参数，12-20 到期"]]]]])
        let f = proj.appendingPathComponent("a.jsonl")
        try a.write(to: f, atomically: true, encoding: .utf8)
        // 门槛：大文件里只有一小块能清，不重写；force 时重写
        let small = line(["type": "assistant", "uuid": "c", "timestamp": "2026-09-01T00:00:00Z", "message": ["id": "m2", "content": [["type": "tool_use", "id": "t2", "name": "Read", "input": ["x": "小"]]]]])
            + String(repeating: line(["type": "user", "uuid": "d", "timestamp": "2026-11-20T00:00:00Z", "message": ["role": "user", "content": String(repeating: "很多消息", count: 50)]]), count: 400)
        let g = proj.appendingPathComponent("b.jsonl")
        try small.write(to: g, atomically: true, encoding: .utf8)
        let gBefore = try Data(contentsOf: g)
        var policy = EchoPolicy()
        policy.now = EchoTime.parse("2026-11-21T00:00:00Z")!
        var n = 0
        let move: (URL) throws -> URL? = { u in n += 1; let t = bin.appendingPathComponent("\(n)-" + u.lastPathComponent); try fm.moveItem(at: u, to: t); return t }

        let est = try EchoClean.run(computerDir: dir, policy: policy, dryRun: true, remove: move)
        let fNow = try Data(contentsOf: f)
        check(est.freed > 0 && n == 0 && fNow == Data(a.utf8), "清理：估算应算出能释放、不动文件，实际释放 \(est.freed)，移走 \(n)")
        let r1 = try EchoClean.run(computerDir: dir, policy: policy, remove: move)
        let after = try String(contentsOf: f, encoding: .utf8)
        check(r1.rewritten == 1 && after.contains("已清理") && !after.contains("旧参数") && after.components(separatedBy: "\n").count == a.components(separatedBy: "\n").count,
              "清理：到期的工具参数应换成占位、行数不变，实际重写 \(r1.rewritten)")
        check(n == 1 && (try? Data(contentsOf: bin.appendingPathComponent("1-a.jsonl"))) == Data(a.utf8), "清理：旧文件应原样进废纸篓")
        let gNow = try Data(contentsOf: g)
        check(gNow == gBefore, "清理：没到门槛的文件不应重写")
        let r2 = try EchoClean.run(computerDir: dir, policy: policy, remove: move)
        check(r2.rewritten == 0 && n == 1, "清理：再跑一遍不应再动，实际重写 \(r2.rewritten)")
        let r3 = try EchoClean.run(computerDir: dir, policy: policy, force: true, remove: move)
        let gText = try String(contentsOf: g, encoding: .utf8)
        check(r3.rewritten == 1 && gText.contains("已清理"), "清理：第一次全部过一遍时没到门槛的也重写，实际 \(r3.rewritten)")
        // 记了清理记录：没到期的文件下次直接跳过
        let r4 = try EchoClean.run(computerDir: dir, policy: policy, remove: move)
        check(r4.skipped == 2 && r4.rewritten == 0, "清理：清理记录在、还没到期的应跳过，实际跳过 \(r4.skipped)")
        var later = policy
        later.now = EchoTime.parse("2026-12-31T00:00:00Z")!
        let r5 = try EchoClean.run(computerDir: dir, policy: later, dryRun: true, remove: move)
        check(r5.skipped < 2, "清理：到了最早到期的那天应重新看，实际跳过 \(r5.skipped)")
        check(EchoSlim.sizeText(512) == "512 B" && EchoSlim.sizeText(3482) == "3.4 KB" && EchoSlim.sizeText(130 << 20) == "130 MB" && EchoSlim.sizeText(1288490189) == "1.2 GB", "大小写法不对")
    }

    /// 备份分应用放（0.8）：老布局挪进 claude/、挪一次就好、清理记录跟着改；没升级的电脑照样读；同一个会话两处都有只算一次；合集的键不变
    /// 左栏的目录：替身换成真实路径（~/Desktop/客户文档 → ~/伙伴云NAS/客户文档）、查不到的部分原样接上，抽象的文件夹归组
    static func pathTest() throws {
        let fm = FileManager.default
        let t = EchoPath.real(fm.temporaryDirectory.path) + "/echo-path-\(getpid())"
        defer { try? fm.removeItem(atPath: t) }
        try fm.createDirectory(atPath: t + "/NAS/客户文档/甲", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: t + "/桌面", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: t + "/桌面/客户文档", withDestinationPath: "../NAS/客户文档")
        check(EchoPath.real(t + "/桌面/客户文档/甲") == t + "/NAS/客户文档/甲", "替身没换成真实路径：\(EchoPath.real(t + "/桌面/客户文档/甲"))")
        check(EchoPath.real(t + "/桌面/客户文档/已删/乙") == t + "/NAS/客户文档/已删/乙", "查不到的部分应原样接上")
        check(EchoPath.real(t + "/没有/丙") == t + "/没有/丙", "不存在的路径应原样返回")
        let home = NSHomeDirectory()
        check(EchoPath.parts(home + "/.claude/jobs/d219103f/tmp/codex-x").comps == ["Codex 后台任务"], "Codex 后台任务没归组")
        check(EchoPath.parts(home + "/Documents/Codex/2026-09-25/ni-k").comps == ["Codex 临时对话"], "Codex 临时对话没归组")
        check(EchoPath.parts("/private/tmp/claude-501/x/scratchpad").comps == ["临时文件夹"], "临时文件夹没归组")
        check(EchoStats.project(home + "/Documents/New project") == "Codex 默认项目", "New project 没换名字")
    }

    /// ech mv：旧路径是指向新路径的软链时只挪会话、软链留在原处（新路径写软链路径或真实路径都认），普通文件夹照旧改名
    static func mvLinkTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.path + "/echo-mv-\(getpid())"   // 不解析软链：/var 本身是软链，下面拿真实路径再比一次
        defer { try? fm.removeItem(atPath: t) }
        try fm.createDirectory(atPath: t + "/code/NAS", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: t + "/桌面/旧", withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: t + "/桌面/NAS", withDestinationPath: t + "/code/NAS")
        let a = t + "/桌面/NAS", b = t + "/code/NAS"
        let r = EchoCLI.mvTarget(from: a, to: b)
        check(r.to == b && !r.moveFolder && r.link, "指向新路径的软链应只挪会话：\(r)")
        let r2 = EchoCLI.mvTarget(from: a, to: EchoPath.real(b))
        check(r2.to == EchoPath.real(b) && !r2.moveFolder && r2.link, "新路径写真实路径也应认出软链：\(r2)")
        // 两台电脑用户名不同，经 iCloud 同步的软链写相对路径（../code/NAS）
        try fm.createSymbolicLink(atPath: t + "/桌面/相对", withDestinationPath: "../code/NAS")
        let r3 = EchoCLI.mvTarget(from: t + "/桌面/相对", to: b)
        check(r3.to == b && !r3.moveFolder && r3.link, "相对路径的软链也应认出指向新路径：\(r3)")
        check(EchoCLI.mvTarget(from: t + "/桌面/旧", to: t + "/code") == (t + "/code/旧", true, false, false), "普通文件夹挪进已有的文件夹不对")
        check(EchoCLI.mvTarget(from: t + "/桌面/旧", to: t + "/桌面/新") == (t + "/桌面/新", true, false, false), "普通文件夹改名不对")
        // 新路径下原有的会话不算要挪的；执行后软链还在，新路径里没多出软链
        let other = { (id: String, cwd: String) in EchoSession(url: URL(fileURLWithPath: "/x/\(id).jsonl"), sessionId: id, computer: "别的电脑", size: 1, meta: EchoSessionMeta(title: id, cwd: cwd, start: "", end: "")) }
        let p = EchoDirMove.plan(from: a, to: b, sessions: [other("l1", a + "/子"), other("l2", b), other("l3", b + "/子")], moveFolder: r.moveFolder)
        check(p.skipped.map(\.sessionId) == ["l1"] && p.count == 0, "新路径下原有的会话被算进来了：\(p.skipped.map(\.sessionId))")
        _ = try EchoDirMove.run(p)
        check((try? fm.destinationOfSymbolicLink(atPath: a)) == b && !fm.fileExists(atPath: b + "/NAS"), "软链被挪走了")
    }

    /// ech：分段（开头、版本提交后、跨天、压缩）、版本号只认说明开头、引用的写法
    /// 移动 Codex 会话：只改假数据库里这一行的 cwd，改前有整份备份，记进移动记录；2 分钟内还在写的不动
    static func codexMoveTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响Codex移动-\(getpid())")
        try? fm.removeItem(at: t)
        try fm.createDirectory(at: t, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: t) }
        let dbURL = t.appendingPathComponent("state_5.sqlite")
        do {
            let db = try EchoDB(dbURL)
            try db.exec("CREATE TABLE threads (id TEXT PRIMARY KEY, cwd TEXT NOT NULL, title TEXT NOT NULL DEFAULT '')")
            try db.exec("INSERT INTO threads(id, cwd) VALUES ('c1', '/旧/项目'), ('c2', '/旧/项目'), ('c3', '/别处')")
        }
        let old = t.appendingPathComponent("old.jsonl"), fresh = t.appendingPathComponent("fresh.jsonl")
        try Data("{}".utf8).write(to: old); try Data("{}".utf8).write(to: fresh)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: old.path)
        func sess(_ id: String) -> EchoSession {
            EchoSession(url: t.appendingPathComponent(id + ".jsonl"), sessionId: id, computer: EchoPrefs.computerName, size: 1,
                        meta: EchoSessionMeta(title: id, cwd: "/旧/项目", start: "x", end: "x"), app: .codex)
        }
        let backups = t.appendingPathComponent("备份"), movedDir = t.appendingPathComponent("codex")
        try fm.createDirectory(at: movedDir, withIntermediateDirectories: true)
        let r = EchoCodexMove.move([sess("c1"), sess("c2")], to: "/新/项目", db: dbURL, backups: backups, movedDir: movedDir,
                                   original: { $0.sessionId == "c1" ? old : fresh })
        var cwd: [String: String] = [:]
        try EchoDB(dbURL, readonly: true).rows("SELECT id, cwd FROM threads") { cwd[$0.text(0)] = $0.text(1) }
        check(r.done.map(\.sessionId) == ["c1"] && r.error != nil, "应只移动 c1，c2 正在写应报错：\(r.done.map(\.sessionId))")
        check(cwd == ["c1": "/新/项目", "c2": "/旧/项目", "c3": "/别处"], "只该改 c1 那一行：\(cwd)")
        check(EchoMoved.load(movedDir) == ["c1": "/新/项目"], "应记进移动记录")
        let baks = (try? fm.contentsOfDirectory(atPath: backups.path)) ?? []
        var before = ""
        if let b = baks.first { try EchoDB(backups.appendingPathComponent(b), readonly: true).rows("SELECT cwd FROM threads WHERE id='c1'") { before = $0.text(0) } }
        check(baks.count == 1 && before == "/旧/项目", "改前应整份备份：\(baks)")
        let none = EchoCodexMove.move([sess("c9")], to: "/新/项目", db: dbURL, backups: backups, movedDir: movedDir, original: { _ in old })
        check(none.done.isEmpty && none.error != nil, "Codex 里没有的会话应报错")
    }

    static func echTest() throws {
        let rows = [
            #"{"type":"user","timestamp":"2026-11-20T02:00:00Z","uuid":"u1","message":{"role":"user","content":"开始做"},"origin":{"kind":"human"}}"#,
            #"{"type":"assistant","timestamp":"2026-11-20T02:01:00Z","uuid":"a1","message":{"id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"git commit -m \"v0.1.0 第一版\""}}]}}"#,
            #"{"type":"user","timestamp":"2026-11-20T02:01:01Z","uuid":"r1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","timestamp":"2026-11-20T02:02:00Z","uuid":"a2","message":{"id":"m2","role":"assistant","content":[{"type":"text","text":"提交好了。"}]}}"#,
            #"{"type":"user","timestamp":"2026-11-21T02:00:00Z","uuid":"u2","message":{"role":"user","content":"第二天接着做"},"origin":{"kind":"human"}}"#,
            #"{"type":"system","subtype":"compact_boundary","timestamp":"2026-11-21T03:00:00Z","uuid":"s1","compactMetadata":{"trigger":"manual"}}"#,
            #"{"type":"user","timestamp":"2026-11-21T03:00:01Z","uuid":"u3","isCompactSummary":true,"message":{"role":"user","content":"压缩后的总结。"}}"#,
            #"{"type":"user","timestamp":"2026-11-21T03:01:00Z","uuid":"u4","message":{"role":"user","content":"继续"},"origin":{"kind":"human"}}"#,
        ]
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("回响分段测试.jsonl")
        try rows.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: u) }
        let turns = try EchoExport.conversation(u, computer: "x").turns
        let segs = EchoIndex.segments(turns)
        check(segs.map(\.kind) == ["开头", "版本后", "跨天", "压缩"], "分段不对：\(segs.map(\.kind))")
        check(segs.first?.vers == ["0.1.0"] && segs.first?.l1 == 2, "第 1 段应在第 2 行的版本提交结束：\(segs.first.map { "\($0.vers) \($0.l1)" } ?? "")")
        check(segs.last?.head == "压缩后的总结。" && segs.last?.l0 == 7, "压缩段应从阶段总结开始：\(segs.last.map { "\($0.l0) \($0.head)" } ?? "")")
        check(EchoIndex.rows(turns).map(\.role) == ["我", "工具", "AI", "我", "总结", "我"], "进索引的行不对：\(EchoIndex.rows(turns).map(\.role))")
        check(EchoIndex.versionKey("后台接口 v0.14.2：会议改名撞名") == "后台接口 0.14.2", "模块版本号没认出")
        check(EchoIndex.versionKey("v0.8.1 左栏日期筛选") == "0.8.1", "开头的版本号没认出")
        check(EchoIndex.versionKey("合并「目录筛选」分支：v0.8.2") == nil, "合并提交不算版本")
        check(EchoIndex.versionKey("总览：提交按会话挂") == nil, "没有版本号的说明不该认出版本")
        check(segs[1].head == "提交好了。", "没有回顾、我也没说话的段应取最后一句回复：\(segs[1].head)")
        // 从这里分支：轮次按我的消息数；读到第 2 轮时没有第 3 轮的字，第 2 轮当中的压缩不算；读到第 3 轮时压缩前的只在摘要里
        check(EchoBranch.turnRange(turns, 1)! == (1, 4) && EchoBranch.turnRange(turns, 2)! == (5, 7) && EchoBranch.turnRange(turns, 3)!.end == Int.max
              && EchoBranch.turnRange(turns, 4) == nil, "分支的轮次范围不对")
        let b2 = EchoBranch.context(turns, 2, sid8: "abcd1234", cwd: "", commit: nil) ?? ""
        check(b2.hasPrefix("本会话接着之前的对话继续") && b2.contains("第二天接着做") && b2.contains("开始做") && !b2.contains("继续\n") && !b2.contains("压缩后的总结")
              && !b2.contains("abcd1234 ·") && !b2.contains("截到"), "读到第 2 轮的内容不对：\(b2)")
        let b3 = EchoBranch.context(turns, 3, sid8: "abcd1234", cwd: "", commit: ("0123456789", "/x/回响")) ?? ""
        check(b3.contains("压缩后的总结") && b3.contains("   继续") && !b3.contains("开始做") && b3.contains("提交 0123456（回响）"), "读到第 3 轮的内容不对：\(b3)")
        check(EchoBranch.parse("/ech context 7c41e2a9 12\n改用 SQLite 存")! == ("7c41e2a9", 12) && EchoBranch.parse("$ech context 7c41e2a9 3")?.turn == 3
              && EchoBranch.parse("ech context 7c41e2a9 3") == nil && EchoBranch.parse("/ech context 7c41e2a9") == nil, "分支提示词没认对")
        check(EchoBranch.parse("/ech context 7c41e2a9 2加 1")?.turn == 2, "轮次后面紧接着打字时没认出轮次")
        // 新会话自己的第一条消息：Claude 的斜杠命令、Codex 去掉环境说明
        let fb = FileManager.default.temporaryDirectory.appendingPathComponent("echo-branch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: fb, withIntermediateDirectories: true)
        let cl = fb.appendingPathComponent("a.jsonl"), cx = fb.appendingPathComponent("b.jsonl")
        try? #"{"type":"user","origin":{"kind":"human"},"message":{"role":"user","content":"<command-message>ech</command-message>\n<command-name>/ech</command-name>\n<command-args>context 7c41e2a9 2</command-args>"}}"#.appending("\n").write(to: cl, atomically: true, encoding: .utf8)
        try? [#"{"type":"session_meta","payload":{}}"#,
              #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>\n</environment_context>"}]}}"#,
              #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"/ech context 7c41e2a9 3  加 3\n"}]}}"#].joined(separator: "\n").appending("\n").write(to: cx, atomically: true, encoding: .utf8)
        check(EchoExport.firstUserText(cl) == "/ech context 7c41e2a9 2" && EchoExport.firstUserText(cx).flatMap(EchoBranch.parse)?.turn == 3, "新会话的第一条消息没读对")
        try? FileManager.default.removeItem(at: fb)
        check(EchoBranch.prompt(sid: "7c41e2a9-0000", turn: 3) == "/ech context 7c41e2a9 3", "分支提示词不对")
        check(segs[2].head == "第二天接着做", "我说的第一句够 6 个字时照旧用它：\(segs[2].head)")
        check(EchoIndex.versionKeys("公共层 v0.13.5、文件管理 v0.17.6、会议 v0.40.3：图标一张表") == ["公共层 0.13.5", "文件管理 0.17.6", "会议 0.40.3"], "开头并列的几个版本应都认出：\(EchoIndex.versionKeys("公共层 v0.13.5、文件管理 v0.17.6、会议 v0.40.3：图标一张表"))")
        check(EchoIndex.versionKeys("v0.8.1 左栏日期筛选，顺带提到 v0.8.0") == ["0.8.1"] && EchoIndex.versionKeys("总览：提交按会话挂").isEmpty, "说明中间提到的版本不算")
        // 按时间列会话时的版本：带着别的模块名的归到那个模块，按模块合起来写
        let mods: Set<String> = ["文件管理", "记录文件管理", "记录", "应用", "下载页换成应用", "主页", "公共层", ""]
        check(EchoCLI.canonical("记录文件管理 0.17.2", mods) == "文件管理 0.17.2" && EchoCLI.canonical("下载页换成应用 0.13.1", mods) == "应用 0.13.1" && EchoCLI.canonical("主页版本号改成 0.12.2", mods) == "主页 0.12.2", "带着别的模块名的应归到那个模块，先看结尾")
        check(EchoCLI.canonical("大应用改 0.14.0", mods.union(["大应用"])) == "应用 0.14.0", "归过去的名字里还带着模块名的接着归")
        check(EchoCLI.canonical("公共层 0.13.5", mods) == "公共层 0.13.5" && EchoCLI.canonical("0.8.1", mods) == "0.8.1", "本来就是模块名的、没有模块名的不动")
        // 版本识别出错的几种：冒号后面是一段说明、逗号后接着说话、只写号码的并列项、号码前是动作
        let vmods: Set<String> = ["公共层", "伙伴画布", "文件管理", "应用", "主页", "技能", "后台接口"]
        func names(_ subject: String) -> [String] { EchoCLI.versionNames([(subject: subject, repo: "甲项目")], vmods) }
        check(names("公共层：宽网页缩到放得下改记 v0.14.7，和伙伴画布那次的 v0.14.6 重号") == ["公共层 0.14.7"], "冒号后是说明的应算冒号前的模块，逗号后接着说话的不算：\(names("公共层：宽网页缩到放得下改记 v0.14.7，和伙伴画布那次的 v0.14.6 重号"))")
        check(names("文件管理：同名处理注释改指 v0.16.3 需求") == ["文件管理 0.16.3"] && names("应用页：下载和更新说明换成 0.18.0") == ["应用 0.18.0"], "冒号后的说明以动作结尾：\(names("文件管理：同名处理注释改指 v0.16.3 需求")) \(names("应用页：下载和更新说明换成 0.18.0"))")
        check(names("伙伴画布 v0.3.1、v0.4.0 已上线") == ["伙伴画布 0.3.1", "伙伴画布 0.4.0"], "只写号码的并列项应沿用前一个模块：\(names("伙伴画布 v0.3.1、v0.4.0 已上线"))")
        check(names("文件管理：视频页下线挪到 v0.4.1，v0.5.0 只下线预览页") == ["文件管理 0.4.1", "文件管理 0.5.0"], "并列项沿用冒号前的模块：\(names("文件管理：视频页下线挪到 v0.4.1，v0.5.0 只下线预览页"))")
        check(names("主页版本改号：搜索框光圈两条 v0.10.8、v0.10.9 和应用会话撞号") == ["主页 0.10.8", "主页 0.10.9"], "冒号后的名字归不到模块时算冒号前的：\(names("主页版本改号：搜索框光圈两条 v0.10.8、v0.10.9 和应用会话撞号"))")
        check(names("需求：v0.2.2 右键") == ["甲项目 0.2.2"] && names("方案：论文知识库 v0.1 架构") == ["论文知识库 0.1"], "冒号前不是模块的照旧")
        check(names("公共层 v0.4.1、v0.4.2，文件管理 v0.7.2") == ["公共层 0.4.1", "公共层 0.4.2", "文件管理 0.7.2"], "逗号后的短模块名照旧算：\(names("公共层 v0.4.1、v0.4.2，文件管理 v0.7.2"))")
        for (subject, want) in [("test: 增加2.5.0全量规格书回归基线", "甲项目 2.5.0"), ("记录2.5.0第一块发布与数据验收阻塞", "甲项目 2.5.0"), ("补 2.5.2 线上验收报告与截图", "甲项目 2.5.2"),
                                ("docs: record 2.3.0 release and acceptance", "甲项目 2.3.0"), ("应用版本升为 2.5.4", "应用 2.5.4"), ("主页版本号改成 0.12.2", "主页 0.12.2"),
                                ("2.4.1 签发规格书自动留存", "甲项目 2.4.1"), ("PhoneMode 1.6.1：选电脑时不显示", "PhoneMode 1.6.1"), ("需求：v0.2.2 右键给同事授权", "甲项目 0.2.2"),
                                ("验收记录改为 2.5.4", "甲项目 2.5.4"), ("技能页数据表：后台接口 v0.20.0 已上线", "后台接口 0.20.0")] {
            check(names(subject) == [want], "号码前写的是动作或说明：「\(subject)」应为 \(want)：\(names(subject))")
        }
        check(EchoCLI.versText(["文件管理 0.17.2", "公共层 0.13.5", "文件管理 0.17.3", "文件管理 0.17.4", "文件管理 0.18.0", "0.8.1"]) == "文件管理 0.17.2 至 0.18.0（4 个）、公共层 0.13.5、0.8.1", "版本应按模块合起来写：\(EchoCLI.versText(["文件管理 0.17.2", "公共层 0.13.5", "文件管理 0.17.3", "文件管理 0.17.4", "文件管理 0.18.0", "0.8.1"]))")
        // 会话里做的提交：按输出记提交号和说明，cd、git -C 到哪算哪，没提交成的不记，输出没了的按命令里的说明记
        func tool(_ cmd: String, _ result: String, error: Bool = false) -> EchoTurn {
            EchoTurn(role: .assistant, ts: "2026-11-20T02:01:00Z", blocks: [EchoBlock(kind: .tool, name: "Bash", input: ["command": cmd], result: result, isError: error, line: 2)], line: 2)
        }
        let cs = EchoIndex.commits([
            tool("cd /Users/other/code/甲/.worktrees/分支 && git add -A && git commit -m \"v0.2.0 第二版\"", "[分支 abc1234def] v0.2.0 第二版\n 2 files changed, 3 insertions(+)"),
            tool("git commit -qm '接着改'", ""),
            tool("git -C ../乙 commit -m \"乙 v1.0.0：发版\" && git commit -m \"再提交一次\"", "[main 1111111] 乙 v1.0.0：发版\n 1 file changed\n[分支 2222222] 再提交一次\n 1 file changed"),
            tool("git commit -m \"没东西可提交\"", "On branch main\nnothing to commit, working tree clean"),
            tool("git commit -m \"钩子拦下了\"", "error: 检查没过", error: true),
            tool("git log --oneline | head", "abc1234 v0.2.0 第二版"),
            tool("cd ~/skills; (cd 丙 && git commit -qm \"丙 v0.1.0：第一版\" && git log --oneline -1); (cd 丁 && git commit -qm \"丁（括号）也行\")", "3333333 丙 v0.1.0：第一版"),
            tool("git commit -qm \"回到 cd 过去的地方\"", ""),
        ], cwd: "/Users/other/code")
        check(cs.map(\.hash) == ["abc1234", "", "1111111", "2222222", "3333333", "", ""], "会话里的提交认得不对：\(cs.map(\.hash))")
        check(cs.map(\.subject) == ["v0.2.0 第二版", "接着改", "乙 v1.0.0：发版", "再提交一次", "丙 v0.1.0：第一版", "丁（括号）也行", "回到 cd 过去的地方"], "提交说明不对：\(cs.map(\.subject))")
        check(cs.map(\.dir) == ["/Users/other/code/甲/.worktrees/分支", "/Users/other/code/甲/.worktrees/分支", "/Users/other/code/甲/.worktrees/乙", "/Users/other/code/甲/.worktrees/分支",
                                "/Users/other/skills/丙", "/Users/other/skills/丁", "/Users/other/skills"], "提交所在的文件夹不对：\(cs.map(\.dir))")
        check(EchoStats.localized("/Users/other/code/甲") == NSHomeDirectory() + "/code/甲" && EchoStats.localized(NSHomeDirectory() + "/code/甲") == NSHomeDirectory() + "/code/甲" && EchoStats.localized("/tmp/x") == "/tmp/x", "另一台电脑的家目录应换成本机的")
        check(EchoStats.project("/Users/other/Desktop/回响测试用的大目录/项目甲/子目录") == "项目甲" && EchoStats.projectPath("/Users/other/Desktop/回响测试用的大目录/项目甲/子目录") == "回响测试用的大目录/项目甲", "另一台电脑上的路径应和本机的一样取项目")
        check(EchoCLI.iso("2026-11-20T02:00:00Z") == "2026-11-20T10:00:00+08:00" && EchoCLI.iso("2026-11-19T18:00:00-08:00") == "2026-11-20T10:00:00+08:00" && EchoCLI.iso("乱写") == "乱写", "JSON 里的时间应统一成北京时间")
        let help = EchoCLI.help
        let appOpts = EchoProviders.all.map(\.source.rawValue).joined(separator: "|")
        check(EchoCLI.commands.allSatisfy { help.contains("  ech " + ($0["command"] as? String ?? "?")) } && help.contains("ech list [--since 日期] [--until 日期] [--project 词] [--agent \(appOpts)] [--detail]") && help.contains("ech search <关键词>") && help.contains("ech segments <会话>") && !help.contains("ech find") && !help.contains("ech segs") && !help.contains("--app"), "用法说明应从 commands 生成，每条命令都有且不含已删除的旧命令与参数：\(help)")
        check(EchoCLI.main(["find", "测试"]) != 0 && EchoCLI.main(["segs", "s1"]) != 0, "已删除的 find/segs 子命令不应再保留兼容别名")
        check(EchoCLI.flagNames == ["help", "json", "tools", "dry-run", "detail"], "不带值的参数应从 commands 取：\(EchoCLI.flagNames.sorted())")
        let parsed = EchoCLI.Args(["list", "--detail", "--since", "7d", "--json"])
        check(parsed.flags == ["detail", "json"] && parsed.opt == ["since": "7d"], "参数解析：不带值的不该吃掉后面的词")
        check(EchoCLI.utcBound("2026-11-16", nextDay: false) == "2026-11-15T16:00:00" && EchoCLI.utcBound("2026-11-16", nextDay: true) == "2026-11-16T16:00:00", "北京时间的一天换成 UTC 的起止不对")
        check(EchoIndex.snippet("前面一些字 关键词 后面一些字", around: "关键词", before: 3, after: 3) == "…些字 关键词 后面…" && EchoIndex.snippet("没有这个词的一句话", around: "", before: 2, after: 2) == "没有这个", "摘句不对")
        check(EchoCLI.short("019d52b6-7616-72e1-9780-037355606bcd") == "019d52b6-7616" && EchoCLI.short("ce57ce36-7e31-45fd-b076-5262412dae73") == "ce57ce36", "引用的短写法不对")
        check(EchoCLI.splitRef("ce57ce36#L10-20") == ("ce57ce36", "L10-20") && EchoCLI.splitRef("ce57ce36").1 == nil, "引用拆不开")
        // 猜新位置：去掉序号后比共同的字，取最像的
        let fm = FileManager.default
        let t = EchoPath.real(fm.temporaryDirectory.path) + "/echo-guess-\(getpid())"
        defer { try? fm.removeItem(atPath: t) }
        for n in ["02 二期项目", "01 一期项目", "会议", "客户数据清洗", "team-doc-style", "服务器 cyanext/html-to-md-api", "a/b/c/d/深处"] { try fm.createDirectory(atPath: t + "/" + n, withIntermediateDirectories: true) }
        func g(_ n: String) -> EchoDirMove.Guess? { EchoDirMove.guess(t + "/" + n, spotlight: false) }
        check(g("项目二期") == .init(path: t + "/02 二期项目", moved: false), "没猜出改名为「02 二期项目」：\(String(describing: g("项目二期")))")
        check(g("客户资料") == nil, "不像的不该猜")
        check(g("html-to-md-api") == .init(path: t + "/服务器 cyanext/html-to-md-api", moved: true), "没猜出挪进了「服务器 cyanext」：\(String(describing: g("html-to-md-api")))")
        check(g("notes-api") == nil, "英文名按单词比，没有共同的单词不该猜（原来按字母比，html-to-md-api 猜成了 team-doc-style）")
        check(g("doc-style")?.path == t + "/team-doc-style", "英文名的单词都对上应猜出")
        check(g("old-style-guide") == nil, "只对上一个单词（不到 6 成）不该猜")
        check(g("客户项目") == nil, "只对上「客户」两个字（不到 6 成）不该猜成「客户数据清洗」")
        check(g("深处") == nil, "超过 3 层的同名文件夹不找")
        // 左栏搜索：拆词、摘句围着长词、整句出现时标整句，单个字不单独标
        check(EchoIndex.terms("主色定　B  靛蓝") == ["主色定", "B", "靛蓝"], "拆词不对：\(EchoIndex.terms("主色定　B  靛蓝"))")
        check(EchoIndex.anchor("B 主色定") == "主色定" && EchoIndex.anchor("靛蓝") == "靛蓝", "摘句应围着 3 个字以上的词")
        let cut = EchoSearchText.cut(String(repeating: "前", count: 40) + "\n关键词" + String(repeating: "后", count: 200), around: "关键词")
        check(cut.hasPrefix("…" + String(repeating: "前", count: 11) + " 关键词") && cut.hasSuffix("…"), "摘句应在关键词前留 12 个字：\(cut.prefix(20))")
        func lit(_ text: String, _ q: String) -> [String] { EchoSearchText.marks(text, q).map { String(text[$0]) } }
        check(lit("by 主色定 B（#00898A）", "主色定 B") == ["主色定 B"], "整句出现时应只标整句")
        check(lit("Bash 里主色定了", "主色定 B") == ["主色定"], "单个字不该单独标")
        check(EchoSearchText.matches("回响 日期筛选", "筛选 回响") && !EchoSearchText.matches("回响 日期筛选", "回响 搜索"), "会话名应几个词都有才算")
    }

    /// ech list：另一台电脑上提交的（本机没有这个仓库）从那台的提交记录里来，带项目名和版本；本机仓库里有的不重复算，会话里提交、哪台的仓库里都没有的（后来改写掉的）不算；
    /// --detail 带上各段；JSON 里的时间是北京时间。时间都从昨天算起（总览只看最近半年的提交）
    /// 提交记录进备份：写记录（相对路径、说明打码、不记远端、仓库不动），半年内按仓库重写、半年以前的留着，两台电脑的记录按提交号合并
    static func gitLogTest() throws {
        let fm = FileManager.default
        let r = fm.temporaryDirectory.appendingPathComponent("回响提交记录-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: r) }
        let repo = r.appendingPathComponent("仓库").path, comp = r.appendingPathComponent("备份/本机")
        try fm.createDirectory(atPath: repo + "/子", withIntermediateDirectories: true)
        @discardableResult func git(_ args: [String], date: Date? = nil) throws -> String {
            let p = Process(), out = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo, "-c", "user.name=测试", "-c", "user.email=test@example.com"] + args
            var env = ProcessInfo.processInfo.environment
            if let date { let s = ISO8601DateFormatter().string(from: date); env["GIT_AUTHOR_DATE"] = s; env["GIT_COMMITTER_DATE"] = s }
            p.environment = env
            p.standardOutput = out; p.standardError = FileHandle.nullDevice
            try p.run(); let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            return String(decoding: d, as: UTF8.self)
        }
        let now = Date()
        try git(["init", "-q"])
        try git(["remote", "add", "origin", "https://example.com/秘密的远端.git"])
        try "1".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try git(["add", "-A"]); try git(["commit", "-qm", "很早的一次"], date: now.addingTimeInterval(-86400 * 250))
        try "2\n3".write(toFile: repo + "/子/b.txt", atomically: true, encoding: .utf8)
        try git(["add", "-A"]); try git(["commit", "-qm", "带密钥 token=sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789"], date: now.addingTimeInterval(-86400))
        let status = try git(["status", "--porcelain"]), head = try git(["rev-parse", "HEAD"])
        check(EchoGitLog.write([repo + "/子"], computerDir: comp, now: now, keepTemp: true) == 1, "提交记录：应写一个仓库")
        let root = EchoGitLog.root(repo) ?? ""
        let url = EchoGitLog.file(comp, root: root)
        let raw = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let rec = try JSONDecoder().decode(EchoGitLog.Record.self, from: Data(raw.utf8))
        check(rec.root == root && rec.path.hasSuffix(repo) && rec.commits.count == 1 && rec.commits[0].f == ["子/b.txt"] && rec.commits[0].a == 2,
              "提交记录：只记半年内的，文件写相对仓库根的路径：\(rec.path) \(rec.commits)")
        check(!raw.contains("sk-ant-api03-abcdefghijklmnopqrstuvwxyz0123456789") && !raw.contains("example.com"), "提交记录：说明应打码，不记远端地址：\(raw)")
        check(try git(["status", "--porcelain"]) == status && (try git(["rev-parse", "HEAD"])) == head, "提交记录：仓库不该有变化")
        check(EchoGitLog.write([repo], computerDir: comp, now: now, keepTemp: true) == 0, "提交记录：仓库没变时不重写")
        // 同一个仓库克隆了几处：合起来写一个文件；临时文件夹里的不记
        let copy = r.appendingPathComponent("克隆").path
        let cl = Process(); cl.executableURL = URL(fileURLWithPath: "/usr/bin/git"); cl.arguments = ["clone", "-q", repo, copy]
        cl.standardError = FileHandle.nullDevice; try cl.run(); cl.waitUntilExit()
        try? fm.removeItem(at: url)
        check(EchoGitLog.write([repo, copy], computerDir: comp, now: now, keepTemp: true) == 1 && (try? fm.contentsOfDirectory(atPath: EchoGitLog.dir(comp).path))?.count == 1, "提交记录：同一个仓库的几份应合成一个文件")
        check(EchoGitLog.isTemp("/private/tmp/x/y") && EchoGitLog.isTemp("/tmp/a") && !EchoGitLog.isTemp(NSHomeDirectory() + "/code/a"), "提交记录：临时文件夹的判断不对")
        // 半年以前的留着；半年内按仓库重写，改写掉的去掉
        var old = rec
        old.commits.append(EchoGitLog.Item(h: String(repeating: "9", count: 40), d: "2020-01-01T00:00:00+08:00", s: "仓库里早就没了", a: 1, r: 0, f: []))
        try JSONEncoder().encode(old).write(to: url)
        try git(["commit", "-q", "--amend", "-m", "改写过的"], date: now.addingTimeInterval(-3600))
        EchoGitLog.write([repo], computerDir: comp, now: now, keepTemp: true)
        let rec2 = try JSONDecoder().decode(EchoGitLog.Record.self, from: Data(contentsOf: url))
        check(rec2.commits.map(\.s) == ["改写过的", "仓库里早就没了"], "提交记录：半年内按仓库重写、半年以前的留着：\(rec2.commits.map(\.s))")
        // 两台电脑的记录合并：同一个提交只算一次，本机仓库里有的不再加
        let a = EchoGitLog.Item(h: String(repeating: "a", count: 40), d: "2026-11-20T10:00:00+08:00", s: "两台都有", a: 1, r: 1, f: ["x"])
        let b = EchoGitLog.Item(h: String(repeating: "b", count: 40), d: "2026-11-20T11:00:00+08:00", s: "只在另一台", a: 1, r: 0, f: ["y"])
        let rA = EchoGitLog.Record(root: "r1", project: "甲", path: "/Users/其他/甲", updated: "", commits: [a])
        let rB = EchoGitLog.Record(root: "r1", project: "甲", path: "/Users/别人/甲", updated: "", commits: [a, b])
        let local = [EchoStats.Commit(h: String(repeating: "a", count: 40), p: "本机甲", d: a.d, s: a.s, a: 1, r: 1, f: ["r1/x"])]
        let m = EchoStats.merged(local, roots: ["r1": repo], records: [("一台", rA), ("另一台", rB)], since: "2026-11-01")
        check(m.map(\.s) == ["两台都有", "只在另一台"] && m[1].p == EchoStats.project(repo) && m[1].f == ["r1/y"], "提交记录：合并应按提交号去重，本机有这个仓库时按本机的项目：\(m.map { "\($0.s) \($0.p) \($0.f)" })")
        check(EchoStats.merged([], roots: [:], records: [("一台", rA)], since: "2026-11-21").isEmpty, "提交记录：起始日期以前的不算")
    }

    static func listTest() throws {
        let fm = FileManager.default
        let r = fm.temporaryDirectory.appendingPathComponent("回响列会话-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: r) }
        let base = (Date().timeIntervalSince1970 - 86400 * 1.5).rounded(.down)
        let f = ISO8601DateFormatter()
        func ts(_ sec: Double) -> String { f.string(from: Date(timeIntervalSince1970: base + sec)) }
        func user(_ id: String, _ cwd: String, _ sec: Double, _ text: String) -> String {
            #"{"type":"user","timestamp":"\#(ts(sec))","uuid":"u\#(id)\#(Int(sec))","sessionId":"\#(id)","cwd":"\#(cwd)","message":{"role":"user","content":"\#(text)"},"origin":{"kind":"human"}}"#
        }
        func commit(_ id: String, _ sec: Double, _ cmd: String, _ out: String) -> [String] {
            let n = "\(id)\(Int(sec))"
            return [#"{"type":"assistant","timestamp":"\#(ts(sec))","uuid":"a\#(n)","requestId":"q\#(n)","message":{"id":"m\#(n)","role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":20},"content":[{"type":"tool_use","id":"t\#(n)","name":"Bash","input":{"command":"\#(cmd)"}}]}}"#,
                    #"{"type":"user","timestamp":"\#(ts(sec + 1))","uuid":"r\#(n)","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t\#(n)","content":"\#(out)"}]}}"#]
        }
        func reply(_ id: String, _ sec: Double, _ text: String) -> String {
            #"{"type":"assistant","timestamp":"\#(ts(sec))","uuid":"x\#(id)\#(Int(sec))","requestId":"p\#(id)\#(Int(sec))","message":{"id":"n\#(id)\#(Int(sec))","role":"assistant","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":20},"content":[{"type":"text","text":"\#(text)"}]}}"#
        }
        func put(_ computer: String, _ id: String, _ rows: [String]) throws {
            let dir = r.appendingPathComponent("\(computer)/claude/projects/-p-\(id)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try (rows.joined(separator: "\n") + "\n").write(to: dir.appendingPathComponent("\(id).jsonl"), atomically: true, encoding: .utf8)
        }
        // 另一台电脑上的会话：本机没有这个仓库
        let far = "/Users/other/回响测试用的大目录/子目录/演示项目"
        try put("另一台", "s9", [user("s9", far, 0, "把演示项目改版做完并提交")]
            + commit("s9", 60, "cd \(far)/.worktrees/改版 && git commit -m \\\"演示 v0.2.0：改版\\\"", "[改版 abc1234] 演示 v0.2.0：改版\\n 1 file changed, 2 insertions(+)")
            + [reply("s9", 120, "改版提交好了。")])
        // 本机的会话：仓库在本机。「本机 v1.0.0：发版」仓库里有（会话里的输出没留下提交号）；「零碎改动」后来合掉了，仓库里没有；「还没拉到的」比仓库里最后一次提交晚
        let repo = r.appendingPathComponent("本机的仓库").path
        try fm.createDirectory(atPath: repo, withIntermediateDirectories: true)
        func git(_ args: [String], at sec: Double? = nil) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", repo, "-c", "user.name=测试", "-c", "user.email=test@example.com"] + args
            var env = ProcessInfo.processInfo.environment
            if let sec { env["GIT_AUTHOR_DATE"] = ts(sec); env["GIT_COMMITTER_DATE"] = ts(sec) }
            p.environment = env
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
        }
        try git(["init", "-q"])
        try "1".write(toFile: repo + "/a.txt", atomically: true, encoding: .utf8)
        try git(["add", "-A"])
        try git(["commit", "-qm", "本机 v1.0.0：发版"], at: 4000)
        try put("本机", "s8", [user("s8", repo, 0, "把零碎的提交合成一条再发版")]
            + commit("s8", 200, "git commit -m \\\"零碎改动\\\"", "[main deadbee] 零碎改动\\n 1 file changed")
            + commit("s8", 3990, "git commit -qm \\\"本机 v1.0.0：发版\\\"", "")
            + commit("s8", 9000, "git commit -m \\\"还没拉到的\\\"", "[main 1234567] 还没拉到的\\n 1 file changed"))
        // 复制出来的会话带着原会话的记录：同一次提交不再算一遍
        try put("另一台", "sa", [user("sa", far, 0, "把演示项目改版做完并提交")]
            + commit("sa", 60, "cd \(far)/.worktrees/改版 && git commit -m \\\"演示 v0.2.0：改版\\\"", "[改版 abc1234] 演示 v0.2.0：改版\\n 1 file changed, 2 insertions(+)")
            + [user("sa", far, 7200, "接着在复制出来的会话里聊"), reply("sa", 7260, "好的。")])
        let d = EchoPrefs.store, savedRoot = d.string(forKey: "backupRoot"), savedName = d.string(forKey: "computerName")
        defer {
            if let savedRoot { d.set(savedRoot, forKey: "backupRoot") } else { d.removeObject(forKey: "backupRoot") }
            if let savedName { d.set(savedName, forKey: "computerName") } else { d.removeObject(forKey: "computerName") }
        }
        EchoPrefs.backupRoot = r
        EchoPrefs.computerName = "本机"
        // 另一台电脑备份时写下的提交记录：演示项目只在那台有；本机仓库里那次发版那台也拉到了，只算一次
        let farRec = EchoGitLog.Record(root: "f00d" + String(repeating: "0", count: 36), project: "演示项目", path: far, updated: ts(0), commits: [
            EchoGitLog.Item(h: "abc1234" + String(repeating: "e", count: 33), d: ts(60), s: "演示 v0.2.0：改版", a: 2, r: 0, f: ["a.txt"])])
        try fm.createDirectory(at: r.appendingPathComponent("另一台/git"), withIntermediateDirectories: true)
        try JSONEncoder().encode(farRec).write(to: EchoGitLog.file(r.appendingPathComponent("另一台"), root: farRec.root))
        let sessions = EchoLibrary.scan(backupRoot: r)
        try EchoIndex.update(backupRoot: r, sessions: sessions)
        _ = EchoStats.build(sessions)
        let range = ["list", "--since", "4d"]
        let plain = try EchoCLI.list(EchoCLI.Args(range))
        func row(_ id: String, in text: String) -> String { text.split(separator: "\n").first { $0.hasSuffix(" · " + id) }.map(String.init) ?? "" }
        check(row("s9", in: plain).contains(" 子目录/演示项目 · "), "ech list：另一台电脑上的会话项目应按本机的规则取：\(plain)")
        check(row("s9", in: plain).contains("提交 1（演示项目） · 版本 演示 0.2.0"), "ech list：本机没有的仓库里的提交应从另一台的提交记录里来，带项目和版本：\(plain)")
        let here = EchoStats.project(repo)
        check(row("s8", in: plain).contains("提交 1（\(here)） · 版本 本机 1.0.0"), "ech list：仓库里有的照算，会话里提交、哪台的仓库里都没有的不算：\(plain)")
        check(!row("sa", in: plain).contains("· 提交 "), "ech list：复制出来的会话带着的提交不该再算一遍：\(plain)")
        check(plain.contains("提交 2 次。"), "ech list：合计的提交次数不对：\(plain)")
        check(!plain.contains("s9#1"), "ech list：不加 --detail 不列各段")
        let detail = try EchoCLI.list(EchoCLI.Args(range + ["--detail"]))
        check(detail.contains("s9#1") && detail.contains("版本 演示 0.2.0") && detail.contains("把演示项目改版做完并提交") && detail.contains("s9#2") && detail.contains("改版提交好了。"), "ech list --detail：应带上各段的引用、版本和做了什么：\(detail)")
        let j = try JSONSerialization.jsonObject(with: Data(try EchoCLI.list(EchoCLI.Args(range + ["--detail", "--json"])).utf8)) as? [String: Any]
        let one = (j?["sessions"] as? [[String: Any]])?.first { $0["session"] as? String == "s9" }, c = (one?["commits"] as? [[String: Any]])?.first
        check(c?["repo"] as? String == "演示项目" && c?["hash"] as? String == "abc1234" && c?["time"] as? String == EchoCLI.iso(ts(60)) && (c?["time"] as? String ?? "").hasSuffix("+08:00"), "ech list --json：提交应带项目，时间是北京时间：\(String(describing: c))")
        let seg1 = (one?["segs"] as? [[String: Any]])?.first
        check(one?["versions"] as? [String] == ["演示 0.2.0"] && one?["repos"] == nil && (one?["segs"] as? [[String: Any]])?.count == 2, "ech list --json --detail：应有版本和各段，项目只写在每次提交上：\(String(describing: one))")
        check(seg1?["ref"] as? String == "s9#1" && seg1?["versions"] as? [String] == ["演示 0.2.0"] && (seg1?["t0"] as? String ?? "").hasSuffix("+08:00"), "ech list --json --detail：每段带引用、版本（和会话那行同一套写法）、北京时间：\(String(describing: seg1))")
        // 总览数据和 ech 用同一份：另一台记录里的提交在总览数据里，改到的文件按仓库第一次提交加相对路径写
        let ov = (try? JSONSerialization.jsonObject(with: EchoStats.loadLast() ?? Data())) as? [String: Any]
        let demo = (ov?["commits"] as? [[String: Any]] ?? []).first { $0["s"] as? String == "演示 v0.2.0：改版" }
        check(demo?["f"] as? [String] == ["f00d00000000/a.txt"] && demo?["a"] as? Int == 2 && demo?["o"] as? String != nil, "总览数据：另一台记录里的提交应带增删行和文件，归到会话：\(String(describing: demo))")
        check(plain.contains("总览数据更新于 ") && detail.contains("索引更新于 "), "ech list：第一行应写数据是什么时候的")
        // --project：会话文件夹的路径和项目的写法都能比上，search 和 list 同一个比法
        func listed(_ word: String) throws -> Bool { !row("s9", in: try EchoCLI.list(EchoCLI.Args(range + ["--project", word]))).isEmpty }
        let byPath = try listed("回响测试用的大目录"), byProject = try listed("子目录/演示项目"), byNone = try listed("没有这个词")
        check(byPath && byProject && !byNone, "ech list --project：路径里的词、项目的写法都应比上：\(byPath) \(byProject) \(byNone)")
        func found(_ more: [String]) throws -> String { try EchoCLI.search(EchoCLI.Args(["search", "改版提交好了"] + more)) }
        let f1 = try found(["--project", "回响测试用的大目录"]), f2 = try found(["--project", "没有这个词"])
        check(f1.contains("s9#2") && f2.contains("没有找到"), "ech search --project：和 list 同一个比法：\(f1)")
        let f3 = try found(["--until", "30d"]), f4 = try found(["--since", "4d", "--until", "1d"])
        check(f3.contains("没有找到") && f4.contains("s9#2"), "ech search --until：只找这天以前的：\(f4)")
        let segsText = try EchoCLI.segments(EchoCLI.Args(["segments", "s9"]))
        check(segsText.contains("s9#1  第 ") && segsText.contains("版本 演示 0.2.0") && detail.contains("s9#1  第 "), "ech segments 和 ech list --detail 的分段应是同一种写法：\(segsText)")
    }

    /// 写操作的保护（需求 v0.17.0-写操作保护）：读不了就不判断、先备好再动本机那份、做到一半撤回、软链和不能动的文件夹不改名、
    /// 工具输出的文本打码和到期、备份记录合并着存、开着的不删
    static func guardTest() throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响保护-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: t) }
        func msg(_ sid: String, _ id: String, _ text: String, cwd: String = "/Users/a/p") -> String {
            #"{"type":"user","uuid":"\#(id)","sessionId":"\#(sid)","timestamp":"2026-10-01T00:00:00Z","cwd":"\#(cwd)","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# + "\n"
        }
        func put(_ u: URL, _ text: String, age: Double = 600) throws {
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: u.path)
        }
        let rm: (URL) throws -> Void = { try fm.removeItem(at: $0) }
        struct Stop: Error {}

        // 同一把锁在同一个线程里可以套着拿
        check(EchoBackupLock.hold { EchoBackupLock.hold { 1 } } == 1, "备份的锁：同一个线程里应能套着拿")

        // 读不了的会话不拿空集合去比
        let root = t.appendingPathComponent("备份"), srcA = t.appendingPathComponent("A/projects"), srcB = t.appendingPathComponent("B/projects")
        let claudeA = root.appendingPathComponent("A/claude"), claudeB = root.appendingPathComponent("B/claude")
        check((try? EchoRestore.messageIDs(t.appendingPathComponent("没有这个文件.jsonl"))) == nil, "消息编号：读不了应报错，不该给空集合")
        // 交接副本自己读不了（这里拿一个同名的文件夹冒充）：别的电脑备份里有这个会话，也不该当成「对方全有了」移走
        let badCopy = EchoHandoff.dir(claudeA).appendingPathComponent("g1.jsonl")
        try fm.createDirectory(at: badCopy, withIntermediateDirectories: true)
        try put(claudeB.appendingPathComponent("projects/-Users-a-p/g1.jsonl"), msg("g1", "u1", "第一句"))
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 0 && fm.fileExists(atPath: badCopy.path), "清理交接副本：副本读不了时不该移走")
        try fm.removeItem(at: badCopy)
        // 一条对话都没有的副本也不判断
        try put(badCopy, #"{"type":"summary","summary":"没有对话"}"# + "\n")
        check(EchoHandoff.cleanup(root: root, me: "A", source: srcA, trash: rm) == 0, "清理交接副本：副本里一条对话都没读到时不该移走")
        try fm.removeItem(at: badCopy)
        // 几台电脑都有的会话：有一份读不了时不比，都照常显示
        let m1 = EchoSession(url: URL(fileURLWithPath: "/x/A/m.jsonl"), sessionId: "m", computer: "A", size: 1, meta: EchoSessionMeta())
        let m2 = EchoSession(url: URL(fileURLWithPath: "/x/B/m.jsonl"), sessionId: "m", computer: "B", size: 1, meta: EchoSessionMeta())
        check(EchoMerge.apply([m1, m2], me: "A", ids: { $0.path.contains("/A/") ? nil : ["u1"] }).count == 2, "同一会话归组：有一份读不了时两份都该显示")

        // 同步替换：备份那份复制不下来时，本机这份不动
        let local = srcB.appendingPathComponent("-Users-b-p/r1.jsonl")
        try put(local, msg("r1", "u1", "本机这份"))
        try fm.createDirectory(at: local.deletingPathExtension(), withIntermediateDirectories: true)
        let rs = EchoSession(url: claudeA.appendingPathComponent("projects/-Users-a-p/r1.jsonl"), sessionId: "r1", computer: "A", size: 1, meta: EchoSessionMeta(title: "r1", cwd: "/Users/a/p", start: "", end: ""))
        var trashed = 0
        do { try EchoRestore.replace(rs, from: t.appendingPathComponent("不存在.jsonl"), local: local, open: { _ in false }, trash: { _ in trashed += 1 }); check(false, "同步替换：备份读不到应报错") } catch {}
        check(trashed == 0 && fm.fileExists(atPath: local.path) && ((try? fm.contentsOfDirectory(atPath: local.deletingLastPathComponent().path)) ?? []).allSatisfy { !$0.hasPrefix(".") },
              "同步替换：备份复制不下来时本机这份不该动，也不留临时文件")
        // 新写：复制到一半失败不留下半个同名目录
        let half = claudeA.appendingPathComponent("projects/-Users-a-p/r2")
        try fm.createDirectory(at: half.appendingPathComponent("subagents"), withIntermediateDirectories: true)   // 只有同名目录，会话文件不在
        let rs2 = EchoSession(url: half.appendingPathExtension("jsonl"), sessionId: "r2", computer: "A", size: 1, meta: EchoSessionMeta(title: "r2", cwd: "/Users/a/p", start: "", end: ""))
        let home2 = t.appendingPathComponent("本机项目").path
        try fm.createDirectory(atPath: home2, withIntermediateDirectories: true)
        do { _ = try EchoRestore.restore(rs2, to: home2, source: srcB, claudeDir: claudeB); check(false, "同步新写：会话文件不在应报错") } catch {}
        let dest2 = srcB.appendingPathComponent(EchoMove.projectDirName(EchoPath.resolve(home2)))
        check(((try? fm.contentsOfDirectory(atPath: dest2.path)) ?? []).isEmpty, "同步新写：没写成时不该留下同名目录：\((try? fm.contentsOfDirectory(atPath: dest2.path)) ?? [])")
        // 自动接手：没写成的不记成接过了，下次再接
        let hand = EchoHandoff.dir(claudeA).appendingPathComponent("r3.jsonl")
        try put(hand, msg("r3", "u1", "交出的会话"))
        let longDir = "/" + String(repeating: "长", count: 210)
        let got = EchoHandoff.receive(root: root, me: "B", source: srcB, claudeDir: claudeB, done: [], open: { _ in false }, trash: rm, guess: { _ in longDir })
        check(got.got.isEmpty && got.done.isEmpty, "自动接手：没写成时不该记成接过了：\(got.done)")
        let got2 = EchoHandoff.receive(root: root, me: "B", source: srcB, claudeDir: claudeB, done: [], open: { _ in false }, trash: rm, guess: { _ in nil })
        check(got2.done.count == 1, "自动接手：找不到本机文件夹的记一次，留给用户手动同步")
        try fm.removeItem(at: hand)
        // 交出：本机这份移不走时撤掉刚写的交接副本
        let orig = srcA.appendingPathComponent("-Users-a-p/h9.jsonl")
        try put(orig, msg("h9", "u1", "要交出的"))
        do { try EchoHandoff.handOff(original: orig, sessionId: "h9", claudeDir: claudeA, open: { _ in false }, trash: { _ in throw Stop() }); check(false, "交出：本机这份移不走应报错") } catch {}
        check(fm.fileExists(atPath: orig.path) && !fm.fileExists(atPath: EchoHandoff.dir(claudeA).appendingPathComponent("h9.jsonl").path), "交出：本机这份没移走时不该留下交接副本")

        // 手动删除：开着的不删；自动清理：轮到时又开着了、又写了的跳过
        let del = EchoDelete.Paths(original: orig, backup: claudeA.appendingPathComponent("projects/-Users-a-p/h9.jsonl"), record: nil, rel: "-Users-a-p/h9.jsonl")
        do { try EchoDelete.trash(del, open: { $0 == "h9" }, remove: { try rm($0); return nil }); check(false, "删除：正在 Claude 里开着的不该删") } catch {}
        check(fm.fileExists(atPath: orig.path), "删除：开着的会话还在")
        // 撤销删除：会话文件和同名目录放回原处，备份记录补回；原位置又有了同名的不覆盖
        let ubak = t.appendingPathComponent("撤销/备份/-p/u1.jsonl"), urec = t.appendingPathComponent("撤销/备份记录.json"), ubin = t.appendingPathComponent("撤销/废纸篓")
        try put(ubak, msg("u1", "u1", "要删的"))
        try fm.createDirectory(at: ubak.deletingPathExtension().appendingPathComponent("subagents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: ubin, withIntermediateDirectories: true)
        var urecord = EchoBackupRecord(); urecord.files = ["-p/u1.jsonl": EchoFileStamp(size: 1, mtime: 1), "-p/u1/subagents/a.jsonl": EchoFileStamp(size: 2, mtime: 2), "-p/别的.jsonl": EchoFileStamp(size: 3, mtime: 3)]
        try urecord.save(urec)
        let undoBin: (URL) throws -> URL? = { u in let d = ubin.appendingPathComponent(u.lastPathComponent); try fm.moveItem(at: u, to: d); return d }
        let un = try EchoDelete.trash(EchoDelete.Paths(original: nil, backup: ubak, record: urec, rel: "-p/u1.jsonl"), open: { _ in false }, remove: undoBin)
        check(!fm.fileExists(atPath: ubak.path) && EchoBackupRecord.load(urec).files.keys.sorted() == ["-p/别的.jsonl"], "撤销删除：删的时候没移走或备份记录没去掉")
        try EchoDelete.undo(un)
        check(fm.fileExists(atPath: ubak.path) && fm.fileExists(atPath: ubak.deletingPathExtension().appendingPathComponent("subagents").path) && EchoBackupRecord.load(urec).files.count == 3,
              "撤销删除：会话文件、同名目录、备份记录没放回")
        let un2 = try EchoDelete.trash(EchoDelete.Paths(original: nil, backup: ubak, record: urec, rel: "-p/u1.jsonl"), open: { _ in false }, remove: undoBin)
        try put(ubak, msg("u1", "u1", "又有了"))
        do { try EchoDelete.undo(un2); check(false, "撤销删除：原位置又有了同名的应报错") } catch {}
        check((try? String(contentsOf: ubak, encoding: .utf8))?.contains("又有了") == true, "撤销删除：原位置又有了同名的不该被覆盖")
        // 彻底删除：只删废纸篓里的；不在废纸篓的不动
        let left = un2.moves.filter { fm.fileExists(atPath: $0.to) }   // 上面撤销时放回了一部分
        do { try EchoDelete.purge(un2); check(false, "彻底删除：不在废纸篓里的应报错") } catch {}
        check(!left.isEmpty && left.allSatisfy { fm.fileExists(atPath: $0.to) }, "彻底删除：不在废纸篓里的不该删")
        let pbin = t.appendingPathComponent("撤销/.Trash")
        try fm.createDirectory(at: pbin, withIntermediateDirectories: true)
        let un3 = try EchoDelete.trash(EchoDelete.Paths(original: nil, backup: ubak, record: urec, rel: "-p/u1.jsonl"), open: { _ in false },
                                       remove: { u in let d = pbin.appendingPathComponent(u.lastPathComponent); try fm.moveItem(at: u, to: d); return d })
        try EchoDelete.purge(un3)
        check(!un3.moves.isEmpty && un3.moves.allSatisfy { !fm.fileExists(atPath: $0.to) }, "彻底删除：废纸篓里的没删掉")
        let cand = [EchoAutoDelete.Candidate(original: orig, rel: "-Users-a-p/h9.jsonl", bytes: 1)]
        check(EchoAutoDelete.run(cand, open: { _ in true }, remove: rm).count == 0 && fm.fileExists(atPath: orig.path), "自动清理：轮到时会话开着应跳过")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: orig.path)
        check(EchoAutoDelete.run(cand, open: { _ in false }, remove: rm).count == 0, "自动清理：轮到时 2 分钟内又写过应跳过")
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -600)], ofItemAtPath: orig.path)
        check(EchoAutoDelete.run(cand, open: { _ in false }, remove: rm).count == 1, "自动清理：没在用的照常移走")

        // 工具输出存成的文本：备份时逐行打码、修改时间照原文件，到期移走；已有的没打码的，规则变了全部重过时补上
        let src = t.appendingPathComponent("原会话"), comp = t.appendingPathComponent("备份/本机"), cdir = comp.appendingPathComponent("claude")
        let secret = "token=9f8e7d6c5b4a39281706f5e4d3c2b1a0"
        try put(src.appendingPathComponent("-p/s1.jsonl"), msg("s1", "u1", "读配置"), age: 3 * 86400)
        try put(src.appendingPathComponent("-p/s1/tool-results/out1.txt"), "第一行\n\(secret)\n第三行\n", age: 3 * 86400)
        try put(src.appendingPathComponent("-p/s1/tool-results/old.txt"), "很久以前的输出\n", age: 60 * 86400)
        try fm.createDirectory(at: cdir, withIntermediateDirectories: true)
        // 备份中途别处改了备份记录（删掉一条）：结束时不该拿开头读的那份盖回去
        var rec0 = EchoBackupRecord(); rec0.files["-别处/删掉的.jsonl"] = EchoFileStamp(size: 1, mtime: 1)
        try rec0.save(cdir.appendingPathComponent("备份记录.json"))
        var edited = false
        _ = try EchoBackup.run(items: EchoBackup.claudeItems(src), computerDir: cdir) { _, _ in
            if !edited { edited = true; try? EchoBackupRecord().save(cdir.appendingPathComponent("备份记录.json")) }
        }
        let recNow = EchoBackupRecord.load(cdir.appendingPathComponent("备份记录.json"))
        check(recNow.files["-别处/删掉的.jsonl"] == nil && recNow.files["-p/s1.jsonl"] != nil && recNow.lastSuccess != nil, "备份记录：中途别处删掉的键不该被盖回来，这次备份的要记上：\(recNow.files.keys.sorted())")
        let out1 = cdir.appendingPathComponent("projects/-p/s1/tool-results/out1.txt")
        let masked = (try? String(contentsOf: out1, encoding: .utf8)) ?? ""
        check(!masked.contains("9f8e7d6c5b4a39281706f5e4d3c2b1a0") && masked.contains(EchoSecrets.dots) && masked.hasPrefix("第一行\n") && masked.hasSuffix("第三行\n"), "工具输出的文本：备份时应逐行打码，别的行原样：\(masked)")
        let age1 = Date().timeIntervalSince((try? fm.attributesOfItem(atPath: out1.path)[.modificationDate] as? Date) ?? Date())
        check(abs(age1 - 3 * 86400) < 60, "工具输出的文本：备份里的修改时间应照原文件的，清理按它算哪天到期")
        let raw = cdir.appendingPathComponent("projects/-p/s1/tool-results/以前原样复制的.txt")
        try put(raw, "\(secret)\n", age: 86400)
        var gone: [String] = []
        let bin = t.appendingPathComponent("废纸篓")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let toBin: (URL) throws -> URL? = { u in gone.append(u.lastPathComponent); let d = bin.appendingPathComponent(UUID().uuidString + u.lastPathComponent); try fm.moveItem(at: u, to: d); return d }
        _ = try EchoClean.run(computerDir: comp, policy: EchoPolicy(), force: true, remove: toBin)
        check(gone.contains("old.txt") && !fm.fileExists(atPath: cdir.appendingPathComponent("projects/-p/s1/tool-results/old.txt").path), "清理：超过工具结果期限的输出文本应移走：\(gone)")
        check(!((try? String(contentsOf: raw, encoding: .utf8)) ?? secret).contains("9f8e7d6c5b4a39281706f5e4d3c2b1a0") && fm.fileExists(atPath: out1.path), "清理：规则变了全部重过时，以前原样复制的应补上打码，没到期的留着")

        // 目录改名：旧路径是软链（不指向新路径）不改；放数据的文件夹和包着它的不改；只改大小写可以
        let desk = t.appendingPathComponent("桌面").path, realDir = t.appendingPathComponent("真实/客户文档").path
        try fm.createDirectory(atPath: realDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: desk, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: desk + "/客户文档", withDestinationPath: realDir)
        let projects = t.appendingPathComponent("空的 projects")
        try fm.createDirectory(at: projects, withIntermediateDirectories: true)
        let linked = EchoDirMove.plan(from: desk + "/客户文档", to: desk + "/客户资料", sessions: [], moveFolder: true, projects: projects, backupProjects: projects)
        check(linked.refuse?.contains("软链") == true, "目录改名：旧路径是软链时应拒绝：\(linked.refuse ?? "没有拒绝")")
        do { _ = try EchoDirMove.run(linked); check(false, "目录改名：软链不该执行") } catch {}
        check(fm.fileExists(atPath: realDir) && (try? fm.destinationOfSymbolicLink(atPath: desk + "/客户文档")) == realDir, "目录改名：软链和它指向的文件夹都不该动")
        let h = "/Users/someone"
        check(EchoDirMove.refusal(from: h + "/.claude", to: h + "/别处", home: h, protected: [h + "/.claude"]) != nil
              && EchoDirMove.refusal(from: h + "/.claude/projects/x", to: h + "/y", home: h, protected: [h + "/.claude"]) != nil
              && EchoDirMove.refusal(from: h + "/文稿", to: h + "/文稿2", home: h, protected: [h + "/文稿/回响备份"]) != nil
              && EchoDirMove.refusal(from: h + "/a", to: h + "/.claude/a", home: h, protected: [h + "/.claude"]) != nil
              && EchoDirMove.refusal(from: h, to: h + "2", home: h, protected: []) != nil
              && EchoDirMove.refusal(from: h + "/code/项目", to: h + "/code/项目2", home: h, protected: [h + "/.claude"]) == nil,
              "目录改名：放数据的文件夹、它里面的、包着它的、主目录都不能动，普通文件夹能动")
        try fm.createDirectory(atPath: desk + "/abc", withIntermediateDirectories: true)
        let caseOnly = EchoDirMove.plan(from: desk + "/abc", to: desk + "/ABC", sessions: [], moveFolder: true, projects: projects, backupProjects: projects)
        _ = try EchoDirMove.run(caseOnly)
        check(((try? fm.contentsOfDirectory(atPath: desk)) ?? []).contains("ABC"), "目录改名：只改大小写应能改：\((try? fm.contentsOfDirectory(atPath: desk)) ?? [])")
        // 上次备份之后才开的会话（备份里还没有）：一起挪；正在写的算「有会话在用」，整个不动
        let oldDir = EchoPath.resolve(desk + "/项目"), newDir = EchoPath.resolve(desk + "/项目新")
        try fm.createDirectory(atPath: oldDir + "/子", withIntermediateDirectories: true)
        let proj2 = t.appendingPathComponent("projects2")
        let fresh = proj2.appendingPathComponent(EchoMove.projectDirName(oldDir + "/子")).appendingPathComponent("n1.jsonl")
        try put(fresh, msg("n1", "u1", "刚开的会话", cwd: oldDir + "/子"))
        try put(proj2.appendingPathComponent(EchoMove.projectDirName(oldDir + "别的")).appendingPathComponent("n2.jsonl"), msg("n2", "u1", "名字开头一样的另一个文件夹", cwd: oldDir + "别的"))
        let me = EchoPrefs.computerName
        var pl = EchoDirMove.plan(from: oldDir, to: newDir, sessions: [], moveFolder: true, projects: proj2, backupProjects: t.appendingPathComponent("备份/\(me)/claude/projects"))
        check(pl.groups[newDir + "/子"]?.map(\.sessionId) == ["n1"] && pl.count == 1 && pl.busy == nil, "目录改名：备份里还没有的会话应一起挪，名字开头一样的别的文件夹不算：\(pl.groups.mapValues { $0.map(\.sessionId) })")
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fresh.path)
        pl = EchoDirMove.plan(from: oldDir, to: newDir, sessions: [], moveFolder: true, projects: proj2, backupProjects: t.appendingPathComponent("备份/\(me)/claude/projects"))
        check(pl.busy?.sessionId == "n1", "目录改名：备份里还没有的会话正在写，也算有会话在用")
        do { _ = try EchoDirMove.run(pl); check(false, "目录改名：有会话在用不该执行") } catch {}
        check(fm.fileExists(atPath: oldDir), "目录改名：有会话在用时文件夹不动")

        // Codex 的库：一次操作只备份一次，同一秒的两份不互相盖
        let cdb = t.appendingPathComponent("state_5.sqlite"), baks = t.appendingPathComponent("库备份")
        do { let c = try EchoDB(cdb); try c.exec("CREATE TABLE threads(id TEXT PRIMARY KEY, cwd TEXT); INSERT INTO threads VALUES('c1','/旧')") }
        try EchoCodexMove.backupOnce(db: cdb, backups: baks)
        try EchoCodexMove.backupOnce(db: cdb, backups: baks)
        check(((try? fm.contentsOfDirectory(atPath: baks.path)) ?? []).count == 2, "Codex 库备份：同一秒的两份应都留着：\((try? fm.contentsOfDirectory(atPath: baks.path)) ?? [])")
        check((try? EchoDB(t.appendingPathComponent("不存在的库.sqlite"), create: false)) == nil && !fm.fileExists(atPath: t.appendingPathComponent("不存在的库.sqlite").path), "打开别的应用的库：不在时不该新建一个")

        // 文件夹后来换成了软链：改名、移动时现查，不用缓存里的旧结果
        let swap = t.appendingPathComponent("后来换成软链").path
        try fm.createDirectory(atPath: swap, withIntermediateDirectories: true)
        _ = EchoPath.real(swap)
        try fm.removeItem(atPath: swap)
        try fm.createSymbolicLink(atPath: swap, withDestinationPath: realDir)
        check(EchoPath.resolve(swap) == EchoPath.resolve(realDir), "路径解析：写操作应现查，认得后来换成的软链")

        // ech 的日期不写年份：还没到的那天指去年的
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let jan3 = cal.date(from: DateComponents(year: 2027, month: 1, day: 3, hour: 10))!
        func ymd(_ d: Date?) -> String { d.map { let c = cal.dateComponents([.year, .month, .day], from: $0); return "\(c.year!)-\(c.month!)-\(c.day!)" } ?? "nil" }
        check(ymd(EchoCLI.parseDay("12-28", cal, now: jan3)) == "2026-12-28" && ymd(EchoCLI.parseDay("01-02", cal, now: jan3)) == "2027-1-2" && ymd(EchoCLI.parseDay("2027-12-28", cal, now: jan3)) == "2027-12-28",
              "ech 的日期：1 月里写 12-28 应是刚过去的那个，写了年份的照写的")

        // 索引：文件没变、标题或文件夹变了只改这两项；再更新一遍不报错
        let ib = t.appendingPathComponent("索引用的备份/本机/claude/projects/-p/i1.jsonl")
        try put(ib, msg("i1", "u1", "索引里的会话"))
        func sess(_ title: String, _ cwd: String) -> EchoSession { EchoSession(url: ib, sessionId: "i1", computer: "本机", size: 1, meta: EchoSessionMeta(title: title, cwd: cwd, start: "", end: "")) }
        try EchoIndex.update(backupRoot: t, sessions: [sess("旧标题", "/旧文件夹")])
        let again = try EchoIndex.update(backupRoot: t, sessions: [sess("新标题", "/新文件夹")])
        var row: [String] = []
        try EchoIndex.open(readonly: true).rows("SELECT title, cwd FROM files WHERE sid='i1'") { row = [$0.text(0), $0.text(1)] }
        check(again.changed == 0 && row == ["新标题", "/新文件夹"], "索引：文件没变时标题和文件夹也要跟上，不用重新整理：\(row) 重做了 \(again.changed) 个")
    }

    /// 共享索引：样本记录收成的条目和预期一样（另一边的应用跑同一份样本）；接上只读新写的，写到一半的行等下一次；开头对不上整个重读；
    /// 挪了文件夹只改路径；root 对不上不写；新规则读的不碰；原记录不在了删行；两个同时追只留一份；
    /// 搜索时本机会话从共享索引取、不和备份索引重复，还没备份的新内容也找得到；请求记录在备份里换成占位、行号和原记录一样
    static func sharedTest(fixture: URL) throws {
        let fm = FileManager.default
        let dir = fixture.deletingLastPathComponent().appendingPathComponent("共享索引")
        let exp = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("预期.json"))) as! [String: Any]
        let want = exp["rows"] as! [[String: Any]]
        let t = fm.temporaryDirectory.appendingPathComponent("回响共享索引测试-\(UUID().uuidString)")
        let root = t.appendingPathComponent("projects"), sid = "0123abcd-0000-4000-8000-000000000001"
        var rec = root.appendingPathComponent("-Users-a-p/\(sid).jsonl")
        try fm.createDirectory(at: rec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: dir.appendingPathComponent("记录.jsonl"), to: rec)
        func reset() { for x in ["", "-wal", "-shm"] { try? fm.removeItem(atPath: EchoShared.url.path + x) } }
        reset()
        defer { reset(); try? fm.removeItem(at: t) }
        func append(_ u: URL, _ s: String) throws { let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
        func db() throws -> EchoDB { try EchoShared.open(root: root)!.db }
        func rows(_ id: String = sid) throws -> [[String: Any]] {
            var out: [[String: Any]] = []
            try db().rows("SELECT t.line, t.kind, t.text, t.off, t.ts, t.peer, t.agent FROM talk t JOIN src s ON s.id = t.src WHERE s.sid = ? ORDER BY t.off", [id]) {
                var d: [String: Any] = ["line": $0.int(0), "kind": $0.text(1), "text": $0.text(2), "off": $0.int(3), "ts": $0.text(4)]
                if !$0.text(5).isEmpty { d["peer"] = $0.text(5) }
                if !$0.text(6).isEmpty { d["agent"] = $0.text(6) }
                out.append(d)
            }
            return out
        }
        func src(_ id: String = sid) throws -> (done: Int, lines: Int, path: String, rules: Int)? {
            var r: (Int, Int, String, Int)?
            try db().rows("SELECT done, lines, path, rules FROM src WHERE sid = ?", [id]) { r = ($0.int(0), $0.int(1), $0.text(2), $0.int(3)) }
            return r
        }
        func minID() throws -> Int { var n = 0; try db().rows("SELECT min(id) FROM talk") { n = $0.int(0) }; return n }

        // 样本：每一种写法收成什么，和预期逐条一样；最后一行写到一半，不收
        let r1 = try EchoShared.catchUp(root: root)
        let got = try rows()
        check((got as NSArray).isEqual(to: want), "共享索引：样本收成的条目和预期不一样：\n  收到 \(got.map { "\($0["line"]!) \($0["kind"]!) \($0["text"]!)" })\n  预期 \(want.map { "\($0["line"]!) \($0["kind"]!) \($0["text"]!)" })")
        let s0 = try src()
        check(s0?.done == exp["done"] as? Int && s0?.lines == exp["lines"] as? Int && r1.changed == 1, "共享索引：应读到最后一个完整的行：\(String(describing: s0))")
        let perms = try fm.attributesOfItem(atPath: EchoShared.url.path)[.posixPermissions] as? Int
        let dperms = try fm.attributesOfItem(atPath: EchoShared.url.deletingLastPathComponent().path)[.posixPermissions] as? Int
        check(perms == 0o600 && dperms == 0o700, "共享索引：文件应 0600、文件夹应 0700：\(String(perms ?? 0, radix: 8)) \(String(dperms ?? 0, radix: 8))")
        let idle = try EchoShared.catchUp(root: root)
        check(idle.changed == 0, "共享索引：没有新内容时不该重读")

        // 接上：写完那一行、再写一句回复，只读新写的，原有的行不重插
        let id0 = try minID(), done0 = try src()!.done
        let reply = #"{"type":"assistant","timestamp":"2026-12-07T02:01:00.000Z","uuid":"a9","message":{"id":"m9","role":"assistant","content":[{"type":"text","text":"刚写的新回复"}]}}"#
        try append(rec, "\n" + reply + "\n")
        let r2 = try EchoShared.catchUp(root: root)
        let size = try fm.attributesOfItem(atPath: rec.path)[.size] as! Int
        let tail2 = try rows().suffix(2).map { $0["text"] as! String }, id0b = try minID()
        check(r2.bytes == size - done0 && r2.rows == 2 && tail2 == ["写到一半的行", "刚写的新回复"] && id0b == id0,
              "共享索引：接上时应只读新写的 \(size - done0) 字节、收 2 条：读了 \(r2.bytes)、收了 \(r2.rows)")

        // 开头对不上（换成了另一份）：整个重读
        let text = try String(contentsOf: rec, encoding: .utf8)
        try text.replacingOccurrences(of: "开始做共享索引", with: "开工做共享索引").appending(reply.replacingOccurrences(of: "a9", with: "a10") + "\n").write(to: rec, atomically: true, encoding: .utf8)
        try EchoShared.catchUp(root: root)
        let after = try rows()
        check(after.first?["text"] as? String == "开工做共享索引" && after.count == want.count + 3, "共享索引：开头对不上时应整个重读：\(after.count) 条")

        // 挪了文件夹：只改路径
        let moved = root.appendingPathComponent("-Users-a-q/\(sid).jsonl")
        try fm.createDirectory(at: moved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.moveItem(at: rec, to: moved); rec = moved
        let id1 = try minID(), r3 = try EchoShared.catchUp(root: root), s3 = try src(), id1b = try minID()
        check(s3.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path } == moved.resolvingSymlinksInPath().path && r3.changed == 0 && id1b == id1, "共享索引：挪了文件夹应只改路径：\(String(describing: s3))")

        // root 对不上：不写（测试里把原记录指到别处时，不会把真索引里的会话当成不在了删掉）
        let other = t.appendingPathComponent("别的projects")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let skipped = try EchoShared.catchUp(root: other).skipped, s4 = try src()
        check(skipped && s4 != nil, "共享索引：root 对不上时不该写")

        // 新规则读的会话：不碰；一天没人动（新版卸掉了）才当旧的重读
        try db().exec("UPDATE src SET rules = \(EchoShared.rules + 1), updated = \(Date().timeIntervalSince1970)")
        try append(rec, reply.replacingOccurrences(of: "a9", with: "a11") + "\n")
        let n0 = try rows().count
        try EchoShared.catchUp(root: root)
        let n1 = try rows().count
        check(n1 == n0, "共享索引：新规则读的会话不该碰")
        try db().exec("UPDATE src SET updated = \(Date().timeIntervalSince1970 - 2 * 86400)")
        try EchoShared.catchUp(root: root)
        let s5 = try src(), n2 = try rows().count
        check(s5?.rules == EchoShared.rules && n2 == n0 + 1, "共享索引：一天没人动的新规则会话应按自己的规则重读")

        // 原记录不在了：删行
        try fm.moveItem(at: rec, to: t.appendingPathComponent("挪走的.jsonl"))
        let r4 = try EchoShared.catchUp(root: root)
        let goneSrc = try src(), goneRows = try rows()
        check(r4.removed == 1 && goneSrc == nil && goneRows.isEmpty, "共享索引：原记录不在了应删掉这个会话的行")

        // 两个同时追：只留一份
        reset()
        try fm.moveItem(at: t.appendingPathComponent("挪走的.jsonl"), to: rec)
        var errs: [Error] = []
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 3) { _ in
            do { try EchoShared.catchUp(root: root) } catch { lock.lock(); errs.append(error); lock.unlock() }
        }
        var dup = -1
        try db().rows("SELECT count(*) - count(DISTINCT off) FROM talk") { dup = $0.int(0) }
        let together = try rows().count
        check(errs.isEmpty && dup == 0 && together == n0 + 1, "共享索引：几个同时追应只留一份：重复 \(dup) 条，共 \(together) 条，出错 \(errs)")

        // 请求记录在备份里换成一行占位：行数和原记录一样，占位再瘦身一遍不变
        let req = #"{"type":"api-request","timestamp":"2026-12-07T02:02:00.000Z","body":"请求参数"}"#
        let slimSrc = t.appendingPathComponent("带请求记录.jsonl"), slimOut = t.appendingPathComponent("瘦身后.jsonl"), again = t.appendingPathComponent("再瘦身.jsonl")
        try ([reply, req, reply.replacingOccurrences(of: "a9", with: "a12")].joined(separator: "\n") + "\n").write(to: slimSrc, atomically: true, encoding: .utf8)
        let s1 = try EchoSlim.slimFile(slimSrc, to: slimOut)
        let s2 = try EchoSlim.slimFile(slimOut, to: again)
        let outLines = try String(contentsOf: slimOut, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
        check(outLines.count == 4 && outLines[1] == #"{"type":"api-request","已清理":"请求记录"}"# && s1.droppedLines == 1, "瘦身：请求记录应换成一行占位、行数不变：\(outLines)")
        let d1 = try Data(contentsOf: slimOut), d2 = try Data(contentsOf: again)
        check(s2.droppedLines == 0 && d1 == d2, "瘦身：已经是占位的请求记录再瘦身一遍应不变")

        // 升级转换第 2 步：备份记录里去掉 Claude 的会话文件、追加记录里去掉它们，下次备份整份重写（行号和原记录对齐）；别的文件、别的应用不动
        let claudeDir = t.appendingPathComponent("转换/claude"), codexOut = t.appendingPathComponent("转换/codex/sessions/x.jsonl").path
        try fm.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let stamp = EchoFileStamp(size: 1, mtime: 1)
        var record = EchoBackupRecord(); record.files = ["-p/a.jsonl": stamp, "-p/a/subagents/b.jsonl": stamp, "-p/a/tool-results/c.txt": stamp]
        try record.save(claudeDir.appendingPathComponent("备份记录.json"))
        let inClaude = claudeDir.appendingPathComponent("projects/-p/a.jsonl").path
        let st = EchoAppend.State(off: 1, sig: "x", out: 1, git: nil, guardian: nil)
        EchoAppend.merge([inClaude: st, codexOut: st])
        check(EchoMigrate.realign(claudeDir), "升级转换：对齐行号应能做完")
        let left = EchoBackupRecord.load(claudeDir.appendingPathComponent("备份记录.json")).files.keys.sorted(), tails = EchoAppend.load()
        check(left == ["-p/a/tool-results/c.txt"] && tails[inClaude] == nil && tails[codexOut] != nil, "升级转换：应只去掉 Claude 会话文件的备份记录和追加记录：\(left) \(tails.keys.sorted())")
        EchoAppend.merge([codexOut: nil])

        // 搜索：本机会话从共享索引取，不和备份索引里的重复；还没备份的新内容、还没备份过的会话也找得到
        let backup = t.appendingPathComponent("备份/\(EchoPrefs.computerName)/claude/projects/-Users-a-q/\(sid).jsonl")
        try fm.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
        try EchoSlim.slimFile(dir.appendingPathComponent("记录.jsonl"), to: backup)
        let sess = EchoSession(url: backup, sessionId: sid, computer: EchoPrefs.computerName, size: 1, meta: EchoSessionMeta(title: "样本会话", cwd: "/Users/a/q", start: "", end: ""))
        try EchoIndex.update(backupRoot: t.appendingPathComponent("备份"), sessions: [sess])
        let sid2 = "0123abcd-0000-4000-8000-000000000002", rec2 = root.appendingPathComponent("-Users-a-q/\(sid2).jsonl")
        try (#"{"type":"user","timestamp":"2026-12-07T03:00:00.000Z","uuid":"z1","message":{"role":"user","content":"没备份过的会话说的话"},"origin":{"kind":"human"}}"# + "\n").write(to: rec2, atomically: true, encoding: .utf8)
        try EchoShared.catchUp(root: root)
        let ix = try EchoIndex.open(readonly: true)
        let old = try EchoIndex.search(ix, "粘贴的字", limit: 50), fresh = try EchoIndex.search(ix, "新回复", limit: 50), never = try EchoIndex.search(ix, "没备份过", limit: 50)
        let shortQ = try EchoIndex.search(ix, "粘贴", limit: 50)
        check(old.count == 1 && old[0].title == "样本会话" && old[0].fid > 0 && old[0].line == 6, "搜索：本机会话应只从共享索引出一处，带上备份里的标题和行号：\(old.map { "\($0.title) \($0.fid) \($0.line)" })")
        check(shortQ.count == 1, "搜索：两个字的词也应只出一处：\(shortQ.count)")
        check(fresh.count == 3 && fresh.allSatisfy { $0.title == "样本会话" && $0.role == "AI" }, "搜索：还没备份的新回复应找得到：\(fresh.map { "\($0.title) \($0.role) \($0.text)" })")
        check(never.count == 1 && never[0].fid < 0 && never[0].title.isEmpty && never[0].sid == sid2, "搜索：还没备份过的会话也应找得到：\(never.map { "\($0.fid) \($0.sid)" })")
        let codexOnly = try EchoIndex.search(ix, "粘贴的字", limit: 50, app: "codex")
        check(codexOnly.isEmpty, "搜索：只找 Codex 时不该带共享索引")

        // rules = 2：Antigravity 共享索引样本、增量追加、/rewind 重建、按来源路径前缀隔离清理与跨来源搜索
        check(EchoShared.rules == 2, "共享索引：接入 Antigravity 后规则版本应为 2")
        let agyExp = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("antigravity-预期.json"))) as! [String: Any]
        let agyWant = agyExp["rows"] as! [[String: Any]]
        let agyBrain = t.appendingPathComponent("antigravity-cli/brain")
        let agySid = "0123abcd-0000-4000-8000-000000000010"
        let agyRec = agyBrain.appendingPathComponent("\(agySid)/.system_generated/logs/transcript_full.jsonl")
        try fm.createDirectory(at: agyRec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: dir.appendingPathComponent("antigravity-记录.jsonl"), to: agyRec)
        // 子代理目录（由父会话 subagents/<subID>.json 登记）不应进共享索引
        let subSid = "0123abcd-0000-4000-8000-000000000099"
        let subMarker = agyBrain.appendingPathComponent("\(agySid)/.system_generated/subagents/\(subSid).json")
        try fm.createDirectory(at: subMarker.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: subMarker, atomically: true, encoding: .utf8)
        let subRec = agyBrain.appendingPathComponent("\(subSid)/.system_generated/logs/transcript_full.jsonl")
        try fm.createDirectory(at: subRec.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-09T01:03:10Z","content":"<USER_REQUEST>子代理内部任务</USER_REQUEST>"}"# + "\n").write(to: subRec, atomically: true, encoding: .utf8)

        let ra1 = try EchoShared.catchUp(root: root, extraRoots: [agyBrain])
        let agyGot = try rows(agySid)
        check((agyGot as NSArray).isEqual(to: agyWant), "共享索引(Antigravity)：样本条目应与预期一致：\n  收到 \(agyGot)\n  预期 \(agyWant)")
        let as0 = try src(agySid)
        check(as0?.done == agyExp["done"] as? Int && as0?.lines == agyExp["lines"] as? Int && ra1.changed == 1, "共享索引(Antigravity)：应读到最后一个完整行：\(String(describing: as0))")
        check((try src(subSid)) == nil, "共享索引(Antigravity)：子代理会话不应作为顶层会话入库")

        // 增量追加：写完最后半行，再新增一步回复
        try append(agyRec, "\n" + #"{"step_index":10,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-09T01:09:00Z","content":"增量新回复内容"}"# + "\n")
        let ra2 = try EchoShared.catchUp(root: root, extraRoots: [agyBrain])
        let agyTail = try rows(agySid).suffix(2).map { $0["text"] as! String }
        check(ra2.rows == 2 && agyTail == ["写到一半的行", "增量新回复内容"], "共享索引(Antigravity)：增量追加应只收新增 2 条：\(agyTail)")

        // 增量 /rewind：step_index 倒退时应自动整份重读，清掉被撤回的旧对话
        try append(agyRec, #"{"step_index":9,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-09T01:10:00Z","content":"撤回后替换的新回复"}"# + "\n")
        _ = try EchoShared.catchUp(root: root, extraRoots: [agyBrain])
        let agyTexts = try rows(agySid).map { $0["text"] as! String }
        check(agyTexts.contains("撤回后替换的新回复") && !agyTexts.contains("写到一半的行") && !agyTexts.contains("增量新回复内容"),
              "共享索引(Antigravity)：增量检测到 /rewind 应重读并剔除撤回内容：\(agyTexts)")

        // 按来源路径前缀隔离清理：只扫 Claude 目录时，不得误删 Antigravity 会话
        let raIsolated = try EchoShared.catchUp(root: root, extraRoots: [])
        let agyKept = try src(agySid)
        check(raIsolated.removed == 0 && agyKept != nil, "共享索引：只扫 Claude 目录时不得误删 Antigravity 记录")
        // 按来源筛选搜索：未备份的 Antigravity 会话可按 --agent antigravity 搜到，--agent claude 搜不到
        let agyHit = try EchoIndex.search(ix, "撤回后替换的新回复", limit: 10, app: "antigravity")
        let claudeMiss = try EchoIndex.search(ix, "撤回后替换的新回复", limit: 10, app: "claude")
        check(agyHit.count == 1 && agyHit[0].app == "antigravity" && agyHit[0].sid == agySid && claudeMiss.isEmpty,
              "搜索：共享索引应按路径区分 Antigravity 与 Claude：\(agyHit.map { "\($0.app):\($0.sid)" })")

        // 删除 Antigravity 原文件并在带 agyBrain 扫描时应准确清理
        try fm.removeItem(at: agyRec)
        let raClean = try EchoShared.catchUp(root: root, extraRoots: [agyBrain])
        let agyGoneSrc = try src(agySid), agyGoneRows = try rows(agySid)
        check(raClean.removed == 1 && agyGoneSrc == nil && agyGoneRows.isEmpty, "共享索引：负责目录内失踪的 Antigravity 会话应被清理")
    }

    /// 只处理新增的行：原会话只在末尾变长时，备份接着上次的写、索引只换新增的行，结果和整份重做逐字节一样（在哪一行切开都一样，
    /// 跨在两次备份之间的 git 提交也一样）；原会话前面变了、备份文件被换过时整份重写
    static func appendTest(fixture: URL) throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.appendingPathComponent("回响追加-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: t) }
        var policy = EchoPolicy(); policy.now = EchoTime.parse("2026-11-21T00:00:00Z")!
        let dir = fixture.deletingLastPathComponent()
        func lines(_ u: URL) throws -> [String] { try String(contentsOf: u, encoding: .utf8).split(separator: "\n").map { $0 + "\n" } }
        func append(_ u: URL, _ s: String) throws { let h = try FileHandle(forWritingTo: u); try h.seekToEnd(); try h.write(contentsOf: Data(s.utf8)); try h.close() }
        // 一个会话放进原会话的位置：Claude 的放 projects/-p/，Codex 的放 sessions/年/月/日/
        func place(_ base: URL, codex: Bool) -> (src: URL, items: () throws -> [EchoBackup.Item], out: URL) {
            let comp = base.appendingPathComponent("备份/本机/\(codex ? "codex" : "claude")")
            if codex {
                let name = "rollout-2026-09-01T02-00-00-cx-1.jsonl"
                return (base.appendingPathComponent("codex/sessions/2026/09/01/" + name), { EchoBackup.codexItems(base.appendingPathComponent("codex")) },
                        comp.appendingPathComponent("sessions/2026/09/01/" + name))
            }
            return (base.appendingPathComponent("projects/-p/s.jsonl"), { try EchoBackup.claudeItems(base.appendingPathComponent("projects")) }, comp.appendingPathComponent("projects/-p/s.jsonl"))
        }
        for (name, codex) in [("清理规则.jsonl", false), ("各类记录.jsonl", false), ("codex-样例.jsonl", true)] {
            let all = try lines(dir.appendingPathComponent(name))
            let ref = t.appendingPathComponent("整份-\(name)")
            try fm.createDirectory(at: t, withIntermediateDirectories: true)
            try all.joined().write(to: t.appendingPathComponent("原-\(name)"), atomically: true, encoding: .utf8)
            try EchoSlim.slimFile(t.appendingPathComponent("原-\(name)"), to: ref, policy: policy)
            let want = try Data(contentsOf: ref)
            var resumed = 0, firsts = 0
            for k in 1..<all.count {
                let base = t.appendingPathComponent("\(name)-\(k)"), p = place(base, codex: codex)
                try fm.createDirectory(at: p.src.deletingLastPathComponent(), withIntermediateDirectories: true)
                try all[..<k].joined().write(to: p.src, atomically: true, encoding: .utf8)
                let first = try EchoBackup.run(items: p.items(), computerDir: p.out.pathComponents.contains("codex") ? base.appendingPathComponent("备份/本机/codex") : base.appendingPathComponent("备份/本机/claude"), policy: policy)
                try append(p.src, all[k...].joined())
                let second = try EchoBackup.run(items: p.items(), computerDir: base.appendingPathComponent("备份/本机/\(codex ? "codex" : "claude")"), policy: policy)
                if first.copied == 1 { firsts += 1; resumed += second.appended }
                check(second.copied == 1 && (try? Data(contentsOf: p.out)) == want, "\(name) 在第 \(k) 行切开：接着写的备份应和整份重写的一样")
            }
            check(firsts > 0 && resumed == firsts, "\(name)：第一次写过的，第二次都应只接新增的行（\(resumed)/\(firsts)）")
        }

        // 原会话前面变了（长度不变）、备份文件被换过（清理换了占位）：整份重写，结果照样对
        let all = try lines(dir.appendingPathComponent("清理规则.jsonl"))
        let want = try Data(contentsOf: t.appendingPathComponent("整份-清理规则.jsonl"))
        for (k, what) in [(6, "原会话前面变了"), (6, "备份文件被换过")] {
            let base = t.appendingPathComponent("变了-\(what)"), p = place(base, codex: false), comp = base.appendingPathComponent("备份/本机/claude")
            try fm.createDirectory(at: p.src.deletingLastPathComponent(), withIntermediateDirectories: true)
            var head = all[..<k].joined()
            if what == "原会话前面变了" { head = head.replacingOccurrences(of: "旧回复", with: "别的回") }
            try head.write(to: p.src, atomically: true, encoding: .utf8)
            _ = try EchoBackup.run(items: p.items(), computerDir: comp, policy: policy)
            if what == "原会话前面变了" { try all[..<k].joined().write(to: p.src, atomically: true, encoding: .utf8) }
            else { try append(p.out, "\n") }
            try append(p.src, all[k...].joined())
            let r = try EchoBackup.run(items: p.items(), computerDir: comp, policy: policy)
            check(r.copied == 1 && r.appended == 0 && (try? Data(contentsOf: p.out)) == want, "\(what)：应整份重写，和整份重写的结果一样（只接了 \(r.appended) 个）")
        }

        // 索引：备份文件只在末尾变长时只换新增的行（原有的行不重插），结果和整个重建的一样
        let ib = t.appendingPathComponent("索引/本机/claude/projects/-p/ia.jsonl"), full = t.appendingPathComponent("索引/本机/claude/projects/-p/ib.jsonl")
        try fm.createDirectory(at: ib.deletingLastPathComponent(), withIntermediateDirectories: true)
        let rows = try lines(fixture)
        func sess(_ u: URL, _ sid: String) -> EchoSession { EchoSession(url: u, sessionId: sid, computer: "本机", size: 1, meta: EchoSessionMeta(title: sid, cwd: "/p", start: "", end: "")) }
        func dump(_ u: URL) throws -> (lines: [String], segs: [String], commits: [String], first: Int) {
            let db = try EchoIndex.open(readonly: true)
            var fid = 0, l: [String] = [], g: [String] = [], c: [String] = [], first = 0
            try db.rows("SELECT id FROM files WHERE path=?", [u.path]) { fid = $0.int(0) }
            try db.rows("SELECT line, role, ts, text, id FROM lines WHERE fid=? ORDER BY line, id", [fid]) { l.append("\($0.int(0))|\($0.text(1))|\($0.text(2))|\($0.text(3))"); if first == 0 { first = $0.int(4) } }
            try db.rows("SELECT n, l0, l1, t0, t1, head, kind FROM segs WHERE fid=? ORDER BY n", [fid]) { r in g.append((0..<7).map { r.text(Int32($0)) }.joined(separator: "|")) }
            try db.rows("SELECT line, hash, subject, dir FROM commits WHERE fid=? ORDER BY line", [fid]) { r in c.append((0..<4).map { r.text(Int32($0)) }.joined(separator: "|")) }
            return (l, g, c, first)
        }
        try rows[..<20].joined().write(to: ib, atomically: true, encoding: .utf8)
        try EchoIndex.update(backupRoot: t, sessions: [sess(ib, "ia")])
        let before = try dump(ib)
        try append(ib, rows[20...].joined())
        try rows.joined().write(to: full, atomically: true, encoding: .utf8)
        try EchoIndex.update(backupRoot: t, sessions: [sess(ib, "ia"), sess(full, "ib")])
        let a = try dump(ib), b = try dump(full)
        check(a.lines == b.lines && a.segs == b.segs && a.commits == b.commits, "索引：只换新增的行后应和整个重建的一样")
        check(before.first > 0 && a.first == before.first && a.lines.count > before.lines.count, "索引：原有的行不该删了重插")
        // 全文索引只收对话：工具调用默认找不到，带上工具（roles 为 nil）逐行比对能找到；对话照常走全文索引
        let tool = a.lines.first { $0.split(separator: "|")[1] == "工具" }.map { String($0.split(separator: "|")[3].prefix(12)) } ?? ""
        let talk = a.lines.first { $0.split(separator: "|")[1] == "AI" }.map { String($0.split(separator: "|", maxSplits: 3)[3].prefix(6)) } ?? ""
        let sdb = try EchoIndex.open(readonly: true)
        func found(_ q: String, _ roles: [String]?) throws -> Bool { try EchoIndex.search(sdb, q, limit: 50, roles: roles).contains { $0.sid == "ia" } }
        check(tool.count >= 3 && talk.count >= 3, "样例里应有工具调用和回复：\(tool) \(talk)")
        check(try found(tool, nil) && !(try found(tool, ["我", "AI"])) && (try found(talk, ["我", "AI"])) && (try found(talk, nil)), "搜索：工具调用只在带上工具时找到，对话两种都找到")
        // 前面变了的整个重做
        try rows.joined().replacingOccurrences(of: "\"timestamp\":\"2026-11-20T01", with: "\"timestamp\":\"2026-11-19T01").write(to: ib, atomically: true, encoding: .utf8)
        try append(ib, "\n")
        try EchoIndex.update(backupRoot: t, sessions: [sess(ib, "ia"), sess(full, "ib")])
        check(try dump(ib).first != a.first, "索引：备份文件前面变了应整个重做")
    }

    /// 上次备份之后又有新内容的会话：大小或修改时间和备份记录对不上的算，新开的算，空会话、子代理记录不算
    static func pendingTest() throws {
        let fm = FileManager.default
        let r = fm.temporaryDirectory.appendingPathComponent("回响没备份的-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: r) }
        let src = r.appendingPathComponent("原会话"), dir = r.appendingPathComponent("备份/本机/claude")
        func put(_ rel: String, _ text: String) throws {
            let u = src.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
        }
        func line(_ id: String, _ text: String) -> String {
            #"{"type":"user","uuid":"u-\#(id)","sessionId":"\#(id)","timestamp":"2026-11-20T00:00:00Z","cwd":"/tmp/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# + "\n"
        }
        try put("-p/旧的.jsonl", line("旧的", "备份过"))
        try put("-p/变了.jsonl", line("变了", "备份过"))
        try put("-p/新开.jsonl", line("新开", "还没备份"))
        try put("-p/空的.jsonl", #"{"type":"summary","summary":"只有一条系统记录"}"# + "\n")
        try put("-p/旧的/subagents/agent-1.jsonl", line("子代理", "子代理记录不算"))
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var record = EchoBackupRecord()
        for f in try EchoBackup.claudeItems(src) where f.rel.hasSuffix("旧的.jsonl") || f.rel.hasSuffix("变了.jsonl") { record.files[f.rel] = f.stamp }
        try record.save(dir.appendingPathComponent("备份记录.json"))
        try put("-p/变了.jsonl", line("变了", "备份过") + line("变了", "又聊了一句"))
        let got = Set(EchoBackup.pending([(.claude, dir)], origins: [.claude: src]).map(\.sid))
        check(got == ["变了", "新开"], "没备份的会话：变了的、新开的算，没变的、空会话、子代理记录不算，实际 \(got.sorted())")
        check(EchoBackup.pending([], origins: [.claude: src]).isEmpty, "没备份的会话：没勾选要备份的应用时不提醒")
    }

    /// 在设置里选备份位置：选进了某台电脑的备份文件夹、或里面 claude/ 这一级时，改用放各台电脑的那一级；
    /// 升级转换第 1 步：以前设错过的（多套了一层电脑名）改回来，多套那层的备份挪回来，做完不再做
    static func backupRootTest() throws {
        let fm = FileManager.default
        let r = fm.temporaryDirectory.appendingPathComponent("回响备份位置-\(UUID().uuidString)").standardizedFileURL
        defer { try? fm.removeItem(at: r) }
        let mac = r.appendingPathComponent("本机"), nested = mac.appendingPathComponent("本机")
        func put(_ rel: String, _ text: String, at base: URL, age: Double = 0) throws {
            let u = base.appendingPathComponent(rel)
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: u, atomically: true, encoding: .utf8)
            if age > 0 { try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: u.path) }
        }
        func line(_ id: String, _ text: String) -> String {
            #"{"type":"user","uuid":"u-\#(id)","sessionId":"\#(id)","timestamp":"2026-11-20T00:00:00Z","cwd":"/tmp/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# + "\n"
        }
        // 设错之前：本机的备份；设错之后写进多套的那层：s1 更新了，s3 是新会话（原会话之后被自动清理，只在这层有）
        try put("备份日志.jsonl", "{\"a\":1}\n", at: mac)
        try put("claude/备份记录.json", "{}", at: mac)
        try put("claude/projects/-p/s1.jsonl", line("s1", "旧"), at: mac, age: 3600)
        try put("claude/projects/-p/s2.jsonl", line("s2", "只在本机"), at: mac)
        try EchoMoved.add(["s1": "/x"], mac.appendingPathComponent("claude"))
        try EchoDeleted.add([EchoDeletedSession(sid: "a", t: "删掉的 a", cwd: "/p", c: "本机", deleted: "2026-11-01T00:00:00Z", days: [:])], mac)
        try put("备份日志.jsonl", "{\"b\":2}\n", at: nested)
        try put("claude/备份记录.json", "{}", at: nested)
        try put("claude/projects/-p/s1.jsonl", line("s1", "新"), at: nested)
        try put("claude/projects/-p/s3.jsonl", line("s3", "只在多套的那层"), at: nested)
        try EchoMoved.add(["s3": "/y"], nested.appendingPathComponent("claude"))
        try EchoDeleted.add([EchoDeletedSession(sid: "b", t: "删掉的 b", cwd: "/p", c: "本机", deleted: "2026-11-21T00:00:00Z", days: [:])], nested)

        check(EchoLayout.sharedRoot(r).path == r.path, "备份位置：放各台电脑的那一级原样用")
        check(EchoLayout.sharedRoot(mac).path == r.path, "备份位置：选了电脑的备份文件夹改用上一级")
        check(EchoLayout.sharedRoot(mac.appendingPathComponent("claude")).path == r.path, "备份位置：选了电脑里的 claude/ 改用放各台电脑的那一级")
        let fresh = r.appendingPathComponent("新文件夹")
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        check(EchoLayout.sharedRoot(fresh).path == fresh.path, "备份位置：新建的空文件夹原样用")
        try fm.removeItem(at: fresh)

        let d = EchoPrefs.store, savedRoot = d.string(forKey: "backupRoot"), savedName = d.string(forKey: "computerName"), savedStep = EchoPrefs.migrated
        defer {
            if let savedRoot { d.set(savedRoot, forKey: "backupRoot") } else { d.removeObject(forKey: "backupRoot") }
            if let savedName { d.set(savedName, forKey: "computerName") } else { d.removeObject(forKey: "computerName") }
            EchoPrefs.migrated = savedStep
        }
        EchoPrefs.backupRoot = r
        EchoPrefs.computerName = "本机"
        // 记做到第几步：做完的不再做，新装（没备份过）从 removedUpTo 接着做到最后一步
        EchoPrefs.migrated = 0
        let msg = EchoMigrate.runPending()
        check(msg == nil && EchoPrefs.migrated == EchoMigrate.steps.last?.id && EchoPrefs.backupRoot.path == r.path, "升级转换：做完应记下做到最后一步")
        check(EchoMigrate.removedUpTo == 1 && !EchoMigrate.bridge.isEmpty, "升级转换：已删掉到期的第 1 步，应标明 removedUpTo 与中间版")
        check(EchoMigrate.steps.allSatisfy { $0.id > EchoMigrate.removedUpTo } && EchoMigrate.steps.map(\.id) == Array((EchoMigrate.removedUpTo + 1)...(EchoMigrate.removedUpTo + EchoMigrate.steps.count)),
              "升级转换：留着的步骤编号应接着删掉的往下排")
        // 删掉前 3 步以后：用过的旧电脑挡下（要先装中间版），新装的直接当作做过了，做过的照常
        check(EchoMigrate.gate(migrated: 1, usedBefore: true, removedUpTo: 3) == (true, 1), "升级转换：用过、没做到删掉的那几步的应挡下")
        check(EchoMigrate.gate(migrated: 0, usedBefore: false, removedUpTo: 3) == (false, 3), "升级转换：新装的应直接当作做过了删掉的那几步")
        check(EchoMigrate.gate(migrated: 4, usedBefore: true, removedUpTo: 3) == (false, 4), "升级转换：做过的照常往后做")
        // 备份日志每行带版本和做到第几步
        let logDir = r.appendingPathComponent("日志")
        EchoBackupLog.append(logDir, [["t": "2026-11-30T00:00:00Z", "app": "claude"]])
        let logged = EchoBackupLog.load(logDir).last
        check(logged?["step"] as? Int == EchoPrefs.migrated && logged?["ver"] != nil, "备份日志：每行应带版本和转换做到第几步：\(String(describing: logged))")
        // 到期提醒：当前版本（build.sh 的 VERSION，开发期间是上一个发出去的版本）到了 removeAfter，提醒去看两台电脑的备份日志
        if let v = ProcessInfo.processInfo.environment["ECHO_APP_VERSION"] {
            for s in EchoMigrate.steps where !EchoRelease.isNewer(s.removeAfter, than: v) {
                print("  注意：升级转换第 \(s.id) 步到期了（\(s.removeAfter) 已发），各台电脑的备份日志 step 都到 \(s.id) 以上就删，见开发说明「升级时的转换」")
            }
        }
    }

    /// 备份布局：各台电脑的 claude/projects、codex/sessions；同一台电脑两个文件夹编码下都有同一个会话时只留最后写过的；
    /// 移动记录照用；合集的键是备份文件相对备份目录的路径（不写 claude/ 这一级）；清理找得到 claude/ 里的会话
    static func layoutTest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("回响布局-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func session(_ dir: URL, _ sid: String, _ text: String, age: Double) throws {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let u = dir.appendingPathComponent(sid + ".jsonl")
            try (#"{"type":"user","uuid":"\#(sid)-\#(text)","timestamp":"2026-11-20T00:00:00Z","cwd":"/tmp/p","origin":{"kind":"human"},"message":{"role":"user","content":"\#(text)"}}"# + "\n")
                .write(to: u, atomically: true, encoding: .utf8)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: u.path)
        }
        let me = root.appendingPathComponent("本机"), other = root.appendingPathComponent("另一台")
        try session(me.appendingPathComponent("claude/projects/-旧"), "s1", "旧文件夹里的", age: 86400)
        try session(me.appendingPathComponent("claude/projects/-新"), "s1", "新文件夹里的", age: 60)
        try session(other.appendingPathComponent("claude/projects/-p"), "s2", "另一台的", age: 60)
        try EchoMoved.add(["s2": "/tmp/挪过"], other.appendingPathComponent("claude"))
        let list = EchoLibrary.scan(backupRoot: root)
        let s1 = list.first { $0.sessionId == "s1" }, s2 = list.first { $0.sessionId == "s2" }
        check(list.count == 2 && s1?.url.path.contains("/-新/") == true, "备份布局：同一台电脑两个文件夹下都有的会话只留最后写过的，实际 \(list.map(\.url.path))")
        check(s2?.projectPath == "/tmp/挪过", "备份布局：移动记录照用")
        check((try EchoClean.run(computerDir: me, policy: EchoPolicy(), dryRun: true)).files == 2, "备份布局：清理应找到 claude/ 里的会话")
    }

    /// Codex：sessions 和 archived_sessions（含 .zst）解压后按日期放进 sessions/年/月/日/，复制 session_index；
    /// 自动清理只挑到期、备份完整的会话文件，不动 session_index；x.jsonl.zst 不会把同名的 x.jsonl 当目录删
    static func codexBackupTest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("echo-codex-\(getpid())")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("codex源"), dir = root.appendingPathComponent("备份/机/codex"), bin = root.appendingPathComponent("废纸篓")
        let a = src.appendingPathComponent("sessions/2026/09/01/rollout-2026-09-01T10-00-00-aaa.jsonl")
        let z = src.appendingPathComponent("archived_sessions/rollout-2026-10-02T10-00-00-bbb.jsonl.zst")
        for d in [a.deletingLastPathComponent(), z.deletingLastPathComponent(), bin] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let line = #"{"timestamp":"2026-09-01T02:00:00.000Z","type":"session_meta","payload":{"id":"aaa","cwd":"/tmp","source":"vscode"}}"# + "\n"
            + #"{"timestamp":"2026-09-01T02:00:01.000Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"装一下补丁"}]}}"# + "\n"
        try line.write(to: a, atomically: true, encoding: .utf8)
        let plain = z.deletingPathExtension()   // 临时写一份未压缩的，用 zstd 压成 .zst
        try line.replacingOccurrences(of: "aaa", with: "bbb").write(to: plain, atomically: true, encoding: .utf8)
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/zstd"); p.arguments = ["-q", "--rm", plain.path]
        try p.run(); p.waitUntilExit()
        try "{\"id\":\"aaa\",\"thread_name\":\"改过的名字\"}\n".write(to: src.appendingPathComponent("session_index.jsonl"), atomically: true, encoding: .utf8)
        let old = Date(timeIntervalSinceNow: -40 * 86400)
        for f in [a, z] { try fm.setAttributes([.modificationDate: old], ofItemAtPath: f.path) }

        let items = EchoBackup.codexItems(src)
        let r = try EchoBackup.run(items: items, computerDir: dir)
        let outA = dir.appendingPathComponent("sessions/2026/09/01/rollout-2026-09-01T10-00-00-aaa.jsonl")
        let outZ = dir.appendingPathComponent("sessions/2026/10/02/rollout-2026-10-02T10-00-00-bbb.jsonl")
        check(r.copied == 3 && fm.fileExists(atPath: outA.path) && (try? String(contentsOf: outZ, encoding: .utf8))?.contains("bbb") == true
              && fm.fileExists(atPath: dir.appendingPathComponent("session_index.jsonl").path),
              "Codex 备份：两个会话应解压到 sessions/年/月/日/、复制 session_index，实际写了 \(r.copied)")
        // 备份后又改过的不清理
        try line.appending(line).write(to: a, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: a.path)
        let c = EchoAutoDelete.codexCandidates(source: src, dir: dir, days: 30)
        check(c.map(\.original.lastPathComponent) == ["rollout-2026-10-02T10-00-00-bbb.jsonl.zst"], "Codex 自动清理：只挑备份完整、到期的，实际 \(c.map(\.rel))")
        try line.write(to: z.deletingPathExtension(), atomically: true, encoding: .utf8)   // 同名的 x.jsonl 文件
        var moved: [String] = []
        let res = EchoAutoDelete.run(c, remove: { u in moved.append(u.lastPathComponent); try fm.moveItem(at: u, to: bin.appendingPathComponent(u.lastPathComponent)) })
        check(res.count == 1 && moved == [z.lastPathComponent] && fm.fileExists(atPath: z.deletingPathExtension().path)
              && fm.fileExists(atPath: src.appendingPathComponent("session_index.jsonl").path),
              "Codex 自动清理：只挪会话文件，不动同名的 .jsonl 和 session_index，实际挪了 \(moved)")
        let list = EchoLibrary.scan(backupRoot: root.appendingPathComponent("备份"))
        check(list.count == 2 && list.first { $0.sessionId == "aaa" }?.meta.title == "改过的名字" && list.allSatisfy { $0.app == .codex },
              "Codex 列表：两个会话都在、标题取 session_index，实际 \(list.map { $0.sessionId + "「" + $0.meta.title + "」" })")
    }

    /// 自动删除：只挑超过期限、备份完整（连同名目录）、没开着的；只删原会话，备份不动
    static func autoDeleteTest() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("echo-autodel-\(getpid())")
        defer { try? fm.removeItem(at: root) }
        let src = root.appendingPathComponent("claude/projects"), comp = root.appendingPathComponent("备份/机")
        let bin = root.appendingPathComponent("废纸篓")
        for d in [src.appendingPathComponent("-p/s4/subagents"), comp.appendingPathComponent("projects/-p"), bin] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        let old = Date(timeIntervalSinceNow: -40 * 86400)
        var record = EchoBackupRecord()
        func make(_ rel: String, backed: Bool = true, at: Date = old) throws {
            let f = src.appendingPathComponent(rel)
            try Data("x\n".utf8).write(to: f)
            try fm.setAttributes([.modificationDate: at], ofItemAtPath: f.path)
            if backed {
                let b = comp.appendingPathComponent("projects").appendingPathComponent(rel)
                try fm.createDirectory(at: b.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x\n".utf8).write(to: b)
                let v = try f.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                record.files[rel] = EchoFileStamp(size: Int64(v.fileSize!), mtime: v.contentModificationDate!.timeIntervalSince1970)
            }
        }
        try make("-p/s1.jsonl")                                  // 该删
        try make("-p/s2.jsonl", backed: false)                   // 没备份
        try make("-p/s3.jsonl", at: Date(timeIntervalSinceNow: -5 * 86400))   // 最近用过
        try make("-p/s4.jsonl"); try make("-p/s4/subagents/a.jsonl", backed: false)   // 子代理记录没备份
        try make("-p/s5.jsonl")                                  // 正开着
        try record.save(comp.appendingPathComponent("备份记录.json"))
        let list = EchoAutoDelete.candidates(source: src, computerDir: comp, days: 30, open: { $0 == "s5" })
        check(list.map(\.rel) == ["-p/s1.jsonl"], "自动删除：只该挑 s1，实际 \(list.map(\.rel))")
        let r = EchoAutoDelete.run(list, remove: { try fm.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) })
        check(r.count == 1 && !fm.fileExists(atPath: src.appendingPathComponent("-p/s1.jsonl").path), "自动删除：s1 应移走")
        check(fm.fileExists(atPath: comp.appendingPathComponent("projects/-p/s1.jsonl").path), "自动删除：备份不应动")
    }

    /// 关闭 Claude 的自动清理：只改 cleanupPeriodDays，其余一字不动；没有就加上；坏文件不改
    static func claudeSettingsTest() throws {
        let fm = FileManager.default
        let f = fm.temporaryDirectory.appendingPathComponent("echo-settings-\(getpid()).json")
        defer { try? fm.removeItem(at: f) }
        let cases: [(String, String)] = [
            ("{\n  \"model\": \"opus\",\n  \"cleanupPeriodDays\": 30,\n  \"x\": [1, 2]\n}\n", "{\n  \"model\": \"opus\",\n  \"cleanupPeriodDays\": 36500,\n  \"x\": [1, 2]\n}\n"),
            ("{\n    \"model\": \"opus\"\n}\n", "{\n    \"cleanupPeriodDays\": 36500,\n    \"model\": \"opus\"\n}\n"),
            ("{\"model\":\"opus\"}", "{\"cleanupPeriodDays\": 36500, \"model\":\"opus\"}"),
            ("{}", "{\"cleanupPeriodDays\": 36500}"),
        ]
        for (before, want) in cases {
            try before.write(to: f, atomically: true, encoding: .utf8)
            try EchoClaudeSettings.setCleanupDays(36500, url: f)
            let got = try String(contentsOf: f, encoding: .utf8)
            check(got == want, "改 settings.json 不对：\(before.debugDescription) → \(got.debugDescription)")
        }
        try? fm.removeItem(at: f)
        try EchoClaudeSettings.setCleanupDays(36500, url: f)
        check(EchoClaudeSettings.cleanupDays(f) == 36500, "没有 settings.json 时应新建")
        try "{ 坏的".write(to: f, atomically: true, encoding: .utf8)
        let failed = (try? EchoClaudeSettings.setCleanupDays(36500, url: f)) == nil
        let still = try String(contentsOf: f, encoding: .utf8)
        check(failed && still == "{ 坏的", "坏文件不应改")
    }

    /// 用不显示的窗口画界面再存图：不切屏幕、不装应用就能看设置页、首次设置

    /// 瘦身和消息显示对照预期文件（tests/expected/）：每个样例瘦身的结果逐字节一样，整理出的对话（原会话和瘦身后的各一份）一样。
    /// 规则只在 Swift 里写，改了规则用 --update 重新生成，预期文件的改动就是规则的变化，提交前看一遍
    static func expectTest(_ fixtures: URL, _ expected: URL, update: Bool) throws {
        let fm = FileManager.default
        var policy = EchoPolicy()
        if let n = ProcessInfo.processInfo.environment["ECHO_NOW"], let d = EchoTime.parse(n) { policy.now = d }
        try fm.createDirectory(at: expected, withIntermediateDirectories: true)
        let dir = fm.temporaryDirectory.appendingPathComponent("echo-expect-\(getpid())")   // 瘦身结果用样例的文件名（会话 ID 取文件名）
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func shown(_ u: URL) throws -> Data {
            try JSONSerialization.data(withJSONObject: try EchoExport.conversation(u, computer: "测试机").json(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        }
        /// 和预期一样吗；不一样时写出第几行开始不同。update 时直接换成这次的
        func same(_ got: Data, _ name: String) {
            let f = expected.appendingPathComponent(name)
            if update { try? got.write(to: f); return }
            guard let want = try? Data(contentsOf: f) else { check(false, "没有预期文件 \(name)，先用 --update 生成"); return }
            guard got != want else { return }
            let g = String(decoding: got, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            let w = String(decoding: want, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            let n = (0..<min(g.count, w.count)).first { g[$0] != w[$0] } ?? min(g.count, w.count)
            check(false, "\(name) 和预期不一样，从第 \(n + 1) 行起：\(n < g.count ? String(g[n].prefix(160)) : "（没有了）")\n    预期：\(n < w.count ? String(w[n].prefix(160)) : "（没有了）")")
        }
        let files = ((try? fm.contentsOfDirectory(at: fixtures, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }.sorted { $0.path < $1.path }
        for f in files {
            let base = f.deletingPathExtension().lastPathComponent, tmp = dir.appendingPathComponent(f.lastPathComponent)
            try EchoSlim.slimFile(f, to: tmp, policy: policy)
            same(try Data(contentsOf: tmp), base + ".瘦身.jsonl")
            same(try shown(f), base + ".显示.json")
            same(try shown(tmp), base + ".瘦身后显示.json")   // 备份里的样子（占位）也要整理得对
        }
        print("  对照预期 \(files.count) 个样例" + (update ? "，已重新生成" : ""))
    }

    static func backup(_ dir: URL) throws {
        for n in 1...2 {
            let r = try EchoBackup.run(items: EchoBackup.claudeItems(EchoBackup.source), computerDir: dir)
            print(String(format: "  第 %d 遍：%d 个文件，写入 %d，跳过 %d，失败 %d，%.0fMB → %.0fMB，%.1f 秒",
                         n, r.total, r.copied, r.skipped, r.failures.count, Double(r.bytesIn) / 1e6, Double(r.bytesOut) / 1e6, r.seconds))
            for f in r.failures.prefix(5) { print("    \(f.path)：\(f.message)") }
        }
    }

    /// 量打开一个会话的耗时：整理、转 JSON、会话列表扫描
    static func timeExport(_ url: URL) throws {
        var t = Date()
        let d = try EchoExport.export(url, computer: "测试机")
        let a = Date().timeIntervalSince(t); t = Date()
        let data = try JSONSerialization.data(withJSONObject: d)
        let b = Date().timeIntervalSince(t); t = Date()
        _ = try EchoSessionScan.read(url)
        let c = Date().timeIntervalSince(t)
        print(String(format: "  整理 %.2f 秒，转 JSON %.2f 秒（%.1fMB，%d 条），扫描标题 %.2f 秒", a, b, Double(data.count) / 1e6, (d["turns"] as! [Any]).count, c))
    }

    static func rules() {
        let cases: [(String, EchoBackupRule.Action)] = [
            ("-Users-me-x/a1.jsonl", .slim),
            ("-Users-me-x/a1/subagents/agent-1.jsonl", .slim),
            ("-Users-me-x/a1/subagents/agent-1.meta.json", .copy),
            ("-Users-me-x/memory/MEMORY.md", .copy),
            ("-Users-me-x/a1/tool-results/b85a7fvd9.txt", .mask),   // 工具输出存成的文本：逐行打码
            ("-Users-me-x/a1/custom-title.json", .copy),
            ("-Users-me-x/a1/tool-results/pdf-1c1a/page-01.jpg", .skip),
            ("-Users-me-x/a1/tool-results/pdf-1c1a/page-01.PNG", .skip),
            ("-Users-me-x/a1/tool-results/a.pdf", .skip),
            ("-Users-me-x/.DS_Store", .skip),
        ]
        for (rel, want) in cases { check(EchoBackupRule.action(for: rel) == want, "备份规则 \(rel) 应为 \(want)") }
        print("  备份规则 \(cases.count) 条")
    }

    /// 改名：只在末尾追加一行，已有内容逐字节不变；custom-title.json 有才改；写到一半时不写
    static func renameTest(fixture: URL) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("echo-rename-\(getpid())")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("s1"), withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("s1.jsonl")
        let body = Data("{\"type\":\"user\",\"uuid\":\"u1\",\"timestamp\":\"2026-11-20T01:00:00.000Z\",\"origin\":{\"kind\":\"human\"},\"message\":{\"content\":\"你好\"}}\n".utf8)
        try body.write(to: f)
        try Data("{\"customTitle\":\"旧名\"}".utf8).write(to: dir.appendingPathComponent("s1/custom-title.json"))
        try EchoRename.appendTitle(to: f, sessionId: "s1", title: " 新名 \"引号\" / 斜杠 ")
        let after = try Data(contentsOf: f)
        check(after.prefix(body.count) == body, "改名后原有内容变了")
        let last = String(decoding: after.dropFirst(body.count), as: UTF8.self)
        let obj = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: String]
        check(obj == ["type": "custom-title", "customTitle": "新名 \"引号\" / 斜杠", "sessionId": "s1"] && last.hasSuffix("\n"), "改名追加的行不对：\(last)")
        check(try EchoSessionScan.read(f).title == "新名 \"引号\" / 斜杠", "改名后列表标题没变")
        check((try EchoExport.export(f, computer: "x")["meta"] as! [String: Any])["title"] as? String == "新名 \"引号\" / 斜杠", "改名后对话标题没变")
        let side = try String(contentsOf: dir.appendingPathComponent("s1/custom-title.json"), encoding: .utf8)
        check(side.contains("新名"), "custom-title.json 没改")
        // 最后一行写到一半：不写，报错
        let fh = try FileHandle(forWritingTo: f); try fh.seekToEnd(); try fh.write(contentsOf: Data("{\"type\":\"assi".utf8)); try fh.close()
        let before = try Data(contentsOf: f)
        check((try? EchoRename.appendTitle(to: f, sessionId: "s1", title: "再改")) == nil, "写到一半时应该报错")
        check(try Data(contentsOf: f) == before, "写到一半时不应该动文件")

        // 删除：原会话和备份连同目录移走，备份记录去掉；还在写的不删
        let home = dir.appendingPathComponent("claude/-p"), bak = dir.appendingPathComponent("备份/机/projects/-p"), bin = dir.appendingPathComponent("废纸篓")
        for d in [home.appendingPathComponent("x1/subagents"), bak.appendingPathComponent("x1/subagents"), bin] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        for d in [home, bak] {
            try body.write(to: d.appendingPathComponent("x1.jsonl"))
            try body.write(to: d.appendingPathComponent("x1/subagents/a.jsonl"))
            try body.write(to: d.appendingPathComponent("x2.jsonl"))
        }
        let old = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: home.appendingPathComponent("x1.jsonl").path)
        let rec = dir.appendingPathComponent("备份/机/备份记录.json")
        let stamp = EchoFileStamp(size: 1, mtime: 1)
        try EchoBackupRecord(lastSuccess: nil, files: ["-p/x1.jsonl": stamp, "-p/x1/subagents/a.jsonl": stamp, "-p/x2.jsonl": stamp]).save(rec)
        var n = 0
        let mv: (URL) throws -> Void = { u in n += 1; try FileManager.default.moveItem(at: u, to: bin.appendingPathComponent("\(n)-\(u.lastPathComponent)")) }
        try EchoDelete.trash(.init(original: home.appendingPathComponent("x1.jsonl"), backup: bak.appendingPathComponent("x1.jsonl"), record: rec, rel: "-p/x1.jsonl"), remove: { try mv($0); return nil })
        let fm = FileManager.default
        check(!fm.fileExists(atPath: home.appendingPathComponent("x1.jsonl").path) && !fm.fileExists(atPath: home.appendingPathComponent("x1").path), "原会话和目录没移走")
        check(!fm.fileExists(atPath: bak.appendingPathComponent("x1.jsonl").path) && !fm.fileExists(atPath: bak.appendingPathComponent("x1").path), "备份和目录没移走")
        check(fm.fileExists(atPath: home.appendingPathComponent("x2.jsonl").path) && fm.fileExists(atPath: bak.appendingPathComponent("x2.jsonl").path), "别的会话被误删")
        check(n == 4, "移走的项数 \(n)，应为 4")
        check(EchoBackupRecord.load(rec).files.keys.sorted() == ["-p/x2.jsonl"], "备份记录没去掉")
        check((try? EchoDelete.trash(.init(original: home.appendingPathComponent("x2.jsonl"), backup: bak.appendingPathComponent("x2.jsonl"), record: rec, rel: "-p/x2.jsonl"), remove: { try mv($0); return nil })) == nil
              && fm.fileExists(atPath: home.appendingPathComponent("x2.jsonl").path), "还在写的会话不应该删")
        // 原会话已不在（清理了、在另一台电脑上）：只移备份；另一台电脑的（record 为 nil）不改备份记录
        try fm.removeItem(at: home.appendingPathComponent("x2.jsonl"))
        let movedBefore = n
        try EchoDelete.trash(.init(original: nil, backup: bak.appendingPathComponent("x2.jsonl"), record: nil, rel: "-p/x2.jsonl"), remove: { try mv($0); return nil })
        check(n == movedBefore + 1 && !fm.fileExists(atPath: bak.appendingPathComponent("x2.jsonl").path) && EchoBackupRecord.load(rec).files.keys.sorted() == ["-p/x2.jsonl"],
              "原会话不在时应只移备份、不改另一台电脑的备份记录")

        // 移动：目录编码；原会话和备份连同目录挪到新项目目录，备份记录改键；开着的、还在写的、新位置已有的不挪；移动记录改显示的目录
        check(EchoMove.projectDirName("/Users/x/项目代码/回响") == "-Users-x--------", "中文目录编码不对")
        check(EchoMove.projectDirName("/a b/c.d_e/😀") == "-a-b-c-d-e---", "符号和表情编码不对")
        let mvSrc = dir.appendingPathComponent("mv/claude"), mvBak = dir.appendingPathComponent("mv/备份/\(EchoPrefs.computerName)/claude/projects")
        for d in [mvSrc.appendingPathComponent("-old/y1/subagents"), mvBak.appendingPathComponent("-old/y1/subagents")] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        for d in [mvSrc.appendingPathComponent("-old"), mvBak.appendingPathComponent("-old")] {
            try body.write(to: d.appendingPathComponent("y1.jsonl"))
            try body.write(to: d.appendingPathComponent("y1/subagents/a.jsonl"))
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: d.appendingPathComponent("y1.jsonl").path)
        }
        let mvRec = mvBak.deletingLastPathComponent().appendingPathComponent("备份记录.json")
        try EchoBackupRecord(lastSuccess: nil, files: ["-old/y1.jsonl": stamp, "-old/y1/subagents/a.jsonl": stamp, "-old/z.jsonl": stamp]).save(mvRec)
        let mvSess = EchoSession(url: mvBak.appendingPathComponent("-old/y1.jsonl"), sessionId: "y1", computer: EchoPrefs.computerName, size: 1, meta: EchoSessionMeta(title: "t", cwd: "/old", start: "x", end: "x"))
        let target = "/Users/x/新 目录"
        let mp = EchoMove.paths(for: mvSess, to: target, source: mvSrc)!
        check((try? EchoMove.move(mp, sessionId: "y1", open: { _ in true })) == nil && fm.fileExists(atPath: mp.original.path), "开着的会话不应该挪")
        try EchoMove.move(mp, sessionId: "y1", open: { _ in false })
        let nd = EchoMove.projectDirName(target)
        check(fm.fileExists(atPath: mvSrc.appendingPathComponent("\(nd)/y1.jsonl").path) && fm.fileExists(atPath: mvSrc.appendingPathComponent("\(nd)/y1/subagents/a.jsonl").path)
              && !fm.fileExists(atPath: mvSrc.appendingPathComponent("-old/y1.jsonl").path) && !fm.fileExists(atPath: mvSrc.appendingPathComponent("-old/y1").path), "原会话和目录没挪过去")
        check(fm.fileExists(atPath: mvBak.appendingPathComponent("\(nd)/y1.jsonl").path) && fm.fileExists(atPath: mvBak.appendingPathComponent("\(nd)/y1/subagents/a.jsonl").path)
              && !fm.fileExists(atPath: mvBak.appendingPathComponent("-old/y1.jsonl").path), "备份和目录没挪过去")
        check(Set(EchoBackupRecord.load(mvRec).files.keys) == ["-old/z.jsonl", "\(nd)/y1.jsonl", "\(nd)/y1/subagents/a.jsonl"], "备份记录没改键：\(EchoBackupRecord.load(mvRec).files.keys.sorted())")
        // 挪回去时旧位置又有了同一个会话：不挪
        try body.write(to: mvSrc.appendingPathComponent("-old/y1.jsonl"))
        let back = EchoMove.paths(for: EchoSession(url: mvBak.appendingPathComponent("\(nd)/y1.jsonl"), sessionId: "y1", computer: EchoPrefs.computerName, size: 1, meta: mvSess.meta), to: "/old", source: mvSrc)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: mvSrc.appendingPathComponent("\(nd)/y1.jsonl").path)
        check(back.map { (try? EchoMove.move($0, sessionId: "y1", open: { _ in false })) == nil } == true && fm.fileExists(atPath: mvSrc.appendingPathComponent("\(nd)/y1.jsonl").path), "新位置已有同一个会话时不应该挪")
        // 还在写的不挪；别的电脑的不给挪
        try body.write(to: mvSrc.appendingPathComponent("\(nd)/y1.jsonl"))
        let busy = EchoMove.paths(for: EchoSession(url: mvBak.appendingPathComponent("\(nd)/y1.jsonl"), sessionId: "y1", computer: EchoPrefs.computerName, size: 1, meta: mvSess.meta), to: "/other", source: mvSrc)!
        check((try? EchoMove.move(busy, sessionId: "y1", open: { _ in false })) == nil, "还在写的会话不应该挪")
        check(EchoMove.paths(for: EchoSession(url: mvSess.url, sessionId: "y1", computer: "别的电脑", size: 1, meta: mvSess.meta), to: "/x", source: mvSrc) == nil, "别的电脑的会话不应该能挪")
        // 移动记录：左栏按新文件夹显示
        try EchoMoved.add(["y1": target], mvBak.deletingLastPathComponent())
        let listed = EchoLibrary.scan(backupRoot: dir.appendingPathComponent("mv/备份")).first { $0.sessionId == "y1" }
        check(listed?.projectPath == target, "挪过的会话没按新文件夹显示：\(listed?.projectPath ?? "无")")

        // 目录树：自己没有会话、只有一个子文件夹的不占一行，名字接到下一级前面（顶层也一样），有两个以上子文件夹的照旧占一行；
        // 两台电脑的同一个文件夹合成一个；子目录和会话混排，按最近用过
        let h = NSHomeDirectory()
        func ts(_ cwd: String, _ id: String, _ end: String, _ c: String = "机") -> EchoSession {
            EchoSession(url: URL(fileURLWithPath: "/x/\(id).jsonl"), sessionId: id, computer: c, size: 1, meta: EchoSessionMeta(title: id, cwd: cwd, start: end, end: end))
        }
        let tr = EchoLibrary.dirTree([
            ts(h + "/zz测试/项目/甲", "a1", "2026-01-03T00:00:00Z"),
            ts("/Users/另一个人/zz测试/项目/甲", "a2", "2026-01-05T00:00:00Z", "另一台"),
            ts(h + "/zz测试/项目/甲/中间/深处", "a3", "2026-01-04T00:00:00Z"),
            ts(h + "/zz测试/项目/甲", "a4", "2026-01-01T00:00:00Z"),
            ts(h + "/zz测试/项目/乙", "b1", "2026-01-02T00:00:00Z"),
            ts(h + "/zz测试/单线/丙", "c1", "2026-01-02T00:00:00Z"),
        ])
        check(tr.map(\.name) == ["项目", "单线/丙"], "顶层该压缩的没压缩、不该压缩的压缩了：\(tr.map(\.name))")
        check(tr.first?.children.map(\.name) == ["甲", "乙"], "两台电脑的同一个文件夹没合成一个：\(tr.first?.children.map(\.name) ?? [])")
        let ka = tr.first?.children.first
        check(ka?.sessions.map(\.sessionId) == ["a2", "a1", "a4"], "两台电脑的同一个文件夹没合成一个")
        check(ka?.children.map(\.name) == ["中间/深处"], "没会话的中间层没接起来")
        check(ka?.entries(limit: 5).map(\.id) == ["s:/x/a2.jsonl", "d:" + h + "/zz测试/项目/甲/中间/深处", "s:/x/a1.jsonl", "s:/x/a4.jsonl"], "子目录和会话没按最近用过混排")
        check(ka?.entries(limit: 1).count == 2, "会话只列前几个时子目录也该在")

        // 带隐藏标记的会话文件也要列出来；名字以「.」开头的临时文件不列
        let lib = dir.appendingPathComponent("库/机/claude/projects/-p")
        try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: true)
        var hid = lib.appendingPathComponent("h1.jsonl")
        try body.write(to: hid)
        var rv = URLResourceValues(); rv.isHidden = true; try hid.setResourceValues(rv)
        try body.write(to: lib.appendingPathComponent(".h2.jsonl.echo-tmp"))
        let found = EchoLibrary.scan(backupRoot: dir.appendingPathComponent("库")).map(\.url.lastPathComponent)
        check(found == ["h1.jsonl"], "带隐藏标记的会话没列出来，或临时文件被列出来：\(found)")
    }

    /// 「正在 Claude 里开着」：进程在运行才算；僵尸进程、进程号被复用的不算
    static func openTest() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("open-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func reg(_ pid: Int32, _ id: String, startedAt: Double?) throws {
            var o: [String: Any] = ["pid": pid, "sessionId": id]
            if let t = startedAt { o["startedAt"] = t }
            try JSONSerialization.data(withJSONObject: o).write(to: dir.appendingPathComponent("\(pid).json"))
        }
        let me = getpid(), now = Date().timeIntervalSince1970 * 1000
        try reg(me, "live", startedAt: now)
        check(EchoMove.isOpen("live", sessionsDir: dir), "进程在运行的会话应该算开着")
        check(!EchoMove.isOpen("other", sessionsDir: dir), "没登记的会话不应该算开着")
        try reg(me, "reused", startedAt: 1_000)
        check(!EchoMove.isOpen("reused", sessionsDir: dir), "进程号被复用（进程晚于登记启动）不应该算开着")
        try reg(me, "nostamp", startedAt: nil)
        check(EchoMove.isOpen("nostamp", sessionsDir: dir), "登记里没有 startedAt 时按进程在不在判断")
        // 起一个子进程，退出后不回收，留成僵尸进程
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { argv.forEach { free($0) } }
        guard posix_spawn(&pid, "/usr/bin/true", nil, nil, argv, environ) == 0 else { check(false, "起子进程失败"); return }
        var si = siginfo_t()
        _ = waitid(P_PID, id_t(pid), &si, WEXITED | WNOWAIT)
        try reg(pid, "zombie", startedAt: now)
        check(EchoMove.processStart(pid) == nil, "僵尸进程不应该有启动时间")
        check(!EchoMove.isOpen("zombie", sessionsDir: dir), "僵尸进程登记的会话不应该算开着")
        var st: Int32 = 0
        waitpid(pid, &st, 0)
        check(!EchoMove.isOpen("zombie", sessionsDir: dir), "进程不在了的会话不应该算开着")
    }

    /// Antigravity 端到端回归测试：发现与 CLI/桌面版去重、元数据聚合与 session_index.jsonl、缺失 cwd 归「其他」、
    /// 瘦身与行号对齐、/rewind 撤回、对话解析与工具名归一化、Token 统计与单价剥离、只读边界与分支工具兼容
    static func antigravityTest(fixture: URL) throws {
        let fm = FileManager.default
        let t = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("回响Antigravity-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: t) }
        let cliRoot = t.appendingPathComponent("antigravity-cli")
        let deskRoot = t.appendingPathComponent("antigravity")
        let s1 = "11111111-1111-4111-8111-111111111111"   // CLI 与桌面版都有 -> CLI 优先
        let s2 = "22222222-2222-4222-8222-222222222222"   // 仅桌面版有，缺 workspace_uris，靠 history.jsonl 补全
        let s3 = "33333333-3333-4333-8333-333333333333"   // 缺失 cwd -> 归左栏「其他」
        let sSub = "44444444-4444-4444-8444-444444444444" // 子代理 -> 备份但列表隐藏

        let secretVal = "sk-AbCdEfGhIjKlMnOpQrStUvWxYz123456"
        let s1Lines = [
            #"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-10-01T01:00:00Z","content":"<USER_REQUEST>\n实现新功能并说明 </USER_REQUEST> 边界\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nThe current local time is: 2026-10-01T09:00:00+08:00.\n</ADDITIONAL_METADATA>\n<USER_SETTINGS_CHANGE>\nSwitched model\n</USER_SETTINGS_CHANGE>"}"#,
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-10-01T01:01:00Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":5000,"output_tokens":200,"thinking":"先分析需求与代码结构","content":"先看被撤回的一步","tool_calls":[{"name":"read_file","args":"{\"Path\":\"/Users/a/code/项目 A/old.swift\"}"}]}"#,
            #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-10-01T01:01:05Z","content":"Created At: 2026-10-01T09:01:05+08:00\n旧文件内容"}"#,
            // /rewind 回退到 step_index 1
            #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-10-01T01:02:00Z","model":"gemini-2.5-pro-high","input_tokens":1200,"cache_read_tokens":8000,"output_tokens":350,"thinking":"重新规划步骤并检查密钥 "# + secretVal + #"","content":"开始修改文件并提交。","tool_calls":[{"name":"edit_file","args":"{\"Path\":\"/Users/a/code/项目 A/main.swift\",\"Target\":\"a\",\"Replacement\":\"b\"}"},{"name":"run_command","args":{"CommandLine":"git commit -m \"v0.1.0 测试提交\"","toolSummary":"提交代码"}},{"name":"update_steps","args":{"steps":[{"title":"修改主文件","status":"done"},{"title":"跑测试","status":"in_progress"}]}}]}"#,
            #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"RUNNING","created_at":"2026-10-01T01:02:02Z","content":"Created At: 2026-10-01T09:02:02+08:00\n执行中"}"#,
            #"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-10-01T01:02:03Z","content":"Created At: 2026-10-01T09:02:03+08:00\nCompleted At: 2026-10-01T09:02:04+08:00\nDuration: 1s\n已修改 main.swift"}"#,
            #"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"DONE","created_at":"2026-10-01T01:02:05Z","content":"Created At: 2026-10-01T09:02:05+08:00\n[main 1a2b3c4] v0.1.0 测试提交\n 1 file changed"}"#,
            #"{"step_index":4,"source":"MODEL","type":"GENERIC","status":"ERROR","created_at":"2026-10-01T01:02:06Z","error":"步骤参数出错","content":"raw"}"#,
            #"{"step_index":5,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-10-01T01:03:00Z","content":"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-10-01T01:03:00Z sender=11111111-1111-4111-8111-111111111111/task-5 priority=HIGH content=后台任务日志应可清理\n</SYSTEM_MESSAGE>"}"#,
            #"{"step_index":6,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-10-01T01:03:10Z","content":"<SYSTEM_MESSAGE>\n[Message] timestamp=2026-10-01T01:03:10Z sender=44444444-4444-4444-8444-444444444444 priority=NORMAL content=子代理结论必须保留\n</SYSTEM_MESSAGE>"}"#,
            #"{"step_index":7,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","created_at":"2026-10-01T01:04:00Z","input_tokens":300,"cache_read_tokens":200,"output_tokens":100,"content":"压缩后的阶段摘要"}"#,
        ]
        func writeLog(_ root: URL, _ sid: String, _ lines: [String]) throws -> URL {
            let u = root.appendingPathComponent("brain/\(sid)/.system_generated/logs/transcript_full.jsonl")
            try fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try (lines.joined(separator: "\n") + "\n").write(to: u, atomically: true, encoding: .utf8)
            return u
        }
        let s1CLI = try writeLog(cliRoot, s1, s1Lines)
        _ = try writeLog(deskRoot, s1, [#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-10-01T00:00:00Z","content":"<USER_REQUEST>桌面旧副本</USER_REQUEST>"}"#])
        _ = try writeLog(deskRoot, s2, [#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-10-02T01:00:00Z","content":"<USER_REQUEST>桌面版独有会话</USER_REQUEST>"}"#, #"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-10-02T01:00:10Z","model":"gemini-2.5-flash-low","input_tokens":50,"output_tokens":20,"content":"收到"}"#])
        _ = try writeLog(cliRoot, s3, [#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-10-03T01:00:00Z","content":"<USER_REQUEST>没有目录的会话</USER_REQUEST>"}"#])
        _ = try writeLog(cliRoot, sSub, [#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-10-01T01:02:30Z","content":"<USER_REQUEST>子代理会话</USER_REQUEST>"}"#])
        // 媒体文件
        let mediaFile = cliRoot.appendingPathComponent("brain/\(s1)/.system_generated/logs/media/step_0_media_0.png")
        try fm.createDirectory(at: mediaFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: mediaFile)
        // 子代理登记文件
        let subJSON = cliRoot.appendingPathComponent("brain/\(s1)/.system_generated/subagents/\(sSub).json")
        try fm.createDirectory(at: subJSON.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "{}".write(to: subJSON, atomically: true, encoding: .utf8)

        // 构造 conversation_summaries.db、history.jsonl、annotations/*.pbtxt
        let cliDB = try EchoDB(cliRoot.appendingPathComponent("conversation_summaries.db"))
        try cliDB.exec("CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT, nesting_depth INTEGER, source TEXT)")
        try cliDB.prepare("INSERT INTO conversation_summaries VALUES(?,?,?,?,?,?)").run([s1, "DB默认标题", #"["file:///Users/a/code/%E9%A1%B9%E7%9B%AE%20A"]"#, "", 0, "CORTEX_TRAJECTORY_SOURCE_CLI"])
        let deskDB = try EchoDB(deskRoot.appendingPathComponent("conversation_summaries.db"))
        try deskDB.exec("CREATE TABLE conversation_summaries(conversation_id TEXT, title TEXT, workspace_uris TEXT, parent_conversation_id TEXT, nesting_depth INTEGER, source TEXT)")
        try deskDB.prepare("INSERT INTO conversation_summaries VALUES(?,?,?,?,?,?)").run([s2, "桌面会话标题", "", "", 0, "CORTEX_TRAJECTORY_SOURCE_DESKTOP"])
        try (#"{"conversationId":"\#(s2)","workspace":"/Users/a/code/项目 B"}"# + "\n").write(to: deskRoot.appendingPathComponent("history.jsonl"), atomically: true, encoding: .utf8)
        let annDir = cliRoot.appendingPathComponent("annotations")
        try fm.createDirectory(at: annDir, withIntermediateDirectories: true)
        // 使用 Protobuf 八进制 UTF-8 转义测试中文解码：「改名标题」
        let octTitle = Array("改名标题".utf8).map { String(format: "\\%03o", $0) }.joined()
        try "title: \"\(octTitle)\"\narchived: true\n".write(to: annDir.appendingPathComponent("\(s1).pbtxt"), atomically: true, encoding: .utf8)

        // 1. 发现与去重（CLI 优先、媒体按 keepMedia 开关控制）
        let noMedia = EchoAntigravity.items(roots: [cliRoot, deskRoot], keepMedia: 0)
        let withMedia = EchoAntigravity.items(roots: [cliRoot, deskRoot], keepMedia: 30)
        let s1Item = noMedia.first { $0.out == "sessions/\(s1).jsonl" }
        check(noMedia.count == 4 && s1Item.map { EchoPath.resolve($0.url.path) } == EchoPath.resolve(s1CLI.path), "Antigravity 发现：应合并 CLI 与桌面版并按 UUID 去重、CLI 优先：\(noMedia.map(\.out))")
        check(withMedia.contains { $0.out == "sessions/\(s1)/media/step_0_media_0.png" && $0.action == .copy } && withMedia.count == 5,
              "Antigravity 发现：开启图片保留时应带上媒体文件")

        // 2. 备份 + 瘦身（不删行、保留 git commit 与结果、保留子代理报告、打码密钥、幂等）+ 导出 session_index.jsonl
        let bakRoot = t.appendingPathComponent("备份")
        let agyBak = bakRoot.appendingPathComponent("本机/antigravity")
        var policy = EchoPolicy(toolUse: 30, toolResult: 30, thinking: 0, system: 0, media: 0)
        policy.now = EchoTime.parse("2026-12-01T00:00:00Z")!
        let bkRes = try EchoBackup.run(items: noMedia, computerDir: agyBak, policy: policy)
        EchoAntigravity.exportSessionIndex(roots: [cliRoot, deskRoot], to: agyBak)
        check(bkRes.copied == 4 && bkRes.failures.isEmpty, "Antigravity 备份：应成功备份 4 个会话文件")

        let s1Out = agyBak.appendingPathComponent("sessions/\(s1).jsonl")
        let slimmedText = try String(contentsOf: s1Out, encoding: .utf8)
        let slimmedLines = slimmedText.split(separator: "\n", omittingEmptySubsequences: false)
        check(slimmedLines.count == s1Lines.count + 1, "Antigravity 瘦身：严禁删行，行数必须与原文件 1:1 对齐（原 \(s1Lines.count) 行，现 \(slimmedLines.count - 1) 行）")
        check(!slimmedText.contains(secretVal), "Antigravity 瘦身：密钥必须打码")
        check(slimmedText.contains("[已清理：思考过程，原 ") && slimmedText.contains("\"已清理\":\"工具参数，原 "), "Antigravity 瘦身：到期的 thinking 与非 git 工具参数应换占位")
        check(slimmedText.contains("git commit -m") && slimmedText.contains("[main 1a2b3c4] v0.1.0 测试提交"), "Antigravity 瘦身：git commit 命令与对应结果必须保留")
        check(slimmedText.contains("[已清理：工具结果，原 ") && slimmedText.contains("[已清理：系统记录，原 "), "Antigravity 瘦身：到期非 git 工具结果与普通系统通知应换占位")
        check(slimmedText.contains("子代理结论必须保留"), "Antigravity 瘦身：子代理报告必须保留")
        let againOut = t.appendingPathComponent("再瘦身.jsonl")
        let stAgain = try EchoSlim.slimFile(s1Out, to: againOut, policy: policy)
        let dSlim1 = try Data(contentsOf: s1Out), dSlim2 = try Data(contentsOf: againOut)
        check(stAgain.changedLines == 0 && dSlim1 == dSlim2, "Antigravity 瘦身：重复瘦身必须幂等")

        // 3. 列表扫描 + 元数据合并 + 子代理过滤 + 缺失 cwd 归左栏「其他」
        let scanned = EchoLibrary.scan(backupRoot: bakRoot)
        let byId = Dictionary(uniqueKeysWithValues: scanned.map { ($0.sessionId, $0) })
        check(scanned.count == 3 && byId[sSub] == nil, "Antigravity 列表：子代理应被过滤，仅展示 3 个主会话：\(scanned.map(\.sessionId))")
        check(byId[s1]?.meta.title == "改名标题" && byId[s1]?.meta.cwd == "/Users/a/code/项目 A", "Antigravity 元数据：annotations 标题应优先，workspace_uris 应正确解码：\(String(describing: byId[s1]?.meta))")
        check(byId[s2]?.meta.title == "桌面会话标题" && byId[s2]?.meta.cwd == "/Users/a/code/项目 B", "Antigravity 元数据：应由 history.jsonl 补全缺失的 cwd：\(String(describing: byId[s2]?.meta))")
        check(byId[s3]?.meta.cwd == "" && byId[s3]?.projectPath == "/其他", "Antigravity 缺失 cwd：应归入左栏「其他」：\(String(describing: byId[s3]?.projectPath))")
        let tree = EchoLibrary.dirTree(scanned)
        check(tree.contains { $0.name == "其他" && $0.sessions.contains { $0.sessionId == s3 } }, "Antigravity 目录树：缺失 cwd 的会话应归在「其他」节点下")

        // 4. 对话解析（含 /rewind 过滤、工具名归一化、双重 JSON 参数解码、GENERIC 配对与错误/清理态展示）
        let conv = try EchoExport.conversation(s1CLI, computer: "本机")
        check(conv.meta.app == "antigravity" && conv.turns.first?.role == .user && conv.turns.first?.text == "实现新功能并说明 </USER_REQUEST> 边界",
              "Antigravity 对话：应提取完整 USER_REQUEST 且不被正文字面标签截断：\(String(describing: conv.turns.first?.text))")
        let asstBlocks = conv.turns.filter { $0.role == .assistant }.flatMap(\.blocks)
        check(!asstBlocks.contains { $0.text.contains("被撤回") }, "Antigravity 对话：/rewind 撤回的旧步骤必须剔除")
        let toolBlocks = asstBlocks.filter { $0.kind == .tool }
        check(toolBlocks.map(\.name) == ["Edit", "Bash", "TodoWrite"], "Antigravity 工具名归一化不对：\(toolBlocks.map(\.name))")
        check(toolBlocks[0].result == "已修改 main.swift" && !toolBlocks[0].isError, "Antigravity GENERIC：应剥离时间戳头并覆盖 RUNNING 中间态：\(String(describing: toolBlocks[0].result))")
        check(toolBlocks[1].result?.contains("1a2b3c4") == true && toolBlocks[2].isError && toolBlocks[2].result == "步骤参数出错", "Antigravity GENERIC：应按 s<step> 准确配对结果与错误")
        check(conv.turns.contains { $0.role == .summary && $0.text == "压缩后的阶段摘要" }, "Antigravity CHECKPOINT 应解析为阶段总结")
        // 瘦身后的备份文件解析：thinking 占位应识别为已清理思考块
        let slimConv = try EchoExport.conversation(s1Out, computer: "本机")
        check(slimConv.turns.filter { $0.role == .assistant }.flatMap(\.blocks).contains { $0.kind == .thinking && $0.cleaned != nil },
              "Antigravity 瘦身后对话：思考占位应识别为 cleaned thinking")

        // 5. Token 统计（剔除 /rewind、向量顺序 [输入, 输出, 读缓存, 0, 0]）与单价解析/推理后缀剥离
        let stats = try EchoStats.readAll(s1CLI)
        let dayStat = stats.days.values.first
        // 仅计入撤回后的 step 1（1200, 350, 8000）+ step 7 CHECKPOINT（300, 100, 200），不计入撤回前的 gemini-4-neon-high
        check(dayStat?.m == 1 && dayStat?.k["gemini-4-neon-high"] == nil && dayStat?.k["gemini-2.5-pro-high"] == [1500, 450, 8200, 0, 0],
              "Antigravity 统计：应剔除撤回步骤并按 [输入,输出,读缓存,0,0] 累加：\(String(describing: dayStat))")
        let fakePrices = Data(#"{"google/gemini-2.5-pro":{"input_cost_per_token":0.00000125,"output_cost_per_token":0.00001,"cache_read_input_token_cost":0.0000003125},"vertex_ai/gemini-2.5-pro":{"input_cost_per_token":0.000002,"output_cost_per_token":0.00002},"anthropic/claude-sonnet-5-5":{"input_cost_per_token":0.000002,"output_cost_per_token":0.00001}}"#.utf8)
        let parsedPrices = EchoPrices.parse(fakePrices)
        check(parsedPrices["gemini-2.5-pro"] == [1.25, 10.0, 0.3125], "单价解析：应收录 google/gemini-* 且第一方优先：\(parsedPrices)")
        check(EchoPrices.lookup("gemini-2.5-pro-high", in: parsedPrices) == [1.25, 10.0, 0.3125]
              && EchoPrices.lookup("claude-sonnet-5.5-medium", in: parsedPrices) == [2.0, 10.0, 0.2]
              && EchoPrices.lookup("gemini-4-neon-high", in: parsedPrices) == nil,
              "单价查价：应剥离 -low/-medium/-high/-xhigh 后缀并兼容小数点版本号")

        // 6. 写操作只读边界、移动记录、受保护目录、恢复命令、分支工具兼容
        let agySess = byId[s1]!
        let delPaths = EchoDelete.paths(for: agySess)
        check(delPaths.original == nil && EchoPath.resolve(delPaths.backup.path) == EchoPath.resolve(s1Out.path), "Antigravity 删除边界：严禁删除原文件，original 必须为 nil")
        check(EchoAntigravityProvider().autoDeleteIfOn(appDir: agyBak) == nil, "Antigravity 自动清理：首期必须关闭并返回 nil")
        let h = "/Users/demo"
        check(EchoDirMove.refusal(from: h + "/.gemini/antigravity-cli", to: h + "/elsewhere", home: h) != nil, "受保护目录：应包含 ~/.gemini")
        check(EchoResume.command(.antigravity, cwd: "/Users/a/proj", id: s1) == "cd '/Users/a/proj' && agy -r \(s1)"
              && EchoResume.command(.antigravity, cwd: "", id: s3) == "agy -r \(s3)", "Antigravity 恢复命令不对")
        // 移动：只写回响自己的 antigravity/移动记录.json
        let savedRoot = EchoPrefs.backupRoot, savedComp = EchoPrefs.computerName
        defer { EchoPrefs.backupRoot = savedRoot; EchoPrefs.computerName = savedComp }
        EchoPrefs.backupRoot = bakRoot; EchoPrefs.computerName = "本机"
        let movedRes = EchoMove.moveSessions([agySess], to: t.path)
        check(movedRes.done.count == 1 && EchoMoved.load(agyBak)[s1] == EchoPath.resolve(t.path), "Antigravity 移动：应只写 antigravity/移动记录.json")
        // 分支工具名兼容（原始与归一化名称均识别）
        let rawTurns = [EchoTurn(role: .assistant, ts: "", blocks: [
            EchoBlock(kind: .tool, name: "edit_file", input: ["Path": "/Users/a/proj/x.swift"]),
            EchoBlock(kind: .tool, name: "write_file", input: ["Path": "/Users/a/proj/y.swift"]),
            EchoBlock(kind: .tool, name: "read_file", input: ["Path": "/Users/a/proj/z.swift"]),
            EchoBlock(kind: .tool, name: "update_steps", input: ["steps": [["title": "步骤一", "status": "done"], ["title": "步骤二", "status": "in_progress"]]]),
        ])]
        let touched = EchoBranch.touched(rawTurns, cwd: "/Users/a/proj")
        let todos = EchoBranch.todos(rawTurns)
        check(touched.count == 3 && touched[0].path == "x.swift" && touched[0].changed && !touched[2].changed, "分支文件跟踪：应兼容 edit_file/write_file/read_file：\(touched)")
        check(todos == ["   - [完成] 步骤一", "   - [进行中] 步骤二"], "分支待办跟踪：应兼容 update_steps：\(todos)")
    }

    /// 供应商架构边界检查（照 Lane 0.10.0 思路）：登记表完备、能力矩阵齐全、公共层不按供应商硬编码 switch 分支
    static func providerArchitectureTest(fixture: URL) throws {
        let sources = EchoProviders.all.map(\.source)
        check(Set(sources) == Set(EchoSource.allCases) && sources.count == EchoSource.allCases.count, "登记表应覆盖且不重复覆盖全部 EchoSource：\(sources)")
        let meta = EchoProviders.overviewMetadata()
        check(meta.count == EchoSource.allCases.count && meta.allSatisfy { !($0["id"] ?? "").isEmpty && !($0["title"] ?? "").isEmpty && !($0["colorLight"] ?? "").isEmpty && !($0["colorDark"] ?? "").isEmpty }, "总览应用元数据应完整")
        check(EchoSource.claude.caps.canRename && EchoSource.claude.caps.canHandoff && EchoSource.claude.caps.supportsSharedIndex, "Claude 能力字段不对")
        check(!EchoSource.codex.caps.canRename && EchoSource.codex.caps.canSyncLocal && !EchoSource.codex.caps.canHandoff && EchoSource.codex.caps.hasExternalIndex && EchoSource.codex.caps.shortIDLength == 13, "Codex 能力字段不对")
        let agyCaps = EchoSource.antigravity.caps
        check(!agyCaps.canRename && agyCaps.canSyncLocal && !agyCaps.canHandoff && !agyCaps.canMoveOrigin && !agyCaps.canDeleteOrigin && !agyCaps.canAutoCleanOrigin && !agyCaps.writesSessionFile && agyCaps.hasExternalIndex && agyCaps.supportsSharedIndex && agyCaps.shortIDLength == 8 && agyCaps.envSessionIDKey == "ANTIGRAVITY_CONVERSATION_ID",
              "Antigravity 能力字段不对：\(agyCaps)")

        // 公共层与设置页不应直接按供应商枚举写 case 分支；设置页不应再按供应商写死来源卡片
        let appDir = fixture.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App")
        for name in ["EchoBackupJob.swift", "EchoRename.swift", "EchoDelete.swift", "EchoStorage.swift", "EchoBranch.swift", "EchoLibrary.swift", "EchoMove.swift", "EchoSettings.swift"] {
            let text = try String(contentsOf: appDir.appendingPathComponent(name), encoding: .utf8)
            check(!text.contains("case .codex:") && !text.contains("case .claude:") && !text.contains("case .antigravity:"), "公共层 \(name) 不应直接按供应商枚举写 case 分支")
        }
        let settingsText = try String(contentsOf: appDir.appendingPathComponent("EchoSettings.swift"), encoding: .utf8)
        check(!settingsText.contains("@AppStorage(\"backupCodex\")") && !settingsText.contains("@AppStorage(\"backupAntigravity\")") && settingsText.contains("ForEach(EchoProviders.all"), "设置页来源列表应由 EchoProviders.all 驱动，不应硬编码各家开关")
        check(EchoProviders.all.allSatisfy { !$0.backupPrefKey.isEmpty }, "每个供应商应声明 backupPrefKey")

        // EchoCLI 的 --agent 参数应从登记表动态生成
        let wantApp = EchoProviders.all.map(\.source.rawValue).joined(separator: "|")
        let searchCmd = EchoCLI.commands.first { $0["command"] as? String == "search" }
        let appOpt = (searchCmd?["options"] as? [[String: Any]])?.first { $0["name"] as? String == "--agent" }
        check(appOpt?["arg"] as? String == wantApp, "ech --agent 参数应与登记表一致：\(String(describing: appOpt?["arg"]))")

        // 图片尺寸解析与网页载荷导出（不污染 expected json）
        var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52])
        png.append(contentsOf: [0x00, 0x00, 0x01, 0x40, 0x00, 0x00, 0x00, 0xF0]) // 320x240
        let (pw, ph) = EchoExport.imageSize(png)
        check(pw == 320 && ph == 240, "PNG 宽高解析不对：\(pw)x\(ph)")
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("echo-media-\(UUID().uuidString).jsonl")
        defer { try? fm.removeItem(at: tmp) }
        let b64 = png.base64EncodedString()
        let row = #"{"type":"user","uuid":"m1","timestamp":"2026-12-10T01:00:00Z","cwd":"/tmp","message":{"role":"user","content":[{"type":"text","text":"看这张图 [Image #1]"},{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(b64)"}}]},"origin":{"kind":"human"}}"#
        try (row + "\n").write(to: tmp, atomically: true, encoding: .utf8)
        let tr = try EchoExport.conversation(tmp, computer: "测试机")
        let plainTurns = tr.json()["turns"] as? [[String: Any]] ?? []
        let web = tr.webPayload()
        let webTurns = web.json["turns"] as? [[String: Any]] ?? []
        let webPics = webTurns.first?["pics"] as? [[String: Any]] ?? []
        check(plainTurns.first?["pics"] == nil && webPics.count == 1 && (webPics[0]["w"] as? Int) == 320 && (webPics[0]["h"] as? Int) == 240 && web.media.count == 1,
              "内嵌图片应仅出现在 webPayload 且带正确宽高：\(webPics)")
    }

}
