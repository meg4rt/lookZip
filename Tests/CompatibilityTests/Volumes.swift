import Foundation
import Testing
@testable import ArchiveCore
@testable import SevenZipSupport

private let tool = ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"]
private func volumeEngine() throws -> LibArchiveEngine {
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(tool)))
    return LibArchiveEngine(deflate64: helper, protectedDecoder: helper, sevenZipWriter: helper)
}

private func payload() -> Data {
    var bytes = Data(count: 192 << 10)
    bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    return bytes
}

@Test(.enabled(if: tool != nil))
func volumeReadInfoZIP() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let data = payload()
    try data.write(to: f.url("body.bin"))
    try f.make("other.txt")
    try f.run("/usr/bin/zip", ["-q","-0","-s","64k","test.zip","body.bin","other.txt"])
    let fm = FileManager.default
    let middle = f.url("test.Z02")
    try fm.moveItem(at: f.url("test.z02"), to: f.url("held"))
    try fm.moveItem(at: f.url("held"), to: middle)
    let last = f.url("test.zip")
    #expect(throws: ArchiveIssue.openFirstVolume) { try ArchiveSnapshot.archive(middle) }
    for entry in [last, f.url("test.z01")] {
        var names = [String]()
        for try await event in engine.scan(request: .init(entry, preview: true)) {
            if case .batch(let batch) = event { names += batch.map(\.path) }
            if case .finished(let info) = event { #expect(info.directoryOnly) }
        }
        #expect(names == ["body.bin", "other.txt"])
    }
    let snap = try ArchiveSnapshot.archive(last)
    #expect(snap.volumeNames.count == 4)
    for name in ["test.z01","test.zip"] {
        let url = f.url(name)
        var names = [String]()
        for try await event in engine.scan(request: .init(url)) {
            if case .batch(let entries) = event { names += entries.map(\.path) }
        }
        #expect(names == ["body.bin", "other.txt"])
        let result = try await engine.extract(request: .init(.init(url), to: f.root, ids: [1]))
        #expect(try Data(contentsOf: result.url.appendingPathComponent("body.bin")) == data)
        #expect(!fm.fileExists(atPath: result.url.appendingPathComponent("other.txt").path))
    }
    try Data(contentsOf: middle).write(to: middle, options: .atomic)
    await #expect(throws: ArchiveIssue.changed) {
        _ = try await engine.extract(request: .init(.init(last, snapshot: snap), to: f.root))
    }
    try fm.moveItem(at: middle, to: f.url("held"))
    #expect(throws: ArchiveIssue.missingVolume) { try ArchiveSnapshot.archive(last) }
    try fm.createSymbolicLink(at: middle, withDestinationURL: f.url("held"))
    #expect(throws: ArchiveIssue.unsafe) { try ArchiveSnapshot.archive(last) }
    try fm.removeItem(at: last)
    #expect(throws: ArchiveIssue.missingVolume) { try ArchiveSnapshot.archive(f.url("test.z01")) }
}

@Test(.enabled(if: tool != nil))
func volumeReadByteSplitZIP() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let bytes = payload()
    try bytes.write(to: f.url("body.bin"))
    try f.run("/usr/bin/zip", ["-q","-0","original.zip","body.bin"])
    let archive = try Data(contentsOf: f.url("original.zip"))
    let source = f.url("parts.zip.001")
    try archive.dropLast(10).write(to: source)
    try archive.suffix(10).write(to: f.url("parts.zip.002"))
    var preview = [String]()
    for try await event in engine.scan(request: .init(source, preview: true)) {
        if case .batch(let entries) = event { preview += entries.map(\.path) }
    }
    #expect(preview == ["body.bin"])
    let output = try await engine.extract(request: .init(.init(source), to: f.root))
    #expect(try Data(contentsOf: output.url.appendingPathComponent("body.bin")) == bytes)
    #expect(throws: ArchiveIssue.openFirstVolume) { try ArchiveSnapshot.archive(f.url("parts.zip.002")) }
    try FileManager.default.removeItem(at: f.url("parts.zip.002"))
    #expect(throws: ArchiveIssue.missingVolume) { try ArchiveSnapshot.archive(source) }
}

