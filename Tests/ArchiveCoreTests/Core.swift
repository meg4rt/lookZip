import ArchiveCore
import Foundation
import Testing

final class Fixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true)
    let engine = LibArchiveEngine()
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: root) }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    @discardableResult func make(_ name: String, _ content: String = "hello") throws -> URL {
        let file = url(name)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: file)
        return file
    }
    func run(_ tool: String, _ args: [String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tool)
        proc.arguments = args
        proc.currentDirectoryURL = root
        var env = ProcessInfo.processInfo.environment
        env["COPYFILE_DISABLE"] = "1"
        proc.environment = env
        try proc.run()
        proc.waitUntilExit()
        try #require(proc.terminationStatus == 0)
    }
    func entries(_ url: URL, encoding: FilenameEncoding = .automatic) async throws -> [ArchiveEntry] {
        var items = [ArchiveEntry]()
        for try await e in engine.scan(request: .init(url, encoding: encoding)) {
            if case .batch(let b) = e { items += b }
        }
        return items
    }
}
@Test func roundtripAndSelection() async throws {
    let f = try Fixture()
    try f.make("folder/中文😀.txt", "hello世界")
    try f.make("folder/.DS_Store")
    try f.make("folder/.dotfile")
    try f.make("other")
    try f.make("folder/子目录/empty", "")
    let zip = try await f.engine.create(
        request: .init([f.url("folder"), f.url("other")], to: f.url("x.zip"))
    ).url
    let list = try await f.entries(zip)
    #expect(list.count == 6)
    #expect(!list.contains(where: { $0.junk }))
    let chosen = try #require(list.first(where: { $0.name == "中文😀.txt" }))
    let output = try await f.engine.extract(request: .init(.init(zip), to: f.root, ids: [chosen.id])).url
    #expect(try String(contentsOf: output.appendingPathComponent(chosen.path), encoding: .utf8) == "hello世界")
    #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("other").path))
    let second = try await f.engine.extract(
        request: .init(.init(zip), to: f.root, ids: [], folders: ["folder"])
    ).url
    #expect(second.lastPathComponent == "x 2")
    #expect(FileManager.default.fileExists(atPath: second.appendingPathComponent("folder/.dotfile").path))
    #expect(try Data(contentsOf: second.appendingPathComponent("folder/子目录/empty")).isEmpty)
}
@Test func nonDestructive() async throws {
    let f = try Fixture()
    let old = try f.make("archive.zip", "original")
    let src = try f.make("file")
    let result = try await f.engine.create(request: .init([src], to: old))
    #expect(result.url.lastPathComponent == "archive 2.zip")
    #expect(try String(contentsOf: old, encoding: .utf8) == "original")
    do {
        _ = try await f.engine.extract(request: .init(.init(old), to: f.root))
        Issue.record("Expected damaged archive")
    } catch { #expect(error as? ArchiveIssue == .damaged) }
    #expect(
        try FileManager.default.contentsOfDirectory(atPath: f.root.path).allSatisfy {
            !$0.hasPrefix(".lookzip-")
        })
}
@Test func linksAndCancellation() async throws {
    let f = try Fixture()
    try f.make("src/file")
    try FileManager.default.createSymbolicLink(at: f.url("src/link"), withDestinationURL: f.url("src/file"))
    let result = try await f.engine.create(request: .init([f.url("src")], to: f.url("safe.zip")))
    #expect(result.skipped == 1)
    try f.run("/usr/bin/tar", ["-cf", "input.tar", "src"])
    let extracted = try await f.engine.extract(request: .init(.init(f.url("input.tar")), to: f.root))
    #expect(extracted.skipped == 1)
    #expect(!FileManager.default.fileExists(atPath: extracted.url.appendingPathComponent("src/link").path))
    let r = CompressionRequest([f.url("src")], to: f.url("cancel.zip"))
    let task = Task {
        try await LibArchiveEngine().create(request: r) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(!FileManager.default.fileExists(atPath: r.destination.path))
}
@Test func encoding() throws {
    #expect(try FilenameEncoding.gb.decode(Data([0xd6, 0xd0, 0xce, 0xc4])) == "中文")
    #expect(try FilenameEncoding.dos.decode(Data([0x82])) == "é")
    #expect(try FilenameEncoding.western.decode(Data([0xe9])) == "é")
    #expect(try FilenameEncoding.sjis.decode(Data([0x93, 0xfa])) == "日")
    #expect(try FilenameEncoding.big5.decode(Data([0xa4, 0xa4])) == "中")
}
