import AppKit
import Testing

@testable import ArchiveCore
@testable import LookZip

@MainActor @Test func creationAccessoryLayout() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "sample.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    let accessory = try #require(panel.accessoryView)

    func check(_ state: String, _ controls: [NSControl]) throws {
        panel.contentView?.layoutSubtreeIfNeeded()
        accessory.layoutSubtreeIfNeeded()
        var previous: NSRect?
        for control in controls {
            try #require(control.isDescendant(of: accessory), "\(state) missing \(control)")
            #expect(!control.isHiddenOrHasHiddenAncestor)
            let rect = control.convert(control.bounds, to: accessory)
            #expect(rect.height >= 14)
            #expect(rect.width > 30)
            #expect(rect.minX >= 16)
            #expect(rect.maxX <= accessory.bounds.width - 16)
            #expect(rect.minY >= 8 && rect.maxY <= accessory.bounds.height - 8,
                    "\(state) control \(rect) in \(accessory.bounds)")
            if let previous { #expect(!previous.intersects(rect)) }
            previous = rect
        }
    }

    // Send the bound action synchronously without spinning a nested click animation.
    func toggle(_ button: NSButton) throws {
        button.state = button.state == .on ? .off : .on
        try #require(button.sendAction(button.action, to: button.target))
    }

    let common: [NSControl] = [options.format, options.level, options.filter, options.verify, options.encrypt]
    try check("zip", common)
    let zipHeight = accessory.frame.height
    let target = URL(fileURLWithPath: "/tmp/sample.zip")
    let fields: [NSControl] = [options.password, options.confirmation]
    try toggle(options.encrypt)
    try check("aes", common + [options.zipMethod] + fields + [options.notice])
    #expect(!options.encryptNames.isDescendant(of: accessory))
    #expect(throws: ArchiveIssue.invalidPassphrase) { try options.panel(panel, validate: target) }
    options.password.stringValue = "example"
    options.confirmation.stringValue = "example"
    try options.panel(panel, validate: target)
    let aes = options.request([], target: target)
    #expect(aes.password == "example" && aes.zipEncryption == .aes256 && !aes.encryptFilenames)
    options.zipMethod.selectItem(at: 1)
    options.update()
    try check("legacy", common + [options.zipMethod] + fields + [options.notice])
    #expect(options.notice.stringValue.contains("ZipCrypto"))
    #expect(options.request([], target: target).zipEncryption == .zipCrypto)
    try toggle(options.encrypt)
    #expect(options.zipMethod.indexOfSelectedItem == 0)
    #expect(options.request([], target: target).password == nil)
    options.format.selectItem(at: 1)
    options.update()
    let seven = common
    try check("seven", seven)
    let sevenHeight = accessory.frame.height
    #expect(sevenHeight > zipHeight)
    #expect(options.encrypt.isEnabled)
    #expect(!options.password.isDescendant(of: accessory))
    try toggle(options.encrypt)
    #expect(options.encrypt.state == .on)
    try check("encrypted", seven + [options.encryptNames] + fields)
    #expect(options.request([], target: target).encryptFilenames)
    #expect(!options.zipMethod.isDescendant(of: accessory))
    try toggle(options.encryptNames)
    try check("visible", seven + [options.encryptNames] + fields + [options.notice])
    #expect(!options.request([], target: target).encryptFilenames)
    #expect(accessory.frame.height > sevenHeight)
    options.password.stringValue = "test"
    options.confirmation.stringValue = "test"
    try toggle(options.encrypt)
    #expect(options.password.stringValue.isEmpty && options.confirmation.stringValue.isEmpty)
    try check("unchecked", seven)
    #expect(accessory.frame.height == sevenHeight)
    #expect(!options.confirmation.isDescendant(of: accessory))
    options.format.selectItem(at: 0)
    options.update()
    try check("zip-again", common)
    #expect(accessory.frame.height == zipHeight)
}

@MainActor @Test func zipPasswordCompatibilityHintPreservesInput() throws {
    let panel = NSSavePanel()
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    let target = URL(fileURLWithPath: "/tmp/sample.zip")
    options.encrypt.state = .on
    options.update()
    let base = options.notice.stringValue
    func edit(_ value: String, extension suffix: String = "zip") throws {
        let destination = target.deletingPathExtension().appendingPathExtension(suffix)
        options.password.stringValue = value
        options.confirmation.stringValue = value
        NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: options.password)
        try options.panel(panel, validate: destination)
        #expect(options.request([], target: destination).password?.utf8.elementsEqual(value.utf8) == true)
    }
    for key in ["中文", "🍎", "cafe\u{301}"] {
        try edit(key)
        #expect(options.notice.stringValue.hasPrefix(base))
        #expect(options.notice.stringValue != base)
        #expect(!options.notice.stringValue.contains(key))
        #expect(options.notice.frame.minY >= 8)
        try edit("Test-ASCII-123!")
        #expect(options.notice.stringValue == base)
    }
    try edit("中文🍎")
    options.format.selectItem(at: 1)
    options.update()
    options.encryptNames.state = .off
    options.update()
    try edit("中文🍎", extension: "7z")
    #expect(options.notice.stringValue == base)
}

