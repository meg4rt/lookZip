import ArchiveCore
import CryptoKit
import Darwin
import Foundation
import Testing

@testable import SevenZipSupport

// Run each format in a fresh process. ru_maxrss is a process lifetime high-water mark.
private let benchmarkMode = ProcessInfo.processInfo.environment["LOOKZIP_CREATE_BENCH"]

private func usage(_ who: Int32) throws -> (cpu: Double, rss: Int) {
    var r = rusage()
    try #require(getrusage(who, &r) == 0)
    let cpu = Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec)
        + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1_000_000
    return (cpu, Int(r.ru_maxrss))
}

private func digest(_ url: URL) throws -> SHA256.Digest {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let bytes = try file.read(upToCount: 1 << 20), !bytes.isEmpty {
        hash.update(data: bytes)
    }
    return hash.finalize()
}

@Test(.enabled(if: benchmarkMode != nil)) func creationBenchmark() async throws {
    let mode = try #require(benchmarkMode)
    try #require(["zip", "7z", "encrypted"].contains(mode))
    let helper = try #require(ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"])
    let tool = SevenZipProcessRunner(executable: URL(fileURLWithPath: helper))
    let engine = LibArchiveEngine(deflate64: tool, protectedDecoder: tool, sevenZipWriter: tool)
    let f = try Fixture()
    let input = try f.make("mixed.bin", "")
    let file = try FileHandle(forWritingTo: input)
    // 256 pairs of 32 KiB repeatable pseudo-random data and 32 KiB zeros.
    var state: UInt64 = 42
    var block = Data(count: 65536)
    for _ in 0..<256 {
        block.withUnsafeMutableBytes { buffer in
            for i in 0..<4096 {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                buffer.storeBytes(of: state.littleEndian, toByteOffset: i * 8, as: UInt64.self)
            }
        }
        try file.write(contentsOf: block)
    }
    try file.close()
    let reference = try digest(input)
    let format: CreationFormat = mode == "zip" ? .zip : .sevenZip
    let password = mode == "encrypted" ? UUID().uuidString : nil
    let request = CompressionRequest([input], to: f.url("sample." + format.rawValue),
                                     verify: true, format: format, password: password)
    for round in 0...3 {
        let before = try usage(RUSAGE_SELF).cpu + usage(RUSAGE_CHILDREN).cpu
        let start = ProcessInfo.processInfo.systemUptime
        let output = try await engine.create(request: request).url
        let seconds = ProcessInfo.processInfo.systemUptime - start
        let host = try usage(RUSAGE_SELF)
        let child = try usage(RUSAGE_CHILDREN)
        let size = try #require(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        print("CREATE", mode, round, seconds, size, (host.cpu + child.cpu - before) * 100 / seconds,
              host.rss, child.rss)
        // Extract only after all measurements to keep its memory out of the high-water marks.
        if round == 3 {
            let folder = try await engine.extract(request: .init(.init(output), to: f.root, password: password)).url
            let actual = try digest(folder.appendingPathComponent(input.lastPathComponent))
            #expect(actual == reference)
        }
        try FileManager.default.removeItem(at: output)
    }
}
