import AppKit
import Foundation
import Testing

@testable import ArchiveCore
@testable import LookZip
@testable import SevenZipSupport

private let helper107 = ProcessInfo.processInfo.environment["LOOKZIP_TEST_7ZZ"]
private func writer107() throws -> LibArchiveEngine {
    let url = URL(fileURLWithPath: try #require(helper107))
    let tool = SevenZipProcessRunner(executable: url, timeout: 20)
    return LibArchiveEngine(deflate64: tool, protectedDecoder: tool, sevenZipWriter: tool)
}

@Test(.enabled(if: helper107 != nil), arguments: [1, 6, 9])
func createSevenZipRoundTrip(level: Int) async throws {
    let f = try Fixture()
    let engine = try writer107()
    let password: String? = level == 1 ? nil : "演示🍎 中文 " + UUID().uuidString
    let file = try f.make("资料/@🌍.txt", String(repeating: "hello\n", count: 20000))
    try f.make("资料/.DS_Store")
    try f.make("资料/.hidden")
    try FileManager.default.createDirectory(at: f.url("资料/empty"), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: f.url("资料/link"), withDestinationURL: file)
    let first = try f.make("a/test.txt", "a")
    let second = try f.make("b/test.txt", "b")
    let dest = try f.make("name.7z", "preserve")
    let result = try await engine.create(
        request: .init(
            [f.url("资料"), first, second], to: dest,
            level: level, verify: level != 9, format: .sevenZip, password: password))
    #expect(result.renamed == 1)
    #expect(result.skipped == 1)
    #expect(result.url.lastPathComponent == "name 2.7z")
    #expect(try Data(contentsOf: dest) == Data("preserve".utf8))
    if password != nil {
        for wrong: String? in [nil, "wrong"] {
            await #expect(throws: ArchiveIssue.password) {
                for try await _ in engine.scan(request: .init(result.url, directoryPassword: wrong)) {}
            }
        }
    }
    let output = try await engine.extract(request: .init(.init(result.url), to: f.root, password: password))
        .url
    for (name, src) in [("资料/@🌍.txt", file), ("test.txt", first), ("test 2.txt", second)] {
        let bytes = try Data(contentsOf: src)
        #expect(try Data(contentsOf: output.appendingPathComponent(name)) == bytes)
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: output.appendingPathComponent("资料").path)
    #expect(Set(names) == ["@🌍.txt", ".hidden", "empty"])
}

@Test func createSevenZipNoSilentFallback() async throws {
    let f = try Fixture()
    let src = try f.make("a.txt")
    await #expect(throws: ArchiveIssue.helperUnavailable) {
        _ = try await f.engine.create(request: .init([src], to: f.url("x.7z"), format: .sevenZip))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["a.txt"])
}

@Test(.enabled(if: helper107 != nil)) func createSevenZipCancelAndMutation() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let src = try f.make("a.txt", String(repeating: "L", count: 2_000_000))
    let request = CompressionRequest([src], to: f.url("x.7z"), format: .sevenZip)
    for invalid in ["", "bad\nkey", String(repeating: "a", count: 512)] {
        await #expect(throws: ArchiveIssue.invalidPassphrase) {
            _ = try await engine.create(
                request: .init([src], to: f.url("bad.7z"), format: .sevenZip, password: invalid))
        }
    }
    let job = Task {
        try await engine.create(request: request) { p in
            if p.total == nil { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        _ = try await job.value
        Issue.record("Cancelled output")
    } catch is CancellationError {}
    await #expect(throws: ArchiveIssue.changed) {
        _ = try await engine.create(request: request) { p in
            if p.name == tr("正在校验…", "Verifying…") {
                try? Data("changed".utf8).write(to: src, options: .atomic)
            }
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["a.txt"])
}

@MainActor @Test func createSevenZipPanel() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "example.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    options.format.selectItem(at: 1)
    options.update()
    #expect(panel.nameFieldStringValue == "example.7z")
    options.encrypt.state = .on
    options.update()
    let target = URL(fileURLWithPath: "/tmp/example.7z")
    options.password.stringValue = "hello"
    options.confirmation.stringValue = "different"
    #expect(throws: (any Error).self) { try options.panel(panel, validate: target) }
    options.confirmation.stringValue = "hello"
    try options.panel(panel, validate: target)
    options.format.selectItem(at: 0)
    options.update()
    #expect(options.password.stringValue.isEmpty && options.confirmation.stringValue.isEmpty)
    #expect(panel.nameFieldStringValue == "example.zip")
}

