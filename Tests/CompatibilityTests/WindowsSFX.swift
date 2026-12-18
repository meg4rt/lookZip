import Foundation
import Testing
@testable import ArchiveCore
@testable import SevenZipSupport

private let nativeSFX = ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"]
@Test(.enabled(if: nativeSFX != nil), arguments: 0..<3)
func windowsSFX(mode: Int) async throws {
    let f = try Fixture()
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let module = root.appendingPathComponent("LookZip/Resources/7z.sfx")
    let helper = SevenZipProcessRunner(executable: URL(fileURLWithPath: try #require(nativeSFX)), moduleURL: module)
    let engine = LibArchiveEngine(sevenZipWriter: helper)
    let original = try f.make("示例.txt", "Example 🍎")
    let password = mode == 0 ? nil : "Example-测试"
    let result = try await engine.create(request: .init([original], to: f.url("sample.exe"), format: .sevenZip,
        password: password, encryptFilenames: mode == 2, windowsSFX: true))
    let prefix = try Data(contentsOf: module)
    let bytes = try Data(contentsOf: result.url)
    #expect(bytes.starts(with: prefix))
    #expect(bytes.dropFirst(prefix.count).starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]))
    if let cli = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"] {
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: cli)
        reader.currentDirectoryURL = f.root
        reader.arguments = ["x", "-bso0", "-oexternal", "--", result.url.path]
        let input = Pipe()
        reader.standardInput = input
        if let password { try input.fileHandleForWriting.write(contentsOf: Data((password+"\n").utf8)) }
        try input.fileHandleForWriting.close()
        try reader.run()
        reader.waitUntilExit()
        try #require(reader.terminationStatus == 0)
        #expect(try Data(contentsOf: f.url("external/示例.txt")) == Data(contentsOf: original))
    }
    await #expect(throws: ArchiveIssue.unsupported) {
        _ = try await engine.create(request: .init([original], to: f.url("invalid.exe"), format: .sevenZip,
            volumeSize: 65536, windowsSFX: true))
    }
}
