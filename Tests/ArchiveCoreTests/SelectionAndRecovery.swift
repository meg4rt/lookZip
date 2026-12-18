@testable import ArchiveCore
import Foundation
import Testing

@Test(arguments: ["zip", "7zip"])
func folderSelectionExcludesSameNameFiles(format: String) async throws {
    let f = try Fixture()
    try f.make("tree/docs/nested/child.txt", "child")
    try f.make("tree/docs-other/file.txt")
    try f.make("first/docs", "first")
    try f.make("second/docs", "second")
    let archive = f.url(format == "zip" ? "mixed.zip" : "mixed.7z")
    try f.run("/usr/bin/tar", ["-cf", archive.path, "--format", format,
        "-C", f.url("tree").path, "docs", "docs-other",
        "-C", f.url("first").path, "docs", "-C", f.url("second").path, "docs"])
    let entries = try await f.entries(archive)
    let folder = try #require(entries.first { $0.folder && $0.path == "docs" })
    let duplicates = entries.filter { !$0.folder && $0.path == "docs" }
    try #require(duplicates.count == 2)
    let source = ArchiveScanRequest(archive)
    for ids: Set<UInt64>? in [[folder.id], [], nil] {
        let selection = ExtractionRequest(source, to: f.root, ids: ids, folders: ["docs"])
        let result = try await f.engine.extract(request: selection)
        #expect(result.renamed == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: result.url.path) == ["docs"])
        #expect(try Data(contentsOf: result.url.appendingPathComponent("docs/nested/child.txt")) == Data("child".utf8))
    }
    let combined = try await f.engine.extract(request: .init(
        source, to: f.root, ids: [folder.id, duplicates[0].id], folders: ["docs"]))
    #expect(combined.renamed == 1)
    #expect(try Data(contentsOf: combined.url.appendingPathComponent("docs 2")) == Data("first".utf8))
    let single = try await f.engine.extract(request: .init(source, to: f.root, ids: [duplicates[1].id]))
    #expect(try Data(contentsOf: single.url.appendingPathComponent("docs")) == Data("second".utf8))
}

@Test func registrationFailureRemovesOnlyNewStage() throws {
    let f = try Fixture()
    let blocked = try f.make("blocked", "preserve")
    let existing = try f.make(".lookzip-existing/keep.txt")
    for _ in 0..<20 {
        #expect(throws: ArchiveIssue.output) { _ = try Workspace(f.root, records: blocked) }
    }
    #expect(throws: ArchiveIssue.output) { _ = try Workspace(f.root, records: nil) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == [".lookzip-existing", "blocked"])
    #expect(try Data(contentsOf: blocked) == Data("preserve".utf8))
    #expect(try Data(contentsOf: existing) == Data("hello".utf8))
}

@Test func recoveryKeepsLiveTasksAndUnverifiedFolders() throws {
    let f = try Fixture()
    let fm = FileManager.default
    let records = f.url("records")
    let live = try Workspace(f.root, records: records)
    let liveFolder = live.folder
    let abandoned = UUID().uuidString
    let invalid = UUID().uuidString
    let unregistered = UUID().uuidString
    for id in [abandoned, invalid, unregistered] {
        let folder = f.url(".lookzip-" + id)
        try f.make(".lookzip-\(id)/owner", id == invalid ? "unrelated" : id)
        if id != unregistered { try f.make("records/" + id, folder.path) }
    }
    defer { withExtendedLifetime(live) {} }
    LibArchiveEngine.cleanAbandonedTasks(in: records)
    #expect(fm.fileExists(atPath: liveFolder.path))
    #expect(try fm.contentsOfDirectory(atPath: records.path).count == 2)
    #expect(!fm.fileExists(atPath: f.url(".lookzip-" + abandoned).path))
    #expect(!fm.fileExists(atPath: f.url("records/" + abandoned).path))
    #expect(fm.fileExists(atPath: f.url(".lookzip-" + invalid).path))
    #expect(fm.fileExists(atPath: f.url(".lookzip-" + unregistered).path))
}
