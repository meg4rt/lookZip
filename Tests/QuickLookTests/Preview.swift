import AppKit
import ArchiveCore
import Foundation
import Testing
@testable import LookZipPreview

private let rarFixtures = ProcessInfo.processInfo.environment["LOOKZIP_RAR_FIXTURES"]

@MainActor @Test(.enabled(if: rarFixtures != nil))
func solidRARPreviewShowsOpenInLookZip() async throws {
    let root = URL(fileURLWithPath: try #require(rarFixtures))
    let controller = PreviewViewController()
    defer { controller.viewDidDisappear() }
    var ready = false
    controller.preparePreviewOfFile(at: root.appendingPathComponent("rar4_solid_encrypted.rar")) { error in
        #expect(error == nil)
        ready = true
    }
    for _ in 0..<400 where !ready { try await Task.sleep(for: .milliseconds(10)) }
    try #require(ready)
    let labels = controller.view.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
    #expect(labels.contains { $0.contains("LookZip") && $0.contains("RAR") })
    #expect(!labels.contains(ArchiveIssue.damaged.localizedDescription))
}

@Test func previewAndIndex() async throws {
    let f = try Fixture()
    for i in 0..<760 { try f.make("docs/item-\(i)") }
    let zip = try await f.engine.create(request: .init([f.url("docs")], to: f.url("docs.zip"))).url
    let before = try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted()
    let index = ArchiveIndex(threshold: 10)
    var counts = [Int]()
    for try await event in f.engine.scan(request: .init(zip, preview: true, limit: 710)) {
        switch event {
        case .batch(let batch):
            counts.append(batch.count)
            try await index.insert(batch)
        case .finished(let summary):
            #expect(summary.partial)
            #expect(summary.files + summary.folders == 710)
        }
    }
    #expect(counts == [200, 500, 10])
    #expect(await index.onDisk)
    #expect(try await index.rows(parent: "docs").count == 709)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).sorted() == before)
    for try await event in f.engine.scan(request: .init(zip, preview: true, seconds: 0)) {
        if case .finished(let s) = event {
            #expect(s.partial)
            #expect(s.files == 0)
        }
    }
}

@Test(arguments: ["tar", "tar.gz", "7zip"])
func boundedNonZIPPreview(format: String) async throws {
    let f = try Fixture()
    try f.make("item.txt", "contents")
    let url = f.url("sample." + format)
    let options = format == "7zip" ? ["--format=7zip","-cf"] : [format == "tar" ? "-cf" : "-czf"]
    try f.run("/usr/bin/tar", options + [url.lastPathComponent, "item.txt"])
    for seconds in [0.000000001, 3.0] {
        var names = [String]()
        var summary: ArchiveSummary?
        for try await event in f.engine.scan(request: .init(url, preview: true, seconds: seconds)) {
            switch event {
            case .batch(let entries): names += entries.map(\.name)
            case .finished(let value): summary = value
            }
        }
        #expect(summary?.partial == (seconds < 1))
        #expect(names == (seconds < 1 ? [] : ["item.txt"]))
    }
}
