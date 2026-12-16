@testable import ArchiveCore
import Darwin
import Foundation
import Testing

@Test func localeRestoredAfterNestedFailure() throws {
    guard let original = uselocale(nil) else {
        Issue.record("Cannot query the current thread locale")
        return
    }
    do {
        try withArchiveLocale {
            let outer = uselocale(nil)
            try withArchiveLocale { #expect(uselocale(nil) == outer) }
            #expect(uselocale(nil) == outer)
            throw CancellationError()
        }
        Issue.record("Expected cancellation")
    } catch is CancellationError {}
    #expect(uselocale(nil) == original)
}

@Test func expectedArchiveEngine() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let pinned = FileManager.default.fileExists(
        atPath: root.appendingPathComponent("Vendor/libarchive/liblookarchive.a").path)
    if let requested = ProcessInfo.processInfo.environment["LOOKZIP_EXPECT_ENGINE"] {
        #expect(requested == (pinned ? "pinned" : "system"))
    }
    if pinned { #expect(LibArchiveEngine.version == "libarchive 3.8.11") }
}

@Test func queuedUnicodeWritersAndTARReader() async throws {
    let f = try Fixture()
    let name = "资料🌏/こんにちは-简体.txt"
    let input = try f.make(name, "并发读写")
    try f.run("/usr/bin/tar", ["-cf", "mixed.tar", name])
    let tar = f.url("mixed.tar")
    let zip1 = CompressionRequest([input], to: f.url("一.zip"))
    let zip2 = CompressionRequest([input], to: f.url("二.zip"))
    let unpack = ExtractionRequest(.init(tar), to: f.root)
    async let first = LibArchiveEngine().create(request: zip1)
    async let second = LibArchiveEngine().create(request: zip2)
    async let other = LibArchiveEngine().extract(request: unpack)
    let (a, b, extracted) = try await (first, second, other)
    let expected = try Data(contentsOf: input)
    #expect(try Data(contentsOf: extracted.url.appendingPathComponent(name)) == expected)
    for archive in [a.url, b.url] {
        let output = try await f.engine.extract(request: .init(.init(archive), to: f.root))
        #expect(try Data(contentsOf: output.url.appendingPathComponent(input.lastPathComponent)) == expected)
    }
}
