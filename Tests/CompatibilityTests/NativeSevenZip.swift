@testable import ArchiveCore
import Darwin
import Foundation
import Testing

@testable import SevenZipSupport

private let nativePath = ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"]
private let nativeFixtures = ProcessInfo.processInfo.environment["LOOKZIP_RAR_FIXTURES"]
private var nativeSamplesAvailable: Bool { nativePath != nil && nativeFixtures != nil }

private func nativeEngine() throws -> LibArchiveEngine {
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(nativePath)))
    return LibArchiveEngine(deflate64: helper, protectedDecoder: helper, sevenZipWriter: helper)
}

private func nativeEntries(_ engine: LibArchiveEngine, _ url: URL, password: String? = nil) async throws -> [ArchiveEntry] {
    var entries = [ArchiveEntry]()
    for try await event in engine.scan(request: .init(url, directoryPassword: password)) {
        if case .batch(let batch) = event { entries += batch }
    }
    return entries
}

@Test(.enabled(if: nativeSamplesAvailable), arguments: [
    ("ordinary.7z", nil as String?),
    ("locked.7z", "DemoOnly" as String?),
    ("hidden.7z", "DemoOnly" as String?),
    ("aes.zip", "DemoOnly" as String?),
    ("zipcrypto.zip", "DemoOnly" as String?),
    ("rar5_compressed.rar", nil as String?),
    ("rar4_solid_encrypted.rar", "password" as String?),
    ("rar5_solid_encrypted.rar", "password" as String?),
    ("rar4_encrypted_filenames.rar", "password" as String?),
    ("rar5_encrypted_filenames.rar", "password" as String?),
    ("split.7z.001", nil as String?),
    ("rar5_multiarchive.part01.rar", nil as String?),
])
func nativeReadListExtractRoundTrip(sample: String, password: String?) async throws {
    let f = try Fixture()
    let fixtures = URL(fileURLWithPath: try #require(nativeFixtures))
    let source = f.url(sample)
    if sample.contains("part01") {
        let prefix = "rar5_multiarchive.part"
        for name in try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter({ $0.hasPrefix(prefix) }) {
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: f.url(name))
        }
    } else if sample == "split.7z.001" {
        for i in 1...4 {
            let name = String(format: "split.7z.%03d", i)
            try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: f.url(name))
        }
    } else {
        try FileManager.default.copyItem(at: fixtures.appendingPathComponent(sample), to: source)
    }
    let engine = try nativeEngine()
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(nativePath)))
    let format: ProtectedFormat
    if source.pathExtension.lowercased() == "zip" {
        format = .zip
    } else {
        let signature = try #require(try ProtectedFormat.detect(source))
        let snapshot = try ArchiveSnapshot.archive(source)
        format = signature == .sevenZip && snapshot.isMultipart ? .splitSevenZip : signature
    }
    var raw = Data()
    try helper.readDirectory(source, format: format, password: password) { raw.append(contentsOf: $0) }
    let catalog = try ProtectedCatalog.parse(raw, format: format)
    let nativeItem = try #require(catalog.items.first { $0.type == .file })
    var nativeBytes = Data()
    try helper.extractMembers([nativeItem.id], from: source, format: format, password: password,
                              size: nativeItem.size) { nativeBytes.append(contentsOf: $0) }
    #expect(nativeBytes.count == nativeItem.size)
    let entries = try await nativeEntries(engine, source, password: password)
    let selected = try #require(entries.first(where: { !$0.folder && $0.type == .file }))
    let size = try #require(selected.size)
    let result = try await engine.extract(request: .init(
        .init(source), to: f.root, ids: [selected.id], password: password))
    let output = result.url.appendingPathComponent(selected.path)
    #expect(try Data(contentsOf: output).count == size)
    #expect(try Data(contentsOf: output) == nativeBytes)
}