@MainActor @Test func creationAccessoryLayoutWithoutHelper() throws {
    let panel = NSSavePanel()
    let options = CreationOptions(panel: panel, enableSevenZip: false)
    defer { options.detach() }
    #expect(!options.format.itemTitles.contains("7z"))
    #expect(options.format.itemTitles.contains("TAR"))
    options.encrypt.state = .on
    options.update()
    let view = try #require(panel.accessoryView)
    #expect(options.zipMethod.isDescendant(of: view))
    #expect(options.password.isDescendant(of: view))
    #expect(!options.encryptNames.isDescendant(of: view))
}

@MainActor @Test func creationAccessoryLayoutCleanup() throws {
    let panel = NSSavePanel()
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    options.encrypt.state = .on
    options.update()
    options.password.stringValue = "sample"
    options.confirmation.stringValue = "sample"
    options.detach()
    #expect(panel.accessoryView == nil)
    #expect(panel.delegate == nil)
    #expect(options.password.stringValue.isEmpty && options.confirmation.stringValue.isEmpty)
    options.detach()
}

@MainActor @Test func creationAccessoryLayoutVolumes() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "test.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    let target = URL(fileURLWithPath: "/tmp/test.zip")
    let accessory = try #require(panel.accessoryView)
    #expect(options.request([], target: target).volumeSize == nil)
    options.splitMode.selectedSegment = 1
    options.volume.selectItem(at: 2)
    options.update()
    #expect(options.request([], target: target).volumeSize == 1_000_000_000)
    options.volume.selectItem(at: 5)
    options.update()
    options.volumeUnit.selectItem(at: 0)
    for bad in ["", "0", "-1", "65", "1.5", "9223372036854775807"] {
        options.customVolume.stringValue = bad
        #expect(throws: ArchiveIssue.invalidVolumeSize) { try options.panel(panel, validate: target) }
    }
    options.volumeUnit.selectItem(at: 2)
    options.customVolume.stringValue = "5"
    #expect(throws: ArchiveIssue.invalidVolumeSize) { try options.panel(panel, validate: target) }
    options.customVolume.stringValue = "4"
    try options.panel(panel, validate: target)
    options.volumeUnit.selectItem(at: 0)
    options.customVolume.stringValue = "128"
    try options.panel(panel, validate: target)
    #expect(options.request([], target: target).volumeSize == 128000)
    options.format.selectItem(at: 1)
    options.update()
    options.splitMode.selectedSegment = 1
    options.encrypt.state = .on
    options.update()
    accessory.layoutSubtreeIfNeeded()
    for c in [options.volume, options.customVolume, options.volumeUnit, options.password] as [NSControl] {
        let rect = c.convert(c.bounds, to: accessory)
        #expect(rect.minX >= 16 && rect.maxX <= accessory.bounds.width - 16)
        #expect(rect.width >= 30 && rect.height > 10)
    }
    #expect(options.request([], target: target).volumeSize == 128000)
    options.splitMode.selectedSegment = 0
    options.update()
    #expect(!options.customVolume.isDescendant(of: accessory))
    #expect(options.request([], target: target).volumeSize == nil)
}

@MainActor @Test func creationAdditionalFormats() throws {
    let f = try Fixture()
    let file = try f.make("doc.txt")
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "doc.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true, inputs: [file])
    defer { options.detach() }
    for item in CreationFormat.allCases {
        options.format.selectItem(withTitle: item.label)
        options.update()
        #expect(options.level.isEnabled == (item != .tar))
        #expect(options.volume.isEnabled == item.supportsEncryption)
        #expect(panel.nameFieldStringValue.hasSuffix("." + item.rawValue))
        try options.panel(panel, validate: f.url(panel.nameFieldStringValue))
    }
}

@MainActor @Test func creationWindowsSFX() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "sample.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    options.format.selectItem(at: 1)
    options.update()
    options.splitMode.selectedSegment = 1
    options.update()
    options.sfx.state = .on
    try #require(options.sfx.sendAction(options.sfx.action, to: options.sfx.target))
    #expect(panel.nameFieldStringValue == "sample.exe")
    let request = options.request([], target: URL(fileURLWithPath: "/tmp/sample.exe"))
    #expect(request.windowsSFX && request.volumeSize == nil)
    options.format.selectItem(at: 0)
    options.update()
    #expect(panel.nameFieldStringValue == "sample.zip")
    #expect(options.sfx.state == .off)
}