@Test(.enabled(if: helper107 != nil)) func createSevenZipEmptyAndNestedOutput() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let input = try f.make("docs/nothing", "")
    try FileManager.default.createDirectory(at: f.url("docs/sub"), withIntermediateDirectories: true)
    let password = UUID().uuidString
    let result = try await engine.create(
        request: .init(
            [f.url("docs")], to: f.url("docs/output.7z"),
            format: .sevenZip, password: password))
    await #expect(throws: ArchiveIssue.password) {
        for try await _ in engine.scan(request: .init(result.url)) {}
    }
    let folder = try await engine.extract(request: .init(.init(result.url), to: f.root, password: password))
        .url
    let contents = try FileManager.default.contentsOfDirectory(
        atPath: folder.appendingPathComponent("docs").path)
    #expect(Set(contents) == ["sub", input.lastPathComponent])
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.url("docs").path).count == 3)
}

@Test(.enabled(if: helper107 != nil)) func createSevenZipCancelRunningChild() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let input = f.url("random.bin")
    var bytes = Data(count: 8 << 20)
    bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try bytes.write(to: input)
    let request = CompressionRequest([input], to: f.url("cancelled.7z"), level: 9, format: .sevenZip)
    let task = Task { try await engine.create(request: request) }
    var launched = false
    for _ in 0..<2400 {
        let children = try FileManager.default.contentsOfDirectory(
            at: f.root, includingPropertiesForKeys: nil)
        if let stage = children.first(where: { $0.lastPathComponent.hasPrefix(".lookzip-") }),
            FileManager.default.fileExists(atPath: stage.appendingPathComponent("archive.7z").path)
        {
            launched = true
            break
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    let start = ProcessInfo.processInfo.systemUptime
    task.cancel()
    do {
        _ = try await task.value
        Issue.record("Published cancelled archive")
    } catch is CancellationError {}
    print("active-7z-cancel-ms", (ProcessInfo.processInfo.systemUptime - start) * 1000)
    #expect(launched)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["random.bin"])
}

@Test(.enabled(if: helper107 != nil), arguments: [true, false])
func createSevenZipVisibleNames(verify: Bool) async throws {
    let f = try Fixture()
    let engine = try writer107()
    let password = UUID().uuidString
    let source = try f.make("可见🍎.txt", "private contents")
    let output = try await engine.create(request: .init(
        [source], to: f.url("visible.7z"), verify: verify, format: .sevenZip,
        password: password, encryptFilenames: false)).url
    var items = [ArchiveEntry]()
    for try await event in engine.scan(request: .init(output)) {
        if case .batch(let batch) = event { items += batch }
    }
    #expect(items.count == 1 && items.first?.path == source.lastPathComponent)
    #expect(items.first?.isEncrypted == true)
    for wrong: String? in [nil, "incorrect"] {
        await #expect(throws: ArchiveIssue.password) {
            _ = try await engine.extract(request: .init(.init(output), to: f.root, password: wrong))
        }
    }
    let folder = try await engine.extract(request: .init(.init(output), to: f.root, password: password)).url
    let result = try Data(contentsOf: folder.appendingPathComponent(source.lastPathComponent))
    #expect(result == Data("private contents".utf8))
}

@Test func nativeWriterResourceProfiles() {
    let small = WriterProfile(level: 6, bytes: 1000, memory: 16 << 30, cpus: 10, lowPower: false)
    #expect(small.dictionaryMiB == 1 && small.threads == 1)
    let large = WriterProfile(level: 6, bytes: 100 << 20, memory: 16 << 30, cpus: 10, lowPower: false)
    #expect(large.dictionaryMiB == 4 && large.threads == 2)
    let constrained = WriterProfile(level: 9, bytes: 100 << 20, memory: 8 << 30, cpus: 2, lowPower: false)
    #expect(constrained.dictionaryMiB == 2 && constrained.threads == 1)
    let battery = WriterProfile(level: 9, bytes: 100 << 20, memory: 16 << 30, cpus: 10, lowPower: true)
    #expect(battery.dictionaryMiB == 2 && battery.threads == 1)
}

private final class WriterEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [ArchiveProgress] = []
    private var staged = false

    func record(_ progress: ArchiveProgress, in folder: URL) {
        lock.withLock {
            events.append(progress)
            let roots = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            if roots.contains(where: {
                $0.lastPathComponent.hasPrefix(".lookzip-") &&
                    FileManager.default.fileExists(atPath: $0.appendingPathComponent("input").path)
            }) { staged = true }
        }
    }

    func snapshot() -> ([ArchiveProgress], Bool) { lock.withLock { (events, staged) } }
}