@Test(.enabled(if: tool != nil), arguments: 0..<6)
func volumeWriteRoundTrip(mode: Int) async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let data = payload()
    let source = try f.make("资料/文件🌏.bin")
    try data.write(to: source)
    try f.make("资料/empty", "")
    try f.make("资料/last", "last item")
    let format: CreationFormat = mode < 3 ? .zip : .sevenZip
    let key = mode % 3 == 0 ? nil : "测试-🍎-Test123"
    let target = f.url("out." + format.rawValue)
    let existing = try f.make("out/keep", "existing")
    let request = CompressionRequest([f.url("资料")], to: target, format: format, password: key,
                                     zipEncryption: mode == 2 ? .zipCrypto : .aes256,
                                     encryptFilenames: mode == 5, volumeSize: 65536)
    let result = try await engine.create(request: request)
    let group = result.url.deletingLastPathComponent()
    #expect(group.lastPathComponent == "out 2")
    #expect(try String(contentsOf: existing, encoding: .utf8) == "existing")
    let names = try FileManager.default.contentsOfDirectory(atPath: group.path).sorted()
    #expect(names == (format == .zip ? ["out.z01","out.z02","out.z03","out.zip"]
                     : ["out.7z.001","out.7z.002","out.7z.003","out.7z.004"]))
    for name in names {
        #expect(try ArchiveSnapshot.read(group.appendingPathComponent(name)).size <= 65536)
    }
    if key != nil {
        await #expect(throws: ArchiveIssue.password) {
            _ = try await engine.extract(request: .init(.init(result.url), to: f.root))
        }
        do {
            _ = try await engine.extract(request: .init(.init(result.url), to: f.root, password: "incorrect"))
            Issue.record("Incorrect password succeeded")
        } catch let error as ArchiveIssue {
            #expect(error == .password || error == .passwordOrDamaged)
        }
    }
    let output = try await engine.extract(request: .init(.init(result.url), to: f.root, password: key))
    #expect(try Data(contentsOf: output.url.appendingPathComponent("资料/文件🌏.bin")) == data)
    #expect(try Data(contentsOf: output.url.appendingPathComponent("资料/empty")).isEmpty)
    #expect(try String(contentsOf: output.url.appendingPathComponent("资料/last"), encoding: .utf8) == "last item")
    if let cli = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.arguments = ["t", "-bso0", "--", result.url.path]
        let pipe = Pipe()
        process.standardInput = pipe
        if let key { try pipe.fileHandleForWriting.write(contentsOf: Data((key + "\n").utf8)) }
        try pipe.fileHandleForWriting.close()
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}

@Test(.enabled(if: tool != nil), arguments: [CreationFormat.zip, .sevenZip])
func volumeWriteCancellation(format: CreationFormat) async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let file = try f.make("source.bin")
    let target = f.url("dest." + format.rawValue)
    let request = CompressionRequest([file], to: target, format: format, volumeSize: 65536)
    try payload().write(to: file)
    for phase in [tr("正在分卷 ", "Splitting "), tr("正在校验分卷 ", "Verifying volume ")] {
        let task = Task {
            try await engine.create(request: request) { p in
                if p.name.hasPrefix(phase) { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["source.bin"])
    }
    try Data("tiny".utf8).write(to: file)
    let single = try await engine.create(request: request)
    #expect(single.url.lastPathComponent == target.lastPathComponent)
}

@Test(.enabled(if: tool != nil))
func volumeWriteCentralDirectorySpansDisks() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    for n in 0..<1000 { try f.make("many/item-\(n).txt", "data-\(n)") }
    let file = try await engine.create(request: .init([f.url("many")], to: f.url("batch.zip"), volumeSize: 65536)).url
    let snap = try ArchiveSnapshot.archive(file)
    #expect(snap.volumeNames.count >= 3)
    var previewCount = 0
    for try await event in engine.scan(request: .init(file, preview: true)) {
        if case .batch(let entries) = event { previewCount += entries.count }
    }
    #expect(previewCount == 1001)
    var selected: UInt64?
    for try await event in engine.scan(request: .init(file)) {
        if case .batch(let entries) = event, let e = entries.first(where: { $0.name == "item-999.txt" }) {
            selected = e.id
        }
    }
    let id = try #require(selected)
    let out = try await engine.extract(request: .init(.init(file), to: f.root, ids: [id]))
    #expect(try String(contentsOf: out.url.appendingPathComponent("many/item-999.txt"), encoding: .utf8) == "data-999")
    if let cli = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        try f.run(cli, ["t", "-bso0", "--", file.path])
    }
}

@Test(.enabled(if: tool != nil))
func volumeWriteCorruptionAndLimits() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let input = f.url("data.bin")
    let bytes = payload()
    try bytes.write(to: input)
    await #expect(throws: ArchiveIssue.invalidVolumeSize) {
        _ = try await engine.create(request: .init([input], to: f.url("too-small.zip"), volumeSize: 1))
    }
    let file = try await engine.create(request: .init([input], to: f.url("parts.zip"), volumeSize: 65536)).url
    let middle = file.deletingLastPathComponent().appendingPathComponent("parts.z02")
    var part = try Data(contentsOf: middle)
    part[100] ^= 1
    try part.write(to: middle)
    await #expect(throws: ArchiveIssue.damaged) {
        _ = try await engine.extract(request: .init(.init(file), to: f.root))
    }
    #expect(try Data(contentsOf: input) == bytes)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == ["data.bin", "parts"])
}