@MainActor @Test func smartModeVisibleWithoutSelectingASize() throws {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "bundle.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true)
    defer { options.detach() }
    let view = try #require(panel.accessoryView)
    let control = options.splitMode
    let target = URL(fileURLWithPath: "/tmp/bundle.zip")
    #expect(control.isDescendant(of: view))
    #expect(control.isEnabled(forSegment: 2))
    #expect(control.label(forSegment: 2) == tr("智能分卷", "Smart ZIP"))
    #expect(!options.volume.isDescendant(of: view))
    for segment in [2, 1, 0] {
        control.selectedSegment = segment
        try #require(control.sendAction(control.action, to: control.target))
        let request = options.request([], target: target)
        #expect(request.smartVolumes == (segment == 2))
        #expect(request.volumeSize == (segment == 0 ? nil : 100_000_000))
        #expect(options.volume.isDescendant(of: view) == (segment != 0))
        view.layoutSubtreeIfNeeded()
        let bounds = control.convert(control.bounds, to: view)
        #expect(bounds.width > 100 && bounds.maxX <= view.bounds.width - 16)
    }
    control.selectedSegment = 2
    options.format.selectItem(at: 1)
    options.update()
    #expect(!control.isEnabled(forSegment: 2))
    #expect(options.request([], target: target).volumeSize == nil)
    #expect(!options.request([], target: target).smartVolumes)
}

@MainActor @Test func separateCreationFromMainPanel() async throws {
    let f = try Fixture()
    let a = try f.make("first/notes.txt", "one")
    let b = try f.make("second/notes.txt", "two")
    let inputs = [a,b]
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Archive.zip"
    let options = CreationOptions(panel: panel, enableSevenZip: true, inputs: inputs)
    defer { options.detach() }
    let view = try #require(panel.accessoryView)
    #expect(options.separate.isDescendant(of: view))
    let target = f.url("Archive.zip")
    #expect(options.separatePlan(inputs, target: target) == nil)
    options.separate.state = .on
    try #require(options.separate.sendAction(options.separate.action, to: options.separate.target))
    #expect(options.original.isDescendant(of: view))
    let local = try await #require(options.separatePlan(inputs, target: target)).requests()
    #expect(local.map { $0.destination.path } == [f.url("first/notes.zip").path, f.url("second/notes.zip").path])
    options.original.state = .off
    let requests = try await #require(options.separatePlan(inputs, target: target)).requests()
    options.detach()
    let outputs = await BatchTaskCoordinator().compress(requests)
    #expect(outputs.map(\.lastPathComponent) == ["notes.zip", "notes 2.zip"])
    for (i,url) in outputs.enumerated() {
        let extracted = try await f.engine.extract(request: .init(.init(url), to: f.root))
        #expect(try Data(contentsOf: extracted.url.appendingPathComponent("notes.txt")) == Data(contentsOf: inputs[i]))
    }
    #expect(!FileManager.default.fileExists(atPath: target.path))
}

@MainActor @Test func separateFolderContentsFromSavePanel() async throws {
    let f = try Fixture()
    let file = try f.make("inputs/readme.txt", "top-level")
    let folder = file.deletingLastPathComponent()
    try f.make("inputs/Photos.2026/one.txt", "nested")
    try f.make("inputs/.DS_Store")
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "inputs.zip"
    // Use a directory URL without a trailing slash, as returned by some file providers.
    let inputs = [URL(fileURLWithPath: folder.path, isDirectory: false)]
    let controls = CreationOptions(panel: panel, enableSevenZip: true, inputs: inputs)
    defer { controls.detach() }
    let target = f.url("inputs.zip")
    let view = try #require(panel.accessoryView)
    #expect(controls.separate.isDescendant(of: view))
    #expect(controls.separate.isEnabled)
    #expect(controls.separatePlan(inputs, target: target) == nil)
    controls.separate.state = .on
    try #require(controls.separate.sendAction(controls.separate.action, to: controls.separate.target))
    let plan = try #require(controls.separatePlan(inputs, target: target))
    controls.original.state = .on
    let local = try await #require(controls.separatePlan(inputs, target: target)).requests()
    #expect(local.map { $0.destination.path } == [f.url("inputs/Photos.2026.zip").path, f.url("inputs/readme.zip").path])
    controls.detach()
    let requests = try await plan.requests()
    let localOutputs = await BatchTaskCoordinator().compress(local)
    #expect(localOutputs.map(\.path) == local.map { $0.destination.path })
    #expect(requests.map { $0.destination.lastPathComponent } == ["Photos.2026.zip", "readme.zip"])
    let results = await BatchTaskCoordinator().compress(requests)
    try #require(results.count == 2)
    #expect(try await f.entries(results[0]).map(\.path).contains("Photos.2026/one.txt"))
    #expect(try await f.entries(results[1]).map(\.path) == ["readme.txt"])
    #expect(!FileManager.default.fileExists(atPath: target.path))
}
