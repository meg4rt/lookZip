import ArchiveCore
import Foundation
import Testing

@Test func legacyGBKNamesRoundTrip() async throws {
    let f = try Fixture()
    try f.make("test.txt", "档案内容")
    try f.run("/usr/bin/zip", ["-q", "legacy.zip", "test.txt"])
    let zip = f.url("legacy.zip")
    var data = try Data(contentsOf: zip)
    let raw = Data([0xd6, 0xd0, 0xce, 0xc4]) + Data(".txt".utf8)
    while let r = data.range(of: Data("test.txt".utf8)) { data.replaceSubrange(r, with: raw) }
    try data.write(to: zip)
    let list = try await f.entries(zip, encoding: .gb)
    #expect(list.first?.rawPath == raw)
    #expect(list.first?.path == "中文.txt")
    let output = try await f.engine.extract(request: .init(.init(zip, encoding: .gb), to: f.root))
    #expect(try String(contentsOf: output.url.appendingPathComponent("中文.txt"), encoding: .utf8) == "档案内容")
}

@Test func dataCorruptionIsNotCommitted() async throws {
    let f = try Fixture()
    try f.make("text.txt", "lookzip-content-check")
    try f.run("/usr/bin/zip", ["-0q", "broken.zip", "text.txt"])
    let zip = f.url("broken.zip")
    var data = try Data(contentsOf: zip)
    let location = try #require(data.range(of:Data("lookzip-content-check".utf8)))
    data[location.lowerBound] ^= 1
    try data.write(to:zip)
    do {
        _ = try await f.engine.extract(request:.init(.init(zip),to:f.root))
        Issue.record("Corrupt ZIP payload was accepted")
    } catch { #expect(error as? ArchiveIssue == .damaged) }
    #expect(!FileManager.default.fileExists(atPath:f.url("broken").path))
}

@Test func deepTreeAndParallelJobs() async throws {
    let f = try Fixture()
    let relative = String(repeating:"d/",count:100)+"work.txt"
    try f.make(relative)
    let zip = try await f.engine.create(request:.init([f.url("d")],to:f.url("many.zip"))).url
    let request = ExtractionRequest(.init(zip),to:f.root)
    try await withThrowingTaskGroup(of:URL.self) { group in
        for _ in 0..<4 {
            group.addTask {try await LibArchiveEngine().extract(request:request).url}
        }
        var results = Set<URL>()
        for try await url in group {
            #expect(try String(contentsOf:url.appendingPathComponent(relative),encoding:.utf8)=="hello")
            results.insert(url)
        }
        #expect(results.count==4)
    }
}
