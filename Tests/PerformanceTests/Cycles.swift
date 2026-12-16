import ArchiveCore
import CryptoKit
import Darwin
import Foundation
import Testing

@Test func repeatOneHundredTimes() async throws {
    let f = try Fixture()
    let input = try f.make("cycle.txt", String(repeating: "LookZip", count: 8192))
    let digest = SHA256.hash(data: try Data(contentsOf: input))
    for i in 1...100 {
        let zip = try await f.engine.create(request: .init([input], to: f.url("iteration-\(i).zip"))).url
        var count = 0
        for try await event in f.engine.scan(request: .init(zip, preview: true)) {
            if case .batch(let items) = event { count += items.count }
        }
        #expect(count == 1)
        let output = try await f.engine.extract(request: .init(.init(zip), to: f.root)).url
        #expect(try SHA256.hash(data: Data(contentsOf: output.appendingPathComponent("cycle.txt"))) == digest)
        if i % 20 == 0 {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print("cycles=\(i) process_maxrss_bytes=\(usage.ru_maxrss)")
        }
    }
}
@Test func cancelExtract() async throws {
    let f = try Fixture()
    let input = try f.make("large", String(repeating: "f", count: 2 << 20))
    let zip = try await f.engine.create(request: .init([input], to: f.url("aborted.zip"))).url
    let r = ExtractionRequest(.init(zip), to: f.root)
    let task = Task {
        try await LibArchiveEngine().extract(request: r) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch is CancellationError {}
    let files = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
    #expect(Set(files) == ["large", "aborted.zip"])
}
