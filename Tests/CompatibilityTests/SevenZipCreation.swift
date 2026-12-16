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
