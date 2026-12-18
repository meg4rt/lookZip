import AppKit
import ArchiveUI
import Testing

@testable import ArchiveCore
@testable import LookZip
@testable import LookZipPreview

@MainActor @Test func closeClearsLiveModel() async throws {
    let f = try Fixture()
    let model = Model(cleanAbandoned: false)
    for i in 1...2000 {
        try Data([1]).write(to: f.url(String(format: "photos.part%04d.rar", i)))
    }
    // A synthetic encrypted main header leaves the folder enumeration in charge.
    let first = f.url("photos.part0001.rar")
    try Data([82, 97, 114, 33, 26, 7, 1, 0, 0, 0, 0, 0, 1, 4]).write(to: first)
    model.summary.snapshot = try ArchiveSnapshot.archive(first)
    try #require(model.summary.snapshot?.isMultipart == true)
    model.source = first
    model.query = "prior"
    model.parent = "previous"
    model.status = "old"
    model.errorText = "failed"
    model.close()
    #expect(model.source == nil && model.summary.snapshot == nil)
    #expect(model.parent.isEmpty && model.query.isEmpty)
    #expect(model.errorText.isEmpty && model.status.isEmpty)
    #expect(model.progress == nil && !model.running && !model.loading)
}

@MainActor @Test func windowAndPreviewRelease() async throws {
    let f = try Fixture()
    let input = try f.make("folder/file.txt")
    let url = try await f.engine.create(request: .init([input], to: f.url("test.zip"))).url
    for i in 0..<12 {
        weak var window: Model?
        weak var controller: PreviewViewController?
        do {
            let model = Model(cleanAbandoned: false)
            window = model
            model.open(url)
            let preview = PreviewViewController()
            controller = preview
            preview.preparePreviewOfFile(at: url) { _ in }
            if i % 2 == 0 { try await Task.sleep(for: .milliseconds(20)) }
            model.close()
            preview.viewDidDisappear()
        }
        for _ in 0..<100 where window != nil || controller != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window == nil)
        #expect(controller == nil)
    }
}

@MainActor @Test func failedScanDiscardsPartialIndex() async throws {
    let f = try Fixture()
    let folder = f.url("many")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for i in 0..<210 { try Data().write(to: folder.appendingPathComponent("item-\(i)")) }
    let valid = try await f.engine.create(request: .init([folder], to: f.url("valid.zip"))).url
    var data = try Data(contentsOf: valid)
    // One 200-entry batch reaches the model before the last directory record fails.
    let last = try #require(data.range(of: Data([0x50, 0x4b, 1, 2]), options: .backwards))
    data[last.lowerBound] = 0
    let damaged = f.url("damaged.zip")
    try data.write(to: damaged)
    let model = Model(cleanAbandoned: false)
    defer { model.close() }
    func waitForScan() async throws {
        for _ in 0..<500 where model.loading || model.paging {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.loading && !model.paging)
    }
    model.open(damaged)
    try await waitForScan()
    #expect(model.errorText == ArchiveIssue.damaged.localizedDescription)
    #expect(model.index == nil)
    model.query = "item"
    model.refresh()
    #expect(!model.paging)
    model.open(valid)
    try await waitForScan()
    #expect(model.errorText.isEmpty && model.summary.files == 210)
    #expect(model.index != nil)
}

@MainActor @Test func hiddenPreviewDropsRowsAndCanBeReused() async throws {
    let f = try Fixture()
    let src = try f.make("item.txt")
    let url = try await f.engine.create(request: .init([src], to: f.url("one.zip"))).url
    let preview = PreviewViewController()
    #expect(!preview.isViewLoaded)
    for _ in 0..<3 {
        var callbacks = 0
        preview.preparePreviewOfFile(at: url) { _ in callbacks += 1 }
        try #require(preview.isViewLoaded)
        let outlines = preview.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? NSOutlineView }
        let table = try #require(outlines.first)
        for _ in 0..<200 where callbacks == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(table.numberOfRows == 1)
        preview.viewDidDisappear()
        await Task.yield()
        #expect(callbacks == 1)
        #expect(table.numberOfRows == 0)
    }
}

@MainActor @Test func sidebarLoadsPagesAndReleasesCollapsedBranches() async throws {
    let model = Model(cleanAbandoned: false)
    defer { model.close() }
    let index = ArchiveIndex(threshold: 3)
    let entries = (1...205).map { ArchiveEntry.directory("root/item\($0)", id: UInt64($0)) }
    try await index.insert(entries)
    let page = try await index.directoryPage(parent: "")
    let sidebar = model.sidebar
    let table = try #require(sidebar.documentView as? NSOutlineView)
    func waitRows(_ count: Int) async throws {
        for _ in 0..<300 where table.numberOfRows != count { try await Task.sleep(for: .milliseconds(10)) }
        try #require(table.numberOfRows == count)
    }
    sidebar.setSidebar(index: index, page: page, showJunk: false)
    try await waitRows(202)
    let root = try #require(table.item(atRow: 0))
    let more = try #require(table.item(atRow: 201))
    #expect(!sidebar.outlineView(table, shouldSelectItem: more))
    try await waitRows(206)
    table.collapseItem(root)
    try await waitRows(1)
    table.expandItem(root)
    try await waitRows(202)
    table.collapseItem(root)
    table.expandItem(root)
    model.close()
    try await Task.sleep(for: .milliseconds(100))
    #expect(table.numberOfRows == 0)
}

@MainActor @Test func previewPagesLargeDirectoryAndKeepsLaterEntries() throws {
    let list = ListingView(.preview)
    let table = try #require(list.documentView as? NSOutlineView)
    func entry(_ n: Int) -> ArchiveEntry {
        let path = "docs/item-\(n).txt"
        return .init(id: UInt64(n + 1), path: path, rawPath: Data(path.utf8), type: .file,
                     size: 0, compressedSize: 0, modifiedDate: nil, isEncrypted: false)
    }
    list.append((0..<1_000).map(entry))
    let root = try #require(table.item(atRow: 0))
    #expect(table.numberOfRows == 202)
    for page in 1...4 {
        let more = try #require(table.item(atRow: page * 200 + 1))
        #expect(!list.outlineView(table, shouldSelectItem: more))
    }
    #expect(table.numberOfRows == 1_001)
    let last = try #require(table.item(atRow: 1_000))
    let cell = list.outlineView(table, viewFor: table.outlineTableColumn, item: last) as? NSTableCellView
    #expect(cell?.textField?.stringValue == "item-999.txt")
    table.collapseItem(root)
    table.expandItem(root)
    #expect(table.numberOfRows == 202)
    list.reset()
    #expect(table.numberOfRows == 0)
}
