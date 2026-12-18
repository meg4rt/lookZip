import Foundation
import Testing

@testable import ArchiveCore
@testable import SevenZipSupport

private let native = ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"]
private let externalCLI = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"]
private let fixturePath = ProcessInfo.processInfo.environment["LOOKZIP_RAR_FIXTURES"]

private func protectedEngine() throws -> LibArchiveEngine {
    let tool = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(native)), timeout: 10)
    return LibArchiveEngine(deflate64: tool, protectedDecoder: tool)
}

private func list(_ engine: LibArchiveEngine, _ url: URL, _ password: String? = nil) async throws
    -> [ArchiveEntry]
{
    var entries = [ArchiveEntry]()
    for try await event in engine.scan(request: .init(url, directoryPassword: password)) {
        if case .batch(let batch) = event { entries += batch }
    }
    return entries
}

@Test(.enabled(if: externalCLI != nil && native != nil), arguments: [true, false])
func protectedSevenZip(hidden: Bool) async throws {
    let f = try Fixture()
    let engine = try protectedEngine()
    let password = UUID().uuidString
    let filename = "项目/文档 = 1.txt"
    let source = try f.make(filename, String(repeating: "七星🌙", count: 32768))
    try f.make("项目/other.txt", "another member")
    try f.make("empty.txt", "")
    let url = f.url("protected.7z")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: try #require(externalCLI))
    proc.arguments = [
        "a", "-t7z", "-mmt=1", hidden ? "-mhe=on" : "-mhe=off", "-p", "-bd", "-bso0",
        "--", url.path, "项目", "empty.txt",
    ]
    proc.currentDirectoryURL = f.root
    let input = Pipe()
    proc.standardInput = input
    try input.fileHandleForWriting.write(contentsOf: Data((password + "\n" + password + "\n").utf8))
    try input.fileHandleForWriting.close()
    try proc.run()
    proc.waitUntilExit()
    try #require(proc.terminationStatus == 0)
    if hidden {
        await #expect(throws: ArchiveIssue.password) { _ = try await list(engine, url) }
        await #expect(throws: ArchiveIssue.password) { _ = try await list(engine, url, "bad") }
    }
    let entries = try await list(engine, url, hidden ? password : nil)
    let target = try #require(entries.first { $0.path == filename })
    #expect(target.isEncrypted)
    for key: String? in [nil, "incorrect"] {
        let expected: ArchiveIssue = key == nil || hidden ? .password : .passwordOrDamaged
        await #expect(throws: expected) {
            _ = try await engine.extract(
                request: .init(.init(url), to: f.root, ids: [target.id], password: key))
        }
    }
    #expect(!FileManager.default.fileExists(atPath: f.url("protected").path))
    let task = Task {
        try await engine.extract(request: .init(.init(url), to: f.root, password: password)) { p in
            if p.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        _ = try await task.value
        Issue.record("Cancelled extraction was published")
    } catch is CancellationError {}
    let result = try await engine.extract(
        request: .init(.init(url), to: f.root, ids: [target.id], password: password))
    #expect(result.url.lastPathComponent == "protected")
    let expected = try Data(contentsOf: source)
    #expect(try Data(contentsOf: result.url.appendingPathComponent(filename)) == expected)
    #expect(!FileManager.default.fileExists(atPath: result.url.appendingPathComponent("项目/other.txt").path))
    let all = try await engine.extract(request: .init(.init(url), to: f.root, password: password))
    #expect(try Data(contentsOf: all.url.appendingPathComponent("empty.txt")).isEmpty)
    #expect(
        try String(contentsOf: all.url.appendingPathComponent("项目/other.txt"), encoding: .utf8)
            == "another member")
    #expect(
        try FileManager.default.contentsOfDirectory(atPath: f.root.path).allSatisfy {
            !$0.hasPrefix(".lookzip-")
        })
}

@Test(
    .enabled(if: native != nil && fixturePath != nil),
    arguments: [
        "rar4_encrypted_filenames.rar", "rar5_encrypted_filenames.rar",
        "rar4_solid_encrypted.rar", "rar5_solid_encrypted.rar",
        "rar4_solid_encrypted_filenames.rar", "rar5_solid_encrypted_filenames.rar",
    ])
