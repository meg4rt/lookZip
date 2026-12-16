import AppKit
import Testing

@testable import LookZip

@MainActor @Test func droppedArchiveOpensAfterCallback() async throws {
    let f = try Fixture()
    let file = try f.make("source.txt")
    let archive = try await f.engine.create(request: .init([file], to: f.url("sample.zip"))).url
    let model = Model(cleanAbandoned: false)
    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 800, height: 500),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.contentView = model.windowAnchor
    defer { model.close(); window.contentView = nil }

    model.drop = true
    #expect(model.receive([archive]))
    #expect(!model.drop && model.source == nil && window.attachedSheet == nil)
    #expect(!model.receive([file]))
    for _ in 0..<200 where model.source == nil || model.loading {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(model.source == archive && !model.loading && model.errorText.isEmpty)
    #expect(window.attachedSheet == nil)
}

@MainActor @Test func droppedInputsCancelledBeforePresentation() async throws {
    let f = try Fixture()
    let file = try f.make("folder/file.txt")
    let folder = file.deletingLastPathComponent()
    let model = Model(cleanAbandoned: false)
    #expect(!model.receive([file]))
    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 800, height: 500),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.contentView = model.windowAnchor
    defer { model.close(); window.contentView = nil }

    #expect(!model.receive([]))
    model.running = true
    #expect(!model.receive([file]))
    model.running = false
    for items in [[file], [folder], [file, folder]] {
        model.drop = true
        #expect(model.receive(items))
        #expect(!model.drop && window.attachedSheet == nil)
        #expect(!model.receive(items))
        model.close()
        try await Task.sleep(for: .milliseconds(20))
        #expect(window.attachedSheet == nil && !model.running && model.source == nil)
    }
}
