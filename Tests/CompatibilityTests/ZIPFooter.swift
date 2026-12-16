import ArchiveCore
import Foundation
import Testing

// Recreate the trailing zero padding seen in a downloaded font ZIP without shipping its contents.
private func sample(_ f: Fixture, comment: Data = Data()) throws -> Data {
    try f.make("static/sample.txt", "sample")
    try f.run("/usr/bin/zip", ["-q", "-0", "sample.zip", "static/sample.txt"])
    var data = try Data(contentsOf: f.url("sample.zip"))
    try #require(data.suffix(22).starts(with: [0x50, 0x4b, 0x05, 0x06]))
    data.removeLast(2)
    data.append(UInt8(truncatingIfNeeded: comment.count))
    data.append(UInt8(comment.count >> 8))
    data.append(comment)
    return data
}

@Test(arguments: [0, 24, 4096]) func paddedZIPPreviewAndExtraction(padding: Int) async throws {
    let f = try Fixture()
    let url = f.url("padded.zip")
    let comment = padding == 0 ? Data("note\0".utf8) : Data()
    let data = try sample(f, comment: comment) + Data(repeating: 0, count: padding)
    try data.write(to: url)
    for preview in [true, false] {
        var names = [String]()
        for try await event in f.engine.scan(request: .init(url, preview: preview)) {
            if case .batch(let entries) = event { names += entries.map(\.path) }
        }
        #expect(names == ["static/sample.txt"])
    }
    let output = try await f.engine.extract(request: .init(.init(url), to: f.root))
    #expect(try String(contentsOf: output.url.appendingPathComponent("static/sample.txt"), encoding: .utf8) == "sample")
    #expect(try Data(contentsOf: url) == data)
}

@Test func maximumCommentWithPadding() async throws {
    let f = try Fixture()
    let data = try sample(f, comment: Data(repeating: 0x61, count: 65535))
    let url = f.url("comment.zip")
    try (data + Data(repeating: 0, count: 24)).write(to: url)
    #expect(try await f.entries(url).count == 1)
}

@Test func invalidZIPFooters() async throws {
    let f = try Fixture()
    let data = try sample(f, comment: Data("comment".utf8))
    let url = f.url("invalid.zip")
    for invalid in [data.dropLast(), data + Data([0, 1, 0]), data + Data(repeating: 0, count: 4097)] {
        try invalid.write(to: url)
        await #expect(throws: ArchiveIssue.damaged) { _ = try await f.entries(url) }
    }
}