@Test(.enabled(if: helper107 != nil)) func nativeWriterNoPlaintextAndProgress() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let root = f.root
    let file = f.url("sample.bin")
    var input = Data(count: 3 << 20)
    input.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try input.write(to: file)
    let recorder = WriterEvents()
    let target = try await engine.create(request: .init([file], to: f.url("result.7z"),
        format: .sevenZip, password: UUID().uuidString)) { recorder.record($0, in: root) }
    let (events, staged) = recorder.snapshot()
    #expect(!staged)
    #expect(target.url == f.url("result.7z"))
    for name in [tr("正在创建 7z…", "Creating 7z…"), tr("正在校验…", "Verifying…")] {
        let values = events.filter { $0.name == name }
        #expect(values.first?.bytes == 0)
        #expect(values.last?.bytes == Int64(input.count))
        #expect(values.allSatisfy { $0.total == Int64(input.count) })
        #expect(values.map(\.bytes) == values.map(\.bytes).sorted())
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
}

@Test(.enabled(if: helper107 != nil)) func nativeWriterCancelVerification() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let src = try f.make("sample.txt", String(repeating: "test", count: 400_000))
    let request = CompressionRequest([src], to: f.url("result.7z"), format: .sevenZip)
    let task = Task {
        try await engine.create(request: request) { progress in
            if progress.name == tr("正在校验…", "Verifying…") { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        _ = try await task.value
        Issue.record("Cancelled verification was committed")
    } catch is CancellationError {}
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["sample.txt"])
}

@Test(.enabled(if: helper107 != nil)) func nativeWriterLargeManifest() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let src = f.url("many")
    try FileManager.default.createDirectory(at: src, withIntermediateDirectories: false)
    for i in 0..<4100 {
        try Data().write(to: src.appendingPathComponent("item-\(i).txt"))
    }
    let file = try f.make("many/内容.txt", "streamed")
    let password = UUID().uuidString
    let result = try await engine.create(request: .init(
        [src], to: f.url("large.7z"), format: .sevenZip, password: password))
    let extracted = try await engine.extract(request: .init(.init(result.url), to: f.root, password: password))
    let folder = extracted.url.appendingPathComponent("many")
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4101)
    #expect(try Data(contentsOf: folder.appendingPathComponent(file.lastPathComponent)) == Data("streamed".utf8))
    #expect(try Data(contentsOf: folder.appendingPathComponent("item-4099.txt")).isEmpty)
}

@Test func protectedWriterAdmission() throws {
    #expect(ProtectedCatalogLimits.listingBytes(for: .sevenZip) == 64 << 20)
    for format in [ProtectedFormat.rar, .rar5, .splitSevenZip] {
        #expect(ProtectedCatalogLimits.listingBytes(for: format) == 32 << 20)
    }
    var budget = ProtectedCatalogLimits.WriterBudget()
    let long = String(repeating: "名", count: 72) + "ab"
    for _ in 0..<100_000 { try budget.admit(long) }
    #expect(throws: ArchiveIssue.protectedWriteLimit) { try budget.admit("x") }

    var bytes = ProtectedCatalogLimits.WriterBudget()
    let path = String(repeating: "名", count: 200)
    let cost = path.utf8.count + 320
    let slots = (bytes.remaining - 321) / cost
    for _ in 0..<slots { try bytes.admit(path) }
    let exact = String(repeating: "x", count: bytes.remaining - 320)
    #expect(throws: ArchiveIssue.protectedWriteLimit) { try bytes.admit(exact + "x") }
    try bytes.admit(exact)
    #expect(bytes.remaining == 0)
    #expect(throws: ArchiveIssue.protectedWriteLimit) { try bytes.admit("x") }

    let f = try Fixture()
    let file = try f.make("input")
    let stamp = try ArchiveSnapshot.read(file)
    var manifest = SevenZipManifest(encrypted: true)
    for name in ["x\r\ny", "x\ry", "x\ny"] {
        #expect(throws: ArchiveIssue.ambiguousMember) {
            try manifest.append(file, path: name, folder: false, size: stamp.size, stamp: stamp)
        }
    }
    #expect(manifest.count == 0 && manifest.records.isEmpty)
}

