@testable import ArchiveCore
import Foundation
import Testing

@Test(arguments: [false, true])
func changedInputIsNeverPublished(atVerification: Bool) async throws {
    let f = try Fixture()
    let url = f.url("live.bin")
    let data = Data(repeating: 65, count: 4 << 20)
    try data.write(to: url)
    let output = f.url("backup.zip")
    do {
        _ = try await f.engine.create(request: .init([url], to: output)) { p in
            guard atVerification ? p.name != "live.bin" : p.bytes == (1 << 20) else { return }
            do {
                let new = Data(repeating: 66, count: data.count)
                if atVerification {
                    try new.write(to: url, options: .atomic)
                } else {
                    let handle = try FileHandle(forWritingTo: url)
                    try handle.write(contentsOf: new)
                    try handle.close()
                }
            } catch { Issue.record(error) }
        }
        Issue.record("Committed changed input")
    } catch { #expect(error as? ArchiveIssue == .changed) }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["live.bin"])
}

@Test func replacedArchiveInvalidatesSelection() async throws {
    let f = try Fixture()
    let a = try f.make("report.txt")
    let b = try f.make("photos.jpg")
    let url = try await f.engine.create(request: .init([a], to: f.url("a.zip"))).url
    let new = try await f.engine.create(request: .init([b], to: f.url("b.zip"))).url
    var stamp: ArchiveSnapshot?
    var selected: UInt64?
    for try await event in f.engine.scan(request: .init(url)) {
        switch event {
        case .batch(let items): selected = items.first?.id
        case .finished(let result): stamp = result.snapshot
        }
    }
    let snapshot = try #require(stamp)
    let source = ArchiveScanRequest(url, snapshot: snapshot)
    let id = try #require(selected)
    try Data(contentsOf: new).write(to: url, options: .atomic)
    do {
        _ = try await f.engine.extract(request: .init(source, to: f.root, ids: [id]))
        Issue.record("Extracted stale selection")
    } catch { #expect(error as? ArchiveIssue == .changed) }
    #expect(!FileManager.default.fileExists(atPath: f.url("a").path))
}

@Test(arguments: [0, 1, 100])
func canonicalDirectoryKeys(threshold: Int) async throws {
    let index = ArchiveIndex(threshold: threshold)
    let paths = ["é/one", "e\u{301}/two"]
    for (i, path) in paths.enumerated() {
        let e = ArchiveEntry(id: UInt64(i+1), path: path, rawPath: Data(path.utf8), type: .file,
            size: 1, compressedSize: nil, modifiedDate: nil, isEncrypted: false)
        try await index.insert([e])
    }
    #expect(try await index.directories().count == 1)
    for parent in ["é", "e\u{301}"] {
        let rows = try await index.rows(parent: parent)
        #expect(rows.map(\.rawPath) == paths.map { Data($0.utf8) })
    }
}

@Test func diskManifestDetectsReplacement() throws {
    let f = try Fixture()
    let manifest = InputManifest(threshold: 1)
    let a = try f.make("第一项")
    let b = try f.make("第二项")
    for file in [a,b] {
        try manifest.record(file, as: file.lastPathComponent, stamp: ArchiveSnapshot.read(file))
    }
    _ = try manifest.validate(a, as: a.lastPathComponent)
    try manifest.validateAll()
    try Data("other".utf8).write(to: b, options: .atomic)
    #expect(throws: ArchiveIssue.changed) { try manifest.validateAll() }
}

@Test(arguments: [0, 1, 2])
func manifestCanonicalKeysAcrossSpill(threshold: Int) throws {
    let f = try Fixture()
    let manifest = InputManifest(threshold: threshold)
    let files = try [f.make("cafe\u{301}.txt"), f.make("re\u{301}sume\u{301}.txt")]
    for file in files {
        try manifest.record(file, as: file.lastPathComponent, stamp: ArchiveSnapshot.read(file))
    }
    for file in files {
        for key in [file.lastPathComponent, file.lastPathComponent.precomposedStringWithCanonicalMapping] {
            let stamp = try manifest.validate(file, as: key)
            #expect(stamp == (try ArchiveSnapshot.read(file)))
        }
    }
    try manifest.validateAll()
}

@Test func zipDecomposedNameAfterSpill() async throws {
    let f = try Fixture()
    let first = try f.make("cafe\u{301}.txt", "original")
    let folder = f.url("many")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for i in 0..<4095 { try Data().write(to: folder.appendingPathComponent("item-\(i)")) }
    let archive = try await f.engine.create(request: .init([first, folder], to: f.url("all.zip"))).url
    let entries = try await f.entries(archive)
    #expect(entries.count == 4097)
    let item = try #require(entries.first { $0.path == "café.txt" })
    let output = try await f.engine.extract(request: .init(.init(archive), to: f.root, ids: [item.id])).url
    #expect(try Data(contentsOf: output.appendingPathComponent(item.path)) == Data("original".utf8))
}
