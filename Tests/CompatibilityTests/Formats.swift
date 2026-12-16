import ArchiveCore
import Foundation
import Testing

@Test(arguments: ["tar", "tar.gz", "tar.bz2", "tar.xz", "7zip", "zip"]) func supportedFormats(ext: String)
    async throws
{
    let f = try Fixture()
    try f.make("data.txt")
    let opt = ["tar": "-cf", "tar.gz": "-czf", "tar.bz2": "-cjf", "tar.xz": "-cJf"][ext]
    let file = "sample." + (ext == "7zip" ? "7z" : ext)
    try f.run("/usr/bin/tar", (opt == nil ? ["--format=" + ext] : []) + [opt ?? "-cf", file, "data.txt"])
    let entries = try await f.entries(f.url(file))
    #expect(entries.count == 1)
    let result = try await f.engine.extract(request: .init(.init(f.url(file)), to: f.root))
    #expect(try String(contentsOf: result.url.appendingPathComponent("data.txt"), encoding: .utf8) == "hello")
}
@Test(arguments: ["zipcrypto", "aes256"]) func encrypted(method: String) async throws {
    let f = try Fixture()
    try f.make("secret.txt", "hello, secret!")
    if method == "zipcrypto" {
        try f.run("/usr/bin/zip", ["-q", "-P", "demo", "locked.zip", "secret.txt"])
    } else {
        try f.run(
            "/usr/bin/tar",
            [
                "--format=zip", "--options=zip:encryption=aes256", "--passphrase", "demo", "-cf",
                "locked.zip", "secret.txt",
            ])
    }
    let source = ArchiveScanRequest(f.url("locked.zip"))
    for pw: String? in [nil, "incorrect"] {
        do {
            _ = try await f.engine.extract(request: .init(source, to: f.root, password: pw))
            Issue.record("Expected incorrect password")
        } catch { #expect(error as? ArchiveIssue == .password) }
    }
    let result = try await f.engine.extract(request: .init(source, to: f.root, password: "demo"))
    #expect(
        try String(contentsOf: result.url.appendingPathComponent("secret.txt"), encoding: .utf8)
            == "hello, secret!")
}
@Test func unsafeAndDuplicateNames() async throws {
    let f = try Fixture()
    try f.make("a.txt")
    try f.make("b.txt", "second")
    try f.run("/usr/bin/zip", ["-q", "x.zip", "a.txt", "b.txt"])
    let data = try Data(contentsOf: f.url("x.zip"))
    for replacement in ["../ab", "/file", "a.txt"] {
        var d = data
        while let range = d.range(of: Data("b.txt".utf8)) {
            d.replaceSubrange(range, with: Data(replacement.utf8))
        }
        try d.write(to: f.url("x.zip"))
        do {
            let result = try await f.engine.extract(request: .init(.init(f.url("x.zip")), to: f.root))
            #expect(replacement == "a.txt")
            #expect(result.renamed == 1)
            #expect(
                try String(contentsOf: result.url.appendingPathComponent("a 2.txt"), encoding: .utf8)
                    == "second")
        } catch {
            #expect(replacement != "a.txt")
            #expect(error as? ArchiveIssue == .unsafe)
        }
    }
}