@Test(.enabled(if: nativeSamplesAvailable))
func nativeReaderRejectsWrongPasswordAndMissingVolume() async throws {
    let f = try Fixture()
    let fixtures = URL(fileURLWithPath: try #require(nativeFixtures))
    let hidden = f.url("hidden.7z")
    try FileManager.default.copyItem(at: fixtures.appendingPathComponent("hidden.7z"), to: hidden)
    let engine = try nativeEngine()
    await #expect(throws: ArchiveIssue.password) {
        _ = try await nativeEntries(engine, hidden, password: "wrong")
    }
    let volumes = ["rar5_multiarchive.part01.rar", "rar5_multiarchive.part02.rar"]
    for name in volumes { try FileManager.default.copyItem(at: fixtures.appendingPathComponent(name), to: f.url(name)) }
    await #expect(throws: ArchiveIssue.missingVolume) {
        _ = try await nativeEntries(engine, f.url(volumes[0]))
    }
}

@Test(.enabled(if: nativeSamplesAvailable))
func nativeReaderHandlesDeflate64ZipSelection() async throws {
    let f = try Fixture()
    let fixtures = URL(fileURLWithPath: try #require(nativeFixtures))
    let zip = f.url("deflate64.zip")
    try FileManager.default.copyItem(at: fixtures.appendingPathComponent("deflate64.zip"), to: zip)
    let engine = try nativeEngine()
    let entries = try await nativeEntries(engine, zip)
    let selected = try #require(entries.first { !$0.folder && $0.compressedSize != nil })
    let size = try #require(selected.size)
    let result = try await engine.extract(request: .init(.init(zip), to: f.root, ids: [selected.id]))
    let actual = try Data(contentsOf: result.url.appendingPathComponent(selected.path))
    #expect(actual.count == size)
    #expect(try Data(contentsOf: fixtures.appendingPathComponent("data.txt")) == actual)
}

@Test(.enabled(if: nativePath != nil), arguments: [nil as String?, "DemoOnly" as String?])
func nativeWriterCreatesAndReopensSevenZip(password: String?) async throws {
    let f = try Fixture()
    let source = try f.make("资料/文档🍎.txt", String(repeating: "native 7-Zip\n", count: 4096))
    let engine = try nativeEngine()
    let target = f.url("created.7z")
    let result = try await engine.create(request: .init(
        [source.deletingLastPathComponent()], to: target, format: .sevenZip,
        password: password, encryptFilenames: true))
    let entries = try await nativeEntries(engine, result.url, password: password)
    let entry = try #require(entries.first { $0.name == source.lastPathComponent })
    let extracted = try await engine.extract(request: .init(
        .init(result.url), to: f.root, ids: [entry.id], password: password))
    #expect(try Data(contentsOf: extracted.url.appendingPathComponent(entry.path)) == Data(contentsOf: source))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_RESOURCES"] == "1"))
func nativeReaderWriterCancelsAndReleasesFiles() async throws {
    let f = try Fixture()
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(nativePath)))
    let engine = LibArchiveEngine(protectedDecoder: helper, sevenZipWriter: helper)
    let input = try f.make("large.txt", String(repeating: "resource-check\n", count: 1_000_000))
    let archive = try await engine.create(request: .init([input], to: f.url("large.7z"), format: .sevenZip, password: "native-test")).url
    let entries = try await nativeEntries(engine, archive, password: "native-test")
    let chosen = try #require(entries.first)
    let request = ExtractionRequest(.init(archive), to: f.root, ids: [chosen.id], password: "native-test")
    let baseline = ResourceSample()
    for _ in 0..<30 {
        let task = Task {
            try await engine.extract(request: request) { progress in
                if progress.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == ["large.7z", "large.txt"])
    for _ in 0..<30 {
        let events = try await nativeEntries(engine, archive, password: "native-test")
        #expect(events.count == 1)
    }
    let children = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
    #expect(children.allSatisfy { !$0.hasPrefix(".lookzip-") })
    let final = ResourceSample()
    print("native cancellation descriptors", baseline.descriptors, final.descriptors)
    #expect(final.descriptors <= baseline.descriptors)
    var state: Int32 = 0
    let pid = waitpid(-1, &state, WNOHANG)
    #expect(pid == -1 && errno == ECHILD)
}

@Test(.enabled(if: nativeSamplesAvailable))
func nativeReaderMixedRARVolumes() async throws {
    let f = try Fixture()
    let root = URL(fileURLWithPath: try #require(nativeFixtures))
    let engine = try nativeEngine()
    for i in 1...8 {
        let stem = "rar5_multiarchive.part0\(i)"
        let ext = i == 1 ? ".rar" : (i.isMultiple(of: 2) ? ".RAR" : ".Rar")
        try FileManager.default.copyItem(at: root.appendingPathComponent(stem + ".rar"), to: f.url(stem + ext))
    }
    let first = f.url("rar5_multiarchive.part01.rar")
    let entries = try await nativeEntries(engine, first)
    try #require(entries.count == 2)
    let result = try await engine.extract(request: .init(.init(first), to: f.root))
    for item in entries {
        let size = try #require(item.size)
        #expect(try Data(contentsOf: result.url.appendingPathComponent(item.path)).count == size)
    }
    let second = f.url("rar5_multiarchive.part02.RAR")
    try FileManager.default.moveItem(at: second, to: f.url("held"))
    await #expect(throws: ArchiveIssue.missingVolume) { _ = try await nativeEntries(engine, first) }
    try FileManager.default.createSymbolicLink(at: second, withDestinationURL: f.url("held"))
    await #expect(throws: ArchiveIssue.unsafe) { _ = try await nativeEntries(engine, first) }
}

@Test(.enabled(if: nativeSamplesAvailable), arguments: [
    ("hidden.7z", 77), ("locked.7z", 77), ("rar5_solid_encrypted_filenames.rar", 225),
    ("ordinary.7z", 77),
])
func nativeReaderPayloadDamage(sample: String, offset: Int) async throws {
    let f = try Fixture()
    let root = URL(fileURLWithPath: try #require(nativeFixtures))
    let engine = try nativeEngine()
    let source = f.url(sample)
    var bytes = try Data(contentsOf: root.appendingPathComponent(sample))
    try #require(bytes.count > offset)
    bytes[offset] ^= 1
    try bytes.write(to: source)
    let key = sample.hasSuffix(".rar") ? "password" : "DemoOnly"
    let entries = try await nativeEntries(engine, source, password: key)
    let item = try #require(entries.first)
    let expected: ArchiveIssue = sample == "ordinary.7z" ? .damaged : .passwordOrDamaged
    await #expect(throws: expected) {
        _ = try await engine.extract(request: .init(.init(source), to: f.root, ids: [item.id], password: key))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == [sample])
}

@Test(.enabled(if: nativeSamplesAvailable))
func nativeReaderDescriptorLimit() async throws {
    let f = try Fixture()
    let root = URL(fileURLWithPath: try #require(nativeFixtures))
    let data = try Data(contentsOf: root.appendingPathComponent("ordinary.7z"))
    // Keep the complete 7z header on volume one. Only the helper inherits the low limit.
    let count = 32
    try #require(data.count >= 32 + count)
    for i in 0..<count {
        let start = i == 0 ? 0 : 32 + (data.count - 32) * i / count
        let end = 32 + (data.count - 32) * (i + 1) / count
        try data[start..<end].write(to: f.url(String(format: "many.7z.%03d", i + 1)))
    }
    let first = f.url("many.7z.001")
    let helper = URL(fileURLWithPath: try #require(nativePath))
    try FileManager.default.createSymbolicLink(at: f.url("tool"), withDestinationURL: helper)
    let script = try f.make("limited", """
        #!/bin/sh
        ulimit -n 24 || exit 1
        exec "${0%/*}/tool" "$@"
        """)
    try #require(chmod(script.path, 0o700) == 0)
    let limited = LibArchiveEngine(protectedDecoder: SevenZipProcessRunner(executable: script))
    await #expect(throws: ArchiveIssue.fileLimit) { _ = try await nativeEntries(limited, first) }
    #expect(try await nativeEntries(nativeEngine(), first).count == 1)
}