@Test(.enabled(if: tool != nil))
func volumeWriteRejectsTooManyParts() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let file = f.url("large.bin")
    var bytes = Data(count: 256 * 65536)
    bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    try bytes.write(to: file)
    await #expect(throws: ArchiveIssue.volumeLimit) {
        _ = try await engine.create(request: .init([file], to: f.url("large.zip"), volumeSize: 65536))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["large.bin"])
}

// Force ZIP64 offsets and end records on a small stored ZIP to exercise rebasing
// without allocating a multi-gigabyte test fixture.
@Test(.enabled(if: tool != nil))
func volumeWriteZIP64() async throws {
    let f = try Fixture()
    let data = payload()
    try data.write(to: f.url("payload.bin"))
    try f.run("/usr/bin/zip", ["-q", "-X", "-0", "original.zip", "payload.bin"])
    let source = f.url("original.zip")
    var bytes = try Data(contentsOf: source)
    let end = bytes.count - 22
    let central = try bytes.long(end + 16)
    try #require(bytes.word(central + 30) == 0)
    try #require(bytes.long(central + 42) == 0)
    func le<T: FixedWidthInteger>(_ n: T) -> Data {
        withUnsafeBytes(of: n.littleEndian) { Data($0) }
    }
    bytes.removeSubrange(end...)
    bytes.replaceSubrange(central + 30..<central + 32, with: le(UInt16(12)))
    bytes.replaceSubrange(central + 42..<central + 46, with: le(UInt32.max))
    bytes += le(UInt16(1)) + le(UInt16(8)) + le(UInt64(0))
    let locatorOffset = bytes.count
    let directorySize = UInt64(locatorOffset - central)
    bytes += le(UInt32(0x06064b50)) + le(UInt64(44)) + le(UInt16(45)) + le(UInt16(45))
    bytes += le(UInt64(0)) + le(UInt64(1)) + le(UInt64(1)) + le(directorySize) + le(UInt64(central))
    bytes += le(UInt32(0x07064b50)) + le(UInt32(0)) + le(UInt64(locatorOffset)) + le(UInt32(1))
    bytes += le(UInt32(0x06054b50)) + le(UInt32(0)) + le(UInt16(1)) + le(UInt16(1))
    bytes += le(UInt32(directorySize)) + le(UInt32.max) + le(UInt16(0))
    try bytes.write(to: source)
    let parts = f.url("parts")
    try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: false)
    let request = CompressionRequest([f.url("payload.bin")], to: f.url("group.zip"), volumeSize: 65536)
    let writer = try VolumeWriter(source: source, folder: parts, request: request, limit: 65536) { _, _ in }
    let last = try writer.write(source: source, length: bytes.count)
    try writer.verify { _, _ in }
    let engine = try volumeEngine()
    let out = try await engine.extract(request: .init(.init(last), to: f.root))
    #expect(try Data(contentsOf: out.url.appendingPathComponent("payload.bin")) == data)
    if let cli = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        try f.run(cli, ["t", "-bso0", "--", last.path])
    }
}

// Opt-in because the source, staging archive and volumes need about 13 GiB.
@Test(.enabled(if: tool != nil && ProcessInfo.processInfo.environment["LOOKZIP_LARGE_VOLUMES"] == "1"))
func volumeWriteLargeZIP64() async throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/large-zip-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try #require((try root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity ?? 0) > 16 << 30)
    let engine = try volumeEngine()
    let large = root.appendingPathComponent("large.bin")
    try Data().write(to: large)
    let tail = root.appendingPathComponent("tail.txt")
    try Data("after four GiB".utf8).write(to: tail)
    let file = try FileHandle(forWritingTo: large)
    let block = payload()
    for _ in 0..<21846 { try file.write(contentsOf: block) }
    try file.close()
    let entry = try await engine.create(request: .init([large, tail], to: root.appendingPathComponent("big.zip"),
        level: 1, volumeSize: 4_000_000_000)).url
    #expect(try ArchiveSnapshot.archive(entry).volumeNames.count == 2)
    let out = try await engine.extract(request: .init(.init(entry), to: root))
    let reader = try FileHandle(forReadingFrom: out.url.appendingPathComponent("large.bin"))
    defer { try? reader.close() }
    for _ in 0..<21846 {
        try autoreleasepool {
            guard try reader.read(upToCount: block.count) == block else { throw ArchiveIssue.damaged }
        }
    }
    #expect(try reader.read(upToCount: 1) == nil)
    #expect(try String(contentsOf: out.url.appendingPathComponent("tail.txt"), encoding: .utf8) == "after four GiB")
    if let cli = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        try Fixture().run(cli, ["t", "-bso0", "--", entry.path])
    }
}