func protectedRAR(sample: String) async throws {
    let f = try Fixture()
    let exe = try protectedEngine()
    let url = URL(fileURLWithPath: try #require(fixturePath)).appendingPathComponent(sample)
    let hidden = sample.contains("filenames")
    if hidden {
        await #expect(throws: ArchiveIssue.password) { _ = try await list(exe, url) }
        await #expect(throws: ArchiveIssue.password) { _ = try await list(exe, url, "wrong") }
    }
    let entries = try await list(exe, url, hidden ? "password" : nil)
    let chosen = try #require(entries.first { $0.name == "b.txt" })
    for pw: String? in [nil, "wrong"] {
        // RAR4 does not have RAR5's explicit wrong-password result for file data.
        let expected: ArchiveIssue = pw != nil && !hidden && sample.hasPrefix("rar4") ? .passwordOrDamaged : .password
        await #expect(throws: expected) {
            _ = try await exe.extract(request: .init(.init(url), to: f.root, ids: [chosen.id], password: pw))
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).isEmpty)
    let one = try await exe.extract(
        request: .init(.init(url), to: f.root, ids: [chosen.id], password: "password"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: one.url.path) == ["b.txt"])
    let all = try await exe.extract(request: .init(.init(url), to: f.root, password: "password"))
    for name in ["a.txt", "b.txt", "c.txt", "d.txt"] {
        let value = try String(contentsOf: all.url.appendingPathComponent(name), encoding: .utf8)
        #expect(value == "This is from " + name)
    }
}

@Test(.enabled(if: fixturePath != nil))
func solidRARPreviewDistinguishesDamage() async throws {
    let root = URL(fileURLWithPath: try #require(fixturePath))
    let solid = root.appendingPathComponent("rar4_solid_encrypted.rar")
    let engine = LibArchiveEngine()
    func preview(_ url: URL) async throws {
        for try await _ in engine.scan(request: .init(url, preview: true)) {}
    }
    await #expect(throws: ArchiveIssue.unsupportedSolidRAR) { try await preview(solid) }
    await #expect(throws: ArchiveIssue.encryptedDirectory) {
        try await preview(root.appendingPathComponent("rar4_encrypted_filenames.rar"))
    }
    let fixture = try Fixture()
    let damaged = fixture.url("damaged.rar")
    var bytes = try Data(contentsOf: solid)
    // The first member follows the 7-byte signature and 13-byte archive header.
    // Break that member's header CRC before the reader encounters a solid member.
    try #require(bytes.count > 20)
    bytes[20] ^= 1
    try bytes.write(to: damaged)
    await #expect(throws: ArchiveIssue.damaged) { try await preview(damaged) }
}

func listingHeader(_ count: UInt32) -> Data {
    var data = Data("LZL2".utf8)
    withUnsafeBytes(of: count.littleEndian) { data.append(contentsOf: $0) }
    return data
}

func listingRecord(_ name: String, flags: UInt8 = 12, ticks: UInt64 = 116444736000000000) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    put(UInt32(name.utf8.count))
    put(flags)
    put(UInt64(4))
    put(UInt64.max)
    put(ticks)
    put(UInt32(0))
    data.append(contentsOf: name.utf8)
    return data
}

@Test func protectedCatalogValidation() throws {
    for name in ["../outside", "/absolute", "C:/file"] {
        #expect(throws: ArchiveIssue.unsafe) {
            try ProtectedCatalog.parse(listingHeader(1) + listingRecord(name), format: .sevenZip)
        }
    }
    let pair = listingHeader(2) + listingRecord("a") + listingRecord("a")
    let duplicate = try ProtectedCatalog.parse(pair, format: .rar)
    #expect(duplicate.items.map(\.id) == [1,2])
    let links = try ProtectedCatalog.parse(listingHeader(1) + listingRecord("abc", flags: 2), format: .rar5)
    #expect(links.items.first?.entry.type == .other)
    for invalid in [Data(), Data(pair.dropLast()), pair + [1], listingHeader(1) + listingRecord("file", flags: 3)] {
        #expect(throws: ArchiveIssue.damaged) { try ProtectedCatalog.parse(invalid, format: .sevenZip) }
    }
}

@Test(
    .enabled(if: native != nil && fixturePath != nil),
    arguments: ["split.7z.001", "rar5_multiarchive.part01.rar"])
