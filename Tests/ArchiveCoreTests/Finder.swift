import AppKit
import Testing
@testable import ArchiveCore
@testable import LookZip

@Test func smartExtractionIsExclusive() async throws {
    let f = try Fixture()
    let original = try f.make("a.txt", "original")
    let junk = try f.make("__MACOSX/noise")
    let archive = try await f.engine.create(request: .init([original, junk.deletingLastPathComponent()],
        to: f.url("one.zip"), filter: false)).url
    let result = try await f.engine.extract(request: .init(.init(archive), to: f.root, strategy: .smart))
    #expect(result.url.lastPathComponent == "a 2.txt")
    #expect(try Data(contentsOf: result.url) == Data(contentsOf: original))
    await #expect(throws: ArchiveIssue.conflict) {
        _ = try await f.engine.extract(request: .init(.init(archive), to: f.root, strategy: .smart, skipExisting: true))
    }
    let hidden = try f.make(".env", "test")
    let multi = try await f.engine.create(request: .init([original, hidden], to: f.url("multi.zip"))).url
    let out = try await f.engine.extract(request: .init(.init(multi), to: f.root, strategy: .smart))
    #expect(try FileManager.default.contentsOfDirectory(atPath: out.url.path).sorted() == [".env","a.txt"])
    let doc = try f.make("input/Photos/a")
    let tree = try await f.engine.create(request: .init([doc.deletingLastPathComponent()], to: f.url("tree.zip"))).url
    let photos = try await f.engine.extract(request: .init(.init(tree), to: f.root, strategy: .smart))
    #expect(photos.url.lastPathComponent == "Photos")
    #expect(try Data(contentsOf: photos.url.appendingPathComponent("a")) == Data(contentsOf: doc))
    let empty = try await f.engine.create(request: .init([junk.deletingLastPathComponent()], to: f.url("junk.zip"), filter: false)).url
    await #expect(throws: ArchiveIssue.noExtractableItems) {
        _ = try await f.engine.extract(request: .init(.init(empty), to: f.root, strategy: .smart))
    }
}

@Test func finderSelectionMixed() throws {
    let f = try Fixture()
    let child = try f.make("dir/file.txt")
    let folder = child.deletingLastPathComponent()
    let items = [child,folder,f.url("data.7z.002"),f.url("data.7z.001"),f.url("sample.zip"), f.url("payload.zip.003")]
    let group = try FinderSelection(items, extracting: true)
    #expect(group.skipped == 2)
    #expect(group.files.map(\.lastPathComponent) == ["data.7z.001","sample.zip","payload.zip.001"])
    #expect(try FinderSelection(items, extracting: false, merge: true).files.count == 5)
    #expect(try FinderSelection(items, extracting: false).files.count == 6)
}

@MainActor @Test func finderServiceMultiSelection() async throws {
    let f = try Fixture()
    let files = try [f.make("one.txt"),f.make("two.txt")]
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    try #require(board.writeObjects(files as [NSURL]))
    #expect(FinderServiceProvider.selection(board).map(\.path) == files.map(\.path))
    let coordinator = BatchTaskCoordinator()
    await withCheckedContinuation { done in
        coordinator.submit(.eachZip, files) { done.resume() }
    }
    for name in ["one", "two"] {
        let entries = try await f.entries(f.url(name + ".zip"))
        #expect(entries.map(\.path) == [name + ".txt"])
    }
}
