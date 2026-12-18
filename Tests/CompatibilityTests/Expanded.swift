import Foundation
import Testing
@testable import ArchiveCore

@Test(arguments: ["jar", "war", "apk", "cpio", "xar"])
func additionalContainers(ext: String) async throws {
    let f = try Fixture()
    try f.make("data.txt")
    let name = "test." + ext
    switch ext {
    case "cpio": try f.run("/usr/bin/tar", ["--format=cpio", "-cf", name, "data.txt"])
    case "xar": try f.run("/usr/bin/xar", ["-cf", name, "data.txt"])
    default: try f.run("/usr/bin/tar", ["--format=zip", "-cf", name, "data.txt"])
    }
    try await verifyAdditional(f, f.url(name), file: "data.txt")
}

private func verifyAdditional(_ f: Fixture, _ archive: URL, file: String) async throws {
    var previews = [String]()
    for try await event in f.engine.scan(request: .init(archive, preview: true)) {
        if case .batch(let batch) = event { previews += batch.map(\.path) }
    }
    #expect(previews.contains(file))
    let out = try await f.engine.extract(request: .init(.init(archive), to: f.root))
    #expect(try String(contentsOf: out.url.appendingPathComponent(file), encoding: .utf8) == "hello")
}

private let formatsRoot = ProcessInfo.processInfo.environment["LOOKZIP_FORMAT_SAMPLES"]
@Test(.enabled(if: formatsRoot != nil), arguments: ["zst","lz4","lzma","tar.zst","tar.lz4","cab","lzh"])
func additionalSamples(ext: String) async throws {
    let f = try Fixture()
    let u = URL(fileURLWithPath: try #require(formatsRoot)).appendingPathComponent("data.txt." + ext)
    if ext == "cab" || ext == "lzh" {
        var names = [String]()
        for try await event in f.engine.scan(request: .init(u, preview: true)) {
            if case .batch(let batch) = event { names += batch.filter { $0.type == .file }.map(\.path) }
        }
        let output = try await f.engine.extract(request: .init(.init(u), to: f.root))
        #expect(!names.isEmpty)
        for path in names { #expect(FileManager.default.fileExists(atPath: output.url.appendingPathComponent(path).path)) }
    } else { try await verifyAdditional(f, u, file: "data.txt") }
}

@Test(arguments: CreationFormat.allCases.filter { !$0.supportsEncryption })
func writeTarAndStreams(format: CreationFormat) async throws {
    let f = try Fixture()
    let original = try f.make("folder/file.txt", "Hello 世界")
    let source = format.singleStream ? original : original.deletingLastPathComponent()
    let target = f.url("example." + format.rawValue)
    let result = try await f.engine.create(request: .init([source], to: target, format: format))
    let output = try await f.engine.extract(request: .init(.init(result.url), to: f.root))
    let item = output.url.appendingPathComponent(format.singleStream ? "example" : "folder/file.txt")
    #expect(try Data(contentsOf: item) == Data(contentsOf: original))
    if format.singleStream {
        await #expect(throws: ArchiveIssue.invalidSelection) {
            _ = try await f.engine.create(request: .init([original, original], to: target, format: format))
        }
    } else { try f.run("/usr/bin/tar", ["-tf", target.path]) }
    await #expect(throws: ArchiveIssue.unsupported) {
        _ = try await f.engine.create(request: .init([source], to: target, format: format, password: "synthetic"))
    }
}