func protectedVolumeSet(first: String) async throws {
    let f = try Fixture()
    let engine = try protectedEngine()
    let fixtures = URL(fileURLWithPath: try #require(fixturePath))
    let prefix = first.hasPrefix("split") ? "split.7z." : "rar5_multiarchive.part"
    let names = try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter {
        $0.hasPrefix(prefix)
    }.sorted()
    try #require(names.count >= 4)
    for name in names {
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: f.url(name))
    }
    let source = f.url(first)
    await #expect(throws: ArchiveIssue.openFirstVolume) { _ = try await list(engine, f.url(names[1])) }
    let entries = try await list(engine, source)
    let target = try #require(entries.first)
    let snapshot = try ArchiveSnapshot.archive(source)
    let request = ExtractionRequest(.init(source, snapshot: snapshot), to: f.root, ids: [target.id])
    let result = try await engine.extract(request: request)
    let data = try Data(contentsOf: result.url.appendingPathComponent(target.path))
    if first.hasPrefix("split") {
        #expect(try data == Data(contentsOf: fixtures.appendingPathComponent("data.txt")))
    } else {
        #expect(data.count == 144608)
    }
    let last = f.url(try #require(names.last))
    let held = f.url("last-volume")
    try FileManager.default.moveItem(at: last, to: held)
    await #expect(throws: ArchiveIssue.missingVolume) { _ = try await list(engine, source) }
    try FileManager.default.moveItem(at: held, to: last)
    let middle = f.url(names[1])
    try Data(contentsOf: middle).write(to: middle, options: .atomic)
    await #expect(throws: ArchiveIssue.changed) { _ = try await engine.extract(request: request) }
    try FileManager.default.moveItem(at: middle, to: f.url("moved"))
    await #expect(throws: ArchiveIssue.missingVolume) { _ = try await list(engine, source) }
}

private struct UnexpectedHelper: ProtectedArchiveDecoder {
    func readDirectory(
        _ url: URL, format: ProtectedFormat, password: String?,
        receive: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        Issue.record("Unexpected helper launch")
        throw ArchiveIssue.helperFailure
    }
    func extractMembers(
        _ ids: [UInt64], from url: URL, format: ProtectedFormat, password: String?,
        size: Int64, write: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        Issue.record("Unexpected helper extraction")
        throw ArchiveIssue.helperFailure
    }
}

@Test func protectedRoutingIsolation() async throws {
    let f = try Fixture()
    let engine = LibArchiveEngine(protectedDecoder: UnexpectedHelper())
    try f.make("test.txt", "contents")
    try f.run("/usr/bin/tar", ["--format=7zip", "-cf", "plain.7z", "test.txt"])
    let url = f.url("plain.7z")
    #expect(try await list(engine, url).count == 1)
    let result = try await engine.extract(request: .init(.init(url), to: f.root))
    #expect(
        try String(contentsOf: result.url.appendingPathComponent("test.txt"), encoding: .utf8) == "contents")
    if let fixturePath {
        let hidden = URL(fileURLWithPath: fixturePath).appendingPathComponent("hidden.7z")
        let request = ArchiveScanRequest(hidden, preview: true, directoryPassword: "unused")
        #expect(request.directoryPassword == nil)
        await #expect(throws: ArchiveIssue.encryptedDirectory) {
            for try await _ in engine.scan(request: request) {}
        }
    }
}

@Test(.enabled(if: externalCLI != nil && native != nil)) func protectedGeneratedVolumes() async throws {
    let f = try Fixture()
    let engine = try protectedEngine()
    let source = try f.make("example.txt", String(repeating: "local test data\n", count: 8192))
    try f.run(
        try #require(externalCLI),
        ["a", "-t7z", "-mx=0", "-v32k", "-bd", "-bso0", "--", "example.7z", "example.txt"])
    let first = f.url("example.7z.001")
    let entries = try await list(engine, first)
    try #require(entries.count == 1)
    let result = try await engine.extract(request: .init(.init(first), to: f.root))
    #expect(result.url.lastPathComponent == "example")
    let expected = try Data(contentsOf: source)
    #expect(try Data(contentsOf: result.url.appendingPathComponent("example.txt")) == expected)
    try FileManager.default.moveItem(at: f.url("example.7z.002"), to: f.url("held"))
    await #expect(throws: ArchiveIssue.missingVolume) { _ = try await list(engine, first) }
}