@Test(.enabled(if: tool != nil), arguments: [CreationFormat.zip, .sevenZip])
func volumeWriteWithoutWholeArchive(format: CreationFormat) async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let data = payload()
    try data.write(to: f.url("data"))
    let root = f.root
    let entry = try await engine.create(request: .init([f.url("data")], to: f.url("sample." + format.rawValue),
        format: format, volumeSize: 65536)) { p in
        guard p.name.hasPrefix(tr("正在校验分卷 ", "Verifying volume ")) else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix(".lookzip-") {
            let stage = root.appendingPathComponent(name)
            #expect(!FileManager.default.fileExists(atPath: stage.appendingPathComponent("archive." + format.rawValue).path))
        }
    }
    #expect(try ArchiveSnapshot.archive(entry.url).volumeNames.count == 4)
}

@Test func volumeReadOnlyLastDisk() async throws {
    let f = try Fixture()
    try payload().write(to: f.url("data"))
    try f.run("/usr/bin/zip", ["-q", "-0", "-s", "64k", "set.zip", "data"])
    try FileManager.default.removeItem(at: f.url("set.z01"))
    var paths = [String]()
    for try await event in f.engine.scan(request: .init(f.url("set.zip"), preview: true)) {
        if case .batch(let items) = event { paths += items.map(\.path) }
        if case .finished(let info) = event { #expect(info.directoryOnly) }
    }
    #expect(paths == ["data"])
    #expect(throws: ArchiveIssue.missingVolume) { try ArchiveSnapshot.archive(f.url("set.zip")) }
}

@Test(.enabled(if: tool != nil))
func volumeRead7zPreview() async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let source = f.url("data.bin")
    try payload().write(to: source)
    let entry = try await engine.create(request: .init([source], to: f.url("data.7z"), format: .sevenZip, volumeSize: 65536))
    var names = [String]()
    for try await event in f.engine.scan(request: .init(entry.url, preview: true)) {
        if case .batch(let batch) = event { names += batch.map(\.path) }
    }
    #expect(names == ["data.bin"])
}

@Test(.enabled(if: tool != nil && ProcessInfo.processInfo.environment["LOOKZIP_DISK_TEST"] == "1"),
      arguments: [CreationFormat.zip, .sevenZip])
func volumePeakDisk(format: CreationFormat) async throws {
    let f = try Fixture()
    let engine = try volumeEngine()
    let file = try f.make("sample.bin", "")
    let handle = try FileHandle(forWritingTo: file)
    for _ in 0..<342 { try handle.write(contentsOf: payload()) }
    try handle.close()
    let target = f.url("archive." + format.rawValue)
    let root = f.root
    let job = Task { try await engine.create(request: .init([file], to: target, level: 1, format: format, volumeSize: 8 << 20)) }
    let meter = Task.detached { () -> Int64 in
        var peak: Int64 = 0
        while !Task.isCancelled {
            let size = autoreleasepool { () -> Int64 in
                var summed: Int64 = 0
                let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
                while let u = walk?.nextObject() as? URL {
                    if u.lastPathComponent == "sample.bin" { continue }
                    var info = stat()
                    if lstat(u.path, &info) == 0 { summed += info.st_blocks * 512 }
                }
                return summed
            }
            peak = max(peak, size)
            try? await Task.sleep(for: .milliseconds(10))
        }
        return peak
    }
    defer { meter.cancel() }
    let entry = try await job.value
    let final = try ArchiveSnapshot.archive(entry.url).packedBytes
    meter.cancel()
    let peak = await meter.value
    print("VOLUME_DISK", format, "peak", peak, "final", final)
    #expect(peak >= final * 95 / 100 && peak <= final * 105 / 100)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_RAR_FIXTURES"] != nil))
func volumeReadRARPreviewFallback() async throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["LOOKZIP_RAR_FIXTURES"]))
    let url = root.appendingPathComponent("rar5_multiarchive.part01.rar")
    await #expect(throws: ArchiveIssue.rarVolumePreview) {
        for try await _ in LibArchiveEngine().scan(request: .init(url, preview: true)) {}
    }
}
