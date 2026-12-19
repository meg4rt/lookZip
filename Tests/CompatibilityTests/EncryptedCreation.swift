import Foundation
import Testing

@testable import ArchiveCore

@Test(arguments: ZIPEncryption.allCases, [true, false])
func writeProtectedZIP(method: ZIPEncryption, verify: Bool) async throws {
    let f = try Fixture()
    let password = "演示 🍎-" + UUID().uuidString
    let small = try f.make("资料/短.txt", "短")
    let large = try f.make("资料/🍎.txt", String(repeating: "Archive\n", count: 140000))
    try f.make("资料/空", "")
    let output = try await f.engine.create(request: .init(
        [f.url("资料")], to: f.url("locked.zip"), verify: verify,
        password: password, zipEncryption: method)).url
    let directory = try ZIPDirectory(output, .automatic)
    var names = Set<String>()
    while let record = try directory.next() {
        names.insert(record.entry.path)
        if record.entry.type == .file && record.entry.size != 0 {
            #expect(record.encryption == method)
            #expect(record.entry.isEncrypted)
        }
    }
    #expect(names == ["资料", "资料/短.txt", "资料/🍎.txt", "资料/空"])
    for key: String? in [nil, "wrong"] {
        do {
            _ = try await f.engine.extract(request: .init(.init(output), to: f.root, password: key))
            Issue.record("Encrypted output extracted without the correct password")
        } catch {
            #expect(error as? ArchiveIssue == .password || error as? ArchiveIssue == .damaged)
        }
        #expect(!FileManager.default.fileExists(atPath: f.url("locked").path))
    }
    let folder = try await f.engine.extract(request: .init(.init(output), to: f.root, password: password)).url
    for src in [small, large] {
        let expected = try Data(contentsOf: src)
        #expect(try Data(contentsOf: folder.appendingPathComponent("资料/" + src.lastPathComponent)) == expected)
    }
    #expect(try Data(contentsOf: folder.appendingPathComponent("资料/空")).isEmpty)
}

@Test func rejectEmptyEncryptionAndInvalidPasswords() async throws {
    let f = try Fixture()
    let input = try f.make("empty", "")
    let out = f.url("test.zip")
    for invalid in ["", "a\0b", "a\nb", "a\rb", String(repeating: "🌍", count: 128)] {
        await #expect(throws: ArchiveIssue.invalidPassphrase) {
            _ = try await f.engine.create(request: .init([input], to: out, password: invalid))
        }
    }
    await #expect(throws: ArchiveIssue.nothingToEncrypt) {
        _ = try await f.engine.create(request: .init([input], to: out, password: UUID().uuidString))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["empty"])
}

// Only public synthetic data is passed to command-line readers. No user input is used here.
@Test(arguments: ZIPEncryption.allCases)
func readLookZipWithOtherTools(method: ZIPEncryption) async throws {
    let f = try Fixture()
    let source = try f.make("sample.txt", String(repeating: "LookZip sample\n", count: 5000))
    let bytes = try Data(contentsOf: source)
    let output = try await f.engine.create(request: .init(
        [source], to: f.url("archive.zip"), password: "LookZip-test", zipEncryption: method)).url
    try f.run("/usr/bin/tar", ["--passphrase", "LookZip-test", "-xf", output.path, "-C",
                              try makeReadbackFolder(f, "tar").path])
    #expect(try Data(contentsOf: f.url("tar/sample.txt")) == bytes)
    if method == .zipCrypto {
        try f.run("/usr/bin/unzip", ["-qq", "-P", "LookZip-test", output.path, "-d", "unzip"])
        #expect(try Data(contentsOf: f.url("unzip/sample.txt")) == bytes)
    }
    if let helper = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: helper)
        proc.currentDirectoryURL = f.root
        proc.arguments = ["x", "-bd", "-bso0", "-oexternal", "--", output.path]
        let pipe = Pipe()
        proc.standardInput = pipe
        try pipe.fileHandleForWriting.write(contentsOf: Data("LookZip-test\n".utf8))
        try pipe.fileHandleForWriting.close()
        try proc.run()
        proc.waitUntilExit()
        try #require(proc.terminationStatus == 0)
        #expect(try Data(contentsOf: f.url("external/sample.txt")) == bytes)
    }
}

@Test(arguments: ["测试中文", "🍎", "Example-测试-🍎", "café", "cafe\u{301}"])
func systemTarReadsAESZIPWithUnicodePassword(_ key: String) async throws {
    let f = try Fixture()
    let source = try f.make("sample.txt", "Interoperability 测试")
    let archive = try await f.engine.create(request: .init(
        [source], to: f.url("archive.zip"), password: key, zipEncryption: .aes256)).url
    let directory = try ZIPDirectory(archive, .automatic)
    let record = try #require(try directory.next())
    try #require(record.entry.isEncrypted && record.encryption == .aes256)
    let output = try makeReadbackFolder(f, "system")
    // Foundation.Process can decompose Unicode arguments on macOS. Pass only
    // ASCII octal escapes through Process, then restore the exact fixture bytes.
    let octets = key.utf8.map { String(format: "\\0%03o", UInt32($0)) }.joined()
    let unpack = #"exec /usr/bin/tar --passphrase "$(printf '%b' "$1")" -xf "$2" -C "$3""#
    try f.run("/bin/sh", ["-c", unpack, "tar-test", octets, archive.path, output.path])
    #expect(try Data(contentsOf: output.appendingPathComponent("sample.txt")) == Data(contentsOf: source))
}

private func makeReadbackFolder(_ f: Fixture, _ name: String) throws -> URL {
    let dir = f.url(name)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

@Test(arguments: ZIPEncryption.allCases)
func cancelEncryptedZIP(method: ZIPEncryption) async throws {
    let f = try Fixture()
    let original = try f.make("existing.zip", "unchanged")
    let input = try f.make("source.txt", String(repeating: "a", count: 2 << 20))
    let task = Task {
        try await f.engine.create(request: .init(
            [input], to: original, password: UUID().uuidString, zipEncryption: method)) { progress in
            if progress.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        _ = try await task.value
        Issue.record("Cancelled ZIP was published")
    } catch is CancellationError {}
    #expect(try Data(contentsOf: original) == Data("unchanged".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).count == 2)
}