@Test func protectedStreamingVerification() throws {
    func verify(_ text: String) throws {
        var expected: [String: Int64] = ["a": 8, "b": -1]
        let parser = ProtectedListingParser(verifying: &expected)
        #expect(expected.isEmpty)
        try Data(text.utf8).withUnsafeBytes { try parser.feed($0) }
        let result = try parser.finish()
        #expect(result.items.isEmpty)
    }
    let file = "Path = a\nSize = 8\nEncrypted = +\n\n"
    let folder = "Path = b\nSize = 0\nEncrypted = -\nFolder = +"
    try verify(file + folder)
    try verify(folder + "\n\n" + file)
    for invalid in [file, file + file, file + file + folder,
                    file + folder.replacingOccurrences(of: "Folder = +", with: "Folder = -"),
                    file.replacingOccurrences(of: "8", with: "7") + folder,
                    file.replacingOccurrences(of: "+", with: "-") + folder,
                    file.replacingOccurrences(of: "Path = a", with: "Path = c") + folder] {
        #expect(throws: ArchiveIssue.damaged) { try verify(invalid) }
    }
}

@Test(.enabled(if: helper107 != nil && ProcessInfo.processInfo.environment["LOOKZIP_LONG_CATALOG"] == "1"))
func protectedLongCatalogRoundTrip() async throws {
    let f = try Fixture()
    let folder = f.url("dir")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let prefix = String(repeating: "x", count: 209)
    for i in 0..<99_999 {
        try autoreleasepool {
            let file = folder.appendingPathComponent(prefix + String(format: "%05d", i))
            try Data().write(to: file)
        }
    }
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(helper107)))
    let engine = LibArchiveEngine(protectedDecoder: helper, sevenZipWriter: helper)
    let password = UUID().uuidString
    let output = try await engine.create(request: .init(
        [folder], to: f.url("long.7z"), format: .sevenZip, password: password)).url
    var count = 0
    var complete = false
    for try await event in engine.scan(request: .init(output, directoryPassword: password)) {
        switch event {
        case .batch(let items): count += items.count
        case .finished(let summary): complete = !summary.partial
        }
    }
    #expect(complete && count == 100_000)
    print("long catalog saved and reopened", count)
}

@Test(.enabled(if: helper107 != nil))
func encryptedLeadingMarkRoundTrip() async throws {
    let f = try Fixture()
    let engine = try writer107()
    let password = UUID().uuidString
    let files = try [f.make("\u{301}name", "first"), f.make("\u{FE0F}File", "second")]
    let archive = try await engine.create(request: .init(
        files, to: f.url("marks.7z"), format: .sevenZip, password: password)).url
    var paths = [Data]()
    for try await event in engine.scan(request: .init(archive, directoryPassword: password)) {
        if case .batch(let entries) = event { paths += entries.map(\.rawPath) }
    }
    #expect(Set(paths) == Set(files.map { Data($0.lastPathComponent.utf8) }))
    let output = try await engine.extract(request: .init(.init(archive), to: f.root, password: password)).url
    for file in files {
        let restored = output.appendingPathComponent(file.lastPathComponent)
        #expect(try Data(contentsOf: restored) == Data(contentsOf: file))
    }
}

@Test func unicodeFolderSelectionZIP() async throws {
    try await checkUnicodeFolderSelection(engine: LibArchiveEngine(), format: .zip)
}

@Test(.enabled(if: helper107 != nil)) func unicodeFolderSelectionEncrypted7z() async throws {
    try await checkUnicodeFolderSelection(engine: writer107(), format: .sevenZip)
}

private func checkUnicodeFolderSelection(engine: LibArchiveEngine, format: CreationFormat) async throws {
    let f = try Fixture()
    let folder = "cafe\u{301}"
    let names = ["normal", "\u{301}name", "\u{FE0F}File", "\u{200D}other", "e\u{301}.txt",
                 "\u{301}nested/\u{FE0F}inside", "deeper/child/\u{200D}end"]
    for name in names { try f.make(folder + "/" + name, name) }
    try f.make("café-more/other")
    let password = format == .zip ? nil : UUID().uuidString
    let url = try await engine.create(request: .init(
        [f.url(folder), f.url("café-more")], to: f.url("selected." + format.rawValue),
        format: format, password: password)).url
    let result = try await engine.extract(request: .init(
        .init(url), to: f.root, ids: [], folders: ["café"], password: password))
    #expect(result.skipped == 0)
    #expect(!FileManager.default.fileExists(atPath: result.url.appendingPathComponent("café-more").path))
    for name in names {
        let file = result.url.appendingPathComponent(folder + "/" + name)
        #expect((try? Data(contentsOf: file)) == Data(name.utf8))
    }
}