@Test func protectedParserHandlesByteBoundaries() throws {
    let listing = listingHeader(2) + listingRecord("资料/文件🌍") + listingRecord("second")
    for n in [1, 2, 7, 37, 1024] {
        let parser = ProtectedListingParser(format: .sevenZip)
        try listing.withUnsafeBytes { raw in
            for i in stride(from: 0, to: raw.count, by: n) {
                try parser.feed(UnsafeRawBufferPointer(rebasing: raw[i..<min(i + n, raw.count)]))
            }
        }
        let items = try parser.finish().items
        #expect(items.map(\.name) == ["资料/文件🌍", "second"])
        #expect(items.first?.entry.rawPath == Data("资料/文件🌍".utf8))
    }
    let parser = ProtectedListingParser(format: .sevenZip)
    let huge = listingHeader(100001)
    #expect(throws: ArchiveIssue.helperLimit) { try huge.withUnsafeBytes { try parser.feed($0) } }
}

@Test func standaloneRARHeaderOverridesNumberedName() throws {
    let f = try Fixture()
    for (name, hex) in [
        ("x.part01.rar", "526172211a0700cf907300000d00000000000000"),
        ("y.part2.rar", "526172211a070100f3e182eb0b0105070006010180808000"),
        ("z.part1.rar", "526172211a070100ae23d29021040000010f680bb0d0a7c8"),
    ] {
        let data = Data(
            stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }
        )
        let file = f.url(name)
        try data.write(to: file)
        #expect(try !ArchiveSnapshot.archive(file).isMultipart)
    }
}

@Test(.enabled(if: native != nil && fixturePath != nil))
func renamedSingleRAROpens() async throws {
    let f = try Fixture()
    let fixtures = URL(fileURLWithPath: try #require(fixturePath))
    let engine = try protectedEngine()
    for name in ["photos.part1.rar", "photos.part2.rar"] {
        let file = f.url(name)
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent("rar5_compressed.rar"), to: file)
        #expect(try await list(engine, file).count == 1)
    }
}

private struct DamagedListing: ProtectedArchiveDecoder {
    func readDirectory(
        _ url: URL, format: ProtectedFormat, password: String?,
        receive: (UnsafeRawBufferPointer) throws -> Void
    ) throws { throw ArchiveIssue.damaged }
    func extractMembers(
        _ ids: [UInt64], from url: URL, format: ProtectedFormat, password: String?,
        size: Int64, write: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        Issue.record("Attempt to extract damaged input")
    }
}

@Test(.enabled(if: externalCLI != nil && native != nil)) func intactVolumeSetPreservesDamage() async throws {
    let f = try Fixture()
    try f.make("input.txt", String(repeating: "data", count: 65536))
    try f.run(
        try #require(externalCLI), ["a", "-t7z", "-mx=0", "-v32k", "-bd", "-bso0", "--", "test.7z", "input.txt"])
    let first = f.url("test.7z.001")
    let injected = LibArchiveEngine(protectedDecoder: DamagedListing())
    await #expect(throws: ArchiveIssue.damaged) { _ = try await list(injected, first) }
    var bytes = try Data(contentsOf: first)
    bytes[15] ^= 1
    try bytes.write(to: first)
    #expect(throws: ArchiveIssue.damaged) { _ = try ArchiveSnapshot.archive(first) }
}

@Test(arguments: ["\u{301}name", "\u{FE0F}File", "\u{301}a = b"])
func protectedLeadingMark(name: String) throws {
    let data = listingHeader(1) + listingRecord(name)
    let parser = ProtectedListingParser(format: .sevenZip)
    try data.withUnsafeBytes { raw in
        for i in raw.indices { try parser.feed(UnsafeRawBufferPointer(rebasing: raw[i...i])) }
    }
    let result = try parser.finish()
    #expect(result.items.map { Data($0.name.utf8) } == [Data(name.utf8)])
    #expect(result.items.first?.date == Date(timeIntervalSince1970: 0))
}

@Test func protectedInvalidFieldUTF8() {
    var bytes = listingHeader(1) + listingRecord("a")
    bytes[bytes.count-1] = 0xff
    #expect(throws: ArchiveIssue.encoding) { try ProtectedCatalog.parse(bytes, format: .sevenZip) }
}
