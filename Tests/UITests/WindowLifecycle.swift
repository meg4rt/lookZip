import AppKit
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
