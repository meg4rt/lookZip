import ArchiveCore
import Darwin
import Foundation
import Testing

// For exact process-wide measurements run this test alone via Scripts/check-cancellation.sh.
private struct ResourceSample {
    let descriptors: Int
    let liveBytes: Int
    let rss: UInt64

    init() {
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        liveBytes = Int(stats.size_in_use)
        descriptors = (0..<1024).reduce(0) { n, fd in
            n + (fcntl(Int32(fd), F_GETFD) >= 0 ? 1 : 0)
        }
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / 4)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        rss = status == KERN_SUCCESS ? info.resident_size : 0
    }
}

@Test func cancelledZIPWriterReleasesResources() async throws {
    let isolated = ProcessInfo.processInfo.environment["LOOKZIP_CHECK_RESOURCES"] == "1"
    let f = try Fixture()
    let original = try f.make("existing.zip", "preserve")
    let source = f.url("sample.txt")
    try Data(String(repeating: "Example LookZip ", count: 16384).utf8).write(to: source)
    let request = CompressionRequest([source], to: original)
    let rounds = isolated ? 120 : 6
    var baseline: ResourceSample?
    for i in 1...rounds {
        let task = Task {
            try await LibArchiveEngine().create(request: request) { progress in
                if progress.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            Issue.record("A cancelled ZIP was committed")
            return
        } catch is CancellationError {}
        let names = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
        try #require(Set(names) == ["existing.zip", "sample.txt"])
        if isolated && [10, 60, 120].contains(i) {
            try await Task.sleep(for: .milliseconds(20))
            let sample = ResourceSample()
            print("writer-cancel round=\(i) fd=\(sample.descriptors) live=\(sample.liveBytes) rss=\(sample.rss)")
            if let baseline {
                #expect(sample.descriptors <= baseline.descriptors)
                // Allow test framework and allocator noise. The old writer leaked ~262 KiB per run.
                #expect(sample.liveBytes <= baseline.liveBytes + 2 * 1024 * 1024)
            } else {
                baseline = sample
            }
        }
    }
    #expect(try Data(contentsOf: original) == Data("preserve".utf8))
    let result = try await f.engine.create(request: request)
    let unpacked = try await f.engine.extract(request: .init(.init(result.url), to: f.root))
    let copy = try Data(contentsOf: unpacked.url.appendingPathComponent("sample.txt"))
    #expect(try copy == Data(contentsOf: source))
}
