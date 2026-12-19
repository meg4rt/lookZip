import AppKit
import ArchiveCore
import SevenZipSupport
import ArchiveUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class Model: ObservableObject {
    @Published var source: URL?
    @Published var summary = ArchiveSummary()
    @Published var loading = false
    @Published var query = ""
    @Published var parent = ""
    @Published var selection = [ArchiveEntry]()
    @Published var errorText = ""
    @Published var encoding = FilenameEncoding.automatic
    @Published var showJunk = UserDefaults.standard.bool(forKey: "showJunk")
    @Published var progress: ArchiveProgress?
    @Published var running = false
    @Published var focusSearch = false
    @Published var drop = false
    @Published var status = ""
    @Published private(set) var pageNumber = 0
    @Published private(set) var hasNext = false
    @Published private(set) var paging = false
    let files = ListingView(.files), sidebar = ListingView(.sidebar), engine: LibArchiveEngine = {
        let helper = SevenZipProcessRunner.bundled()
        return LibArchiveEngine(deflate64: helper, protectedDecoder: helper, sevenZipWriter: helper?.canWriteSevenZip == true ? helper : nil)
    }()
    let windowAnchor = NSView()
    private var pendingDrop: Task<Void, Never>?
    private var savePanel: NSSavePanel?
    private var batchCoordinator: BatchTaskCoordinator?
    var presentsTransfer: Bool { running && batchCoordinator == nil }
    private var transferID = UUID()
    private(set) var index: ArchiveIndex?
    private var scan: Task<Void, Never>?, search: Task<Void, Never>?,
        operation: Task<Void, Never>?, order = ListingSort.name, ascending = true
    init(cleanAbandoned: Bool = true) {
        if cleanAbandoned { LibArchiveEngine.cleanAbandonedTasks() }
        sidebar.onSelect = { [weak self] rows in if let item = rows.first { self?.go(item.path) } }
        files.onSelect = { [weak self] rows in self?.selection = rows }
        files.onOpen = { [weak self] e in if e.folder { self?.go(e.path) } }
        files.onSort = { [weak self] key, asc in
            self?.order = key
            self?.ascending = asc
            self?.refresh()
        }
    }
    func close() {
        pendingDrop?.cancel()
        pendingDrop = nil
        drop = false
        let panel = savePanel
        savePanel = nil
        panel?.cancel(nil)
        scan?.cancel()
        search?.cancel()
        scan = nil
        search = nil
        transferID = UUID()
        batchCoordinator?.cancelAll()
        batchCoordinator = nil
        operation?.cancel()
        operation = nil
        running = false
        progress = nil
        status = ""
        errorText = ""
        summary = ArchiveSummary()
        parent = ""
        query = ""
        pageNumber = 0
        hasNext = false
        paging = false
        index = nil
        files.reset()
        sidebar.reset()
        source = nil
        selection = []
        loading = false
    }
    func receive(_ urls: [URL]) -> Bool {
        drop = false
        guard !running, pendingDrop == nil, savePanel == nil,
              !urls.isEmpty, urls.allSatisfy(\.isFileURL),
              let window = windowAnchor.window, window.attachedSheet == nil else { return false }

        // Return to SwiftUI before presenting UI so Finder can finish the drag.
        pendingDrop = Task { @MainActor [weak self, weak window] in
            guard let self, !Task.isCancelled else { return }
            pendingDrop = nil
            guard let window, windowAnchor.window === window, window.attachedSheet == nil,
                  !running, savePanel == nil else { return }
            if urls.count == 1, let url = urls.first,
               engine.capabilities.read.contains(url.pathExtension.lowercased())
                    || url.lastPathComponent.lowercased().contains(".7z.") || ArchiveSnapshot.isZIPPart(url),
               !url.hasDirectoryPath, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
                open(url)
            } else {
                create(urls, in: window)
            }
        }
        return true
    }
    func choose() {
        guard !running else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }
    func open(_ url: URL, reload: Bool = false) {
        guard !running else { return }
        close()
        source = url
        loading = true
        if !reload { encoding = .automatic }
        let selectedEncoding = encoding
        scan = Task {
            // A cancelled scan may finish after another archive has started loading.
            defer { if !Task.isCancelled { scan = nil } }
            var password: String?
            while !Task.isCancelled {
                // Only a completed scan should keep its index alive in the window.
                let db = ArchiveIndex()
                let request = ArchiveScanRequest(url, encoding: selectedEncoding, directoryPassword: password)
                do {
                    var seen = 0
                    for try await event in engine.scan(request: request) {
                        try Task.checkCancellation()
                        switch event {
                        case .batch(let batch):
                            try await db.insert(batch)
                            try Task.checkCancellation()
                            seen += batch.count
                            if seen == 200 || seen % 25000 < batch.count {
                                status = tr("已读取 \(seen) 项", "Read \(seen) items")
                            }
                        case .finished(let s):
                            let folders = try await db.directoryPage(parent: "", showJunk: showJunk)
                            try Task.checkCancellation()
                            index = db
                            summary = s
                            sidebar.setSidebar(index: db, page: folders, showJunk: showJunk)
                            status = ""
                            loading = false
                            refresh()
                        }
                    }
                    return
                } catch ArchiveIssue.password {
                    guard !Task.isCancelled else { return }
                    let value = askPassword(opening: true, retry: password != nil)
                    guard !Task.isCancelled else { return }
                    guard let value, !value.isEmpty else {
                        close()
                        return
                    }
                    password = value
                } catch is CancellationError { return } catch {
                    if !Task.isCancelled {
                        loading = false
                        status = ""
                        errorText = error.localizedDescription
                    }
                    return
                }
            }
        }
    }
    func go(_ path: String) {
        query = ""
        parent = path
        refresh()
    }
    func refresh() { loadPage(0) }

    func loadPage(_ number: Int) {
        guard number >= 0, source != nil, !loading, errorText.isEmpty, let db = index else { return }
        search?.cancel()
        files.reset()
        selection = []
        paging = true
        search = Task {
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(120)) }
                let list = try await db.page(
                    parent: parent, query: query, showJunk: showJunk, order: order, ascending: ascending,
                    offset: number * 500)
                try Task.checkCancellation()
                pageNumber = number
                hasNext = list.hasNext
                paging = false
                files.setFiles(list.entries)
            } catch is CancellationError {} catch {
                if !Task.isCancelled { paging = false; errorText = error.localizedDescription }
            }
        }
    }
    func chooseInputs() {
        guard let window = windowAnchor.window, !running, savePanel == nil, pendingDrop == nil else { return }
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = tr("选择压缩内容", "Choose Items")
        if p.runModal() == .OK { create(p.urls, in: window) }
    }
    private func create(_ urls: [URL], in window: NSWindow) {
        guard !running, !urls.isEmpty, savePanel == nil, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = BatchTaskCoordinator.base(urls) + ".zip"
        let options = CreationOptions(panel: panel, enableSevenZip: engine.capabilities.write.contains("7z"), inputs: urls)
        savePanel = panel
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            defer { options.detach() }
            guard let self, let panel, self.savePanel === panel else { return }
            self.savePanel = nil
            guard response == .OK, let target = panel.url, !self.running else { return }
            panel.orderOut(nil)
            if let plan = options.separatePlan(urls, target: target) {
                self.startSeparate(plan)
                return
            }
            let request = options.request(urls, target: target)
            self.execute(tr("正在压缩", "Compressing")) { [engine = self.engine] callback in
                try await engine.create(request: request, progress: callback)
            }
        }
    }
    private func startSeparate(_ plan: SeparateCompressionPlan) {
        let coordinator = BatchTaskCoordinator()
        batchCoordinator = coordinator
        running = true
        status = tr("正在分别压缩…", "Creating separate archives…")
        let id = UUID()
        transferID = id
        operation = Task { [weak self] in
            let outputs: [URL]
            do {
                let requests = try await plan.requests()
                try Task.checkCancellation()
                outputs = await coordinator.compress(requests)
            } catch {
                guard let self, transferID == id else { return }
                batchCoordinator = nil
                operation = nil
                running = false
                status = ""
                if !Task.isCancelled { NSAlert(error: error).runModal() }
                return
            }
            guard let self, transferID == id else { return }
            batchCoordinator = nil
            operation = nil
            running = false
            let stopped = Task.isCancelled || coordinator.wasCancelled
            status = stopped ? tr("已取消", "Cancelled") : tr("已生成 \(outputs.count) 个压缩包", "Created \(outputs.count) archives")
            if !stopped, !UserDefaults.standard.bool(forKey: "noReveal"),
               let first = outputs.first,
               outputs.allSatisfy({ $0.deletingLastPathComponent() == first.deletingLastPathComponent() }) {
                NSWorkspace.shared.activateFileViewerSelecting(outputs)
            }
        }
    }

    func askPassword(opening: Bool = false, retry: Bool = false, uncertain: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = retry ? tr("密码不正确，请重试", "Incorrect password. Try again.")
            : tr("输入压缩包密码", "Enter archive password")
        if uncertain {
            alert.messageText = tr("无法验证加密内容", "Couldn’t verify encrypted content")
            alert.informativeText = ArchiveIssue.passwordOrDamaged.localizedDescription
        } else if opening {
            alert.informativeText = tr("此压缩包的目录已加密。解压时需要再次输入密码。",
                                       "The directory is encrypted. You will be asked again when extracting.")
        }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let action = opening ? tr("打开", "Open") : tr("解压", "Extract")
        alert.addButton(withTitle: uncertain ? tr("用新密码重试", "Retry with New Password") : action)
        alert.addButton(withTitle: tr("取消", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }
    func extract(_ all: Bool) {
        guard let source, let snapshot = summary.snapshot, !loading, !running, all || !selection.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = source.deletingLastPathComponent()
        panel.prompt = tr("解压到此处", "Extract here")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let ids = all ? nil : Set(selection.map(\.id))
        let folders = all ? Set<String>() : Set(selection.filter(\.folder).map(\.path))
        let request = ArchiveScanRequest(source, encoding: encoding, snapshot: snapshot)
        execute(tr("正在解压", "Extracting")) { [engine] callback in
            var password: String?
            var large = false
            while true {
                do {
                    return try await engine.extract(
                        request: .init(
                            request, to: folder, ids: ids, folders: folders, password: password,
                            allowLarge: large), progress: callback)
                } catch let issue as ArchiveIssue where issue == .password || issue == .passwordOrDamaged {
                    let uncertain = issue == .passwordOrDamaged
                    guard !Task.isCancelled,
                          let value = self.askPassword(retry: password != nil, uncertain: uncertain),
                          !Task.isCancelled, !value.isEmpty else { throw CancellationError() }
                    // Retrying with identical bytes cannot resolve a failed integrity check.
                    if uncertain, let password, password.utf8.elementsEqual(value.utf8) { throw issue }
                    password = value
                } catch ArchiveIssue.excessive {
                    let a = NSAlert()
                    a.messageText = ArchiveIssue.excessive.localizedDescription
                    a.addButton(withTitle: tr("取消", "Cancel"))
                    a.addButton(withTitle: tr("继续", "Continue"))
                    guard a.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
                    large = true
                }
            }
        }
    }
    func cancel() { if running { batchCoordinator?.cancelAll(); operation?.cancel() } else if loading { close() } }
    private func execute(
        _ title: String,
        _ action: @escaping @MainActor (@escaping ProgressHandler) async throws -> ArchiveResult
    ) {
        running = true
        progress = nil
        status = title
        let id = UUID()
        transferID = id
        operation = Task { [self] in
            defer {
                if transferID == id {
                    transferID = UUID()
                    running = false
                    progress = nil
                    operation = nil
                }
            }
            do {
                let result = try await action { [weak self] p in
                    Task { @MainActor in
                        guard self?.transferID == id else { return }
                        self?.progress = p
                    }
                }
                guard transferID == id else { return }
                status = tr("已完成", "Completed") + " · " + result.url.lastPathComponent
                if result.skipped + result.renamed > 0 {
                    let a = NSAlert()
                    a.messageText = status
                    a.informativeText = tr(
                        "跳过 \(result.skipped) 项，重命名 \(result.renamed) 项。",
                        "Skipped \(result.skipped), renamed \(result.renamed).")
                    a.runModal()
                }
                if !UserDefaults.standard.bool(forKey: "noReveal") {
                    NSWorkspace.shared.activateFileViewerSelecting([result.url])
                }
            } catch is CancellationError {
                if transferID == id { status = tr("已取消", "Cancelled") }
            } catch {
                guard transferID == id else { return }
                status = ""
                NSAlert(error: error).runModal()
            }
        }
    }
    func info() {
        let alert = NSAlert()
        alert.messageText = source?.lastPathComponent ?? "LookZip"
        alert.informativeText = describe(summary) + "\n" + LibArchiveEngine.version
        alert.runModal()
    }
}

@MainActor final class CreationOptions: NSObject, NSOpenSavePanelDelegate, NSTextFieldDelegate {
    let separate = NSButton(checkboxWithTitle: tr("分别压缩（自动使用各自名称）", "Separate archives using original names"), target: nil, action: nil)
    let original = NSButton(checkboxWithTitle: tr("保存到各自原目录", "Save in original folders"), target: nil, action: nil)
    private let formats: [CreationFormat]
    private let allowsRaw: Bool
    private let inputCount: Int
    private let expandSingleFolder: Bool
    private let originalName: String?
    private let supportsVolumes: Bool
    let format = NSPopUpButton()
    let level = NSPopUpButton()
    let sfx = NSButton(checkboxWithTitle: tr("创建 Windows 自解压文件（未签名 .exe）", "Windows self-extractor (unsigned .exe)"), target: nil, action: nil)
    private var previousSFX = false
    enum SplitMode: Int { case off, standard, independent }
    let splitMode = NSSegmentedControl(labels: [tr("不分卷", "Off"), tr("普通分卷", "Standard"),
                                              tr("智能分卷", "Smart ZIP")],
                                       trackingMode: .selectOne, target: nil, action: nil)
    private let modeRow = NSStackView()
    private var mode: SplitMode {
        guard volume.isEnabled else { return .off }
        return SplitMode(rawValue: splitMode.selectedSegment) ?? .off
    }
    let volume = NSPopUpButton()
    let customVolume = NSTextField()
    let volumeUnit = NSPopUpButton()
    private let volumeRow = NSStackView()
    private let volumeHint = NSTextField(wrappingLabelWithString: "")
    private let presets: [Int64] = [100, 500, 1000, 2000, 4000]
    let filter = NSButton(checkboxWithTitle: tr("忽略系统冗余文件", "Exclude macOS metadata"), target: nil, action: nil)
    let verify = NSButton(checkboxWithTitle: tr("完整读取校验", "Verify all contents"), target: nil, action: nil)
    let encrypt = NSButton(checkboxWithTitle: tr("使用密码加密", "Encrypt with password"), target: nil, action: nil)
    let encryptNames = NSButton(checkboxWithTitle: tr("同时加密文件名", "Encrypt filenames"), target: nil, action: nil)
    let zipMethod = NSPopUpButton()
    private let methodRow = NSStackView()
    let notice = NSTextField(wrappingLabelWithString: "")
    let password = NSSecureTextField()
    let confirmation = NSSecureTextField()
    private let hint = NSTextField(wrappingLabelWithString: tr(
        "直接读取源文件进行压缩，完成前请勿移动或修改文件。",
        "LookZip reads the original files directly. Keep them in place and unchanged until compression finishes."))

    private final class OptionsView: NSView {
        var contentSize = NSSize.zero {
            didSet {
                invalidateIntrinsicContentSize()
                setFrameSize(contentSize)
            }
        }
        override var intrinsicContentSize: NSSize { contentSize }
    }
    private let accessory = OptionsView()
    private let header = NSStackView()
    private weak var panel: NSSavePanel?
    private var selected: CreationFormat = .zip

    init(panel: NSSavePanel, enableSevenZip: Bool, inputs: [URL] = []) {
        formats = CreationFormat.allCases.filter { $0 != .sevenZip || enableSevenZip }
        supportsVolumes = enableSevenZip
        inputCount = inputs.count
        let info = inputs.count == 1 ? try? inputs[0].resourceValues(forKeys: [
            .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey
        ]) : nil
        expandSingleFolder = info?.isDirectory == true && info?.isPackage != true && info?.isSymbolicLink != true
        originalName = inputs.count == 1 ? inputs.first?.lastPathComponent : nil
        allowsRaw = !inputs.contains { $0.hasDirectoryPath || (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        super.init()
        self.panel = panel
        separate.isEnabled = inputCount > 1 || expandSingleFolder
        if expandSingleFolder {
            separate.title = tr("分别压缩文件夹内的第一层项目", "Archive top-level items separately")
            original.title = tr("保存到所选文件夹内", "Save inside the selected folder")
        }
        separate.target = self
        separate.action = #selector(update)
        original.state = expandSingleFolder ? .off : .on
        format.addItems(withTitles: formats.map(\.label))
        format.autoenablesItems = false
        format.target = self
        format.action = #selector(update)
        splitMode.selectedSegment = SplitMode.off.rawValue
        splitMode.target = self
        splitMode.action = #selector(update)
        splitMode.setAccessibilityLabel(tr("分卷方式", "Split mode"))
        modeRow.addArrangedSubview(NSTextField(labelWithString: tr("分卷方式", "Split mode")))
        modeRow.addArrangedSubview(splitMode)
        volume.addItems(withTitles: ["100 MB", "500 MB", "1 GB", "2 GB", "4 GB", tr("自定义", "Custom")])
        volume.target = self
        volume.action = #selector(update)
        volume.isEnabled = enableSevenZip
        volumeUnit.addItems(withTitles: ["KB", "MB", "GB"])
        volumeUnit.selectItem(at: 1)
        customVolume.stringValue = "100"
        customVolume.setAccessibilityLabel(tr("每卷大小", "Volume size"))
        customVolume.widthAnchor.constraint(equalToConstant: 84).isActive = true
        volumeRow.addArrangedSubview(NSTextField(labelWithString: tr("分卷大小", "Volume size")))
        volumeRow.addArrangedSubview(volume)
        volumeHint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        volumeHint.textColor = .secondaryLabelColor
        zipMethod.addItems(withTitles: ["AES-256", tr("ZipCrypto（兼容模式）", "ZipCrypto (legacy)")])
        methodRow.addArrangedSubview(NSTextField(labelWithString: tr("加密方式", "Encryption")))
        methodRow.addArrangedSubview(zipMethod)
        encryptNames.state = .on
        for control in [encrypt, encryptNames, zipMethod, sfx] as [NSControl] {
            control.target = self
            control.action = #selector(update)
        }
        notice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        password.delegate = self
        password.placeholderString = tr("密码", "Password")
        confirmation.placeholderString = tr("再次输入密码", "Confirm password")
        level.addItems(withTitles: [tr("快速", "Fast"), tr("标准", "Normal"), tr("最高", "Best")])
        level.selectItem(at: 1)
        filter.state = .on
        verify.state = .on
        header.addArrangedSubview(NSTextField(labelWithString: tr("格式", "Format")))
        header.addArrangedSubview(format)
        header.addArrangedSubview(NSTextField(labelWithString: tr("压缩等级", "Level")))
        header.addArrangedSubview(level)
        header.setCustomSpacing(16, after: format)
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        panel.isExtensionHidden = false
        panel.delegate = self
        panel.allowsOtherFileTypes = false
        panel.allowedContentTypes = [.zip]
        update()
        panel.accessoryView = accessory
    }

    private var needsZIPPasswordHint: Bool {
        selected == .zip && encrypt.state == .on && password.stringValue.utf8.contains { $0 >= 128 }
    }

    private var showingZIPPasswordHint = false

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSecureTextField === password, panel != nil,
              showingZIPPasswordHint != needsZIPPasswordHint else { return }
        layoutOptions(seven: selected == .sevenZip, encrypted: encrypt.state == .on)
    }

    // NSSavePanel observes the accessory frame. Keep the controls out of the
    // panel's own stack layout and size each visible row before resizing the host.
    private func layoutOptions(seven: Bool, encrypted: Bool) {
        showingZIPPasswordHint = needsZIPPasswordHint
        let inset: CGFloat = 20
        let indent: CGFloat = 22
        let custom = mode != .off && volume.indexOfSelectedItem == presets.count
        for field in [customVolume, volumeUnit] as [NSControl] {
            if custom && field.superview == nil { volumeRow.addArrangedSubview(field) }
            if !custom && field.superview != nil {
                volumeRow.removeArrangedSubview(field)
                field.removeFromSuperview()
            }
        }
        let width = max(320, ceil(header.fittingSize.width), ceil(methodRow.fittingSize.width) + indent,
                        ceil(volumeRow.fittingSize.width), ceil(modeRow.fittingSize.width))
        volumeHint.preferredMaxLayoutWidth = width
        hint.preferredMaxLayoutWidth = width
        notice.preferredMaxLayoutWidth = width
        var rows: [NSView] = [header]
        if inputCount > 0 {
            rows.append(separate)
            if separate.state == .on { rows.append(original) }
        }
        if seven { rows.append(sfx) }
        if volume.isEnabled {
            rows.append(modeRow)
            if mode != .off {
                rows.append(volumeRow)
                volumeHint.stringValue = mode == .independent
                    ? tr("每个 ZIP 都能独立解压。需压缩两次，单个文件超限时会停止。",
                         "Each ZIP opens independently. Two passes are needed. Oversized files stop the job.")
                    : tr("解压时请将所有分卷放在同一文件夹。未超限时保存为单个文件。",
                         "Keep all parts together. Archives within the limit stay in one file.")
                rows.append(volumeHint)
            }
        }
        rows += [filter, verify]
        if selected.supportsEncryption { rows.append(encrypt) }
        if encrypted {
            rows.append(seven ? encryptNames : methodRow)
            rows += [password, confirmation]
            if !seven || encryptNames.state != .on {
                let legacy = !seven && zipMethod.indexOfSelectedItem == 1
                notice.textColor = legacy ? .labelColor : .secondaryLabelColor
                notice.stringValue = legacy
                    ? tr("ZipCrypto 安全性较低，仅用于兼容旧软件。文件名和目录仍可见。",
                         "ZipCrypto is weak. Use only for older apps. File and folder names remain visible.")
                    : tr("仅加密文件内容。无需密码即可查看文件名和目录。",
                         "Only file contents are encrypted. File and folder names remain visible.")
                if showingZIPPasswordHint {
                    notice.textColor = .labelColor
                    notice.stringValue += tr(
                        "\n部分解压工具可能不识别此密码。跨软件分享时，建议使用由英文字母、数字和半角符号组成的长随机密码。",
                        "\nSome apps may reject this password. For sharing, use a long random password with ASCII letters, digits and symbols.")
                }
                rows.append(notice)
            }
        }
        if seven { rows.append(hint) }
        for view in accessory.subviews where !rows.contains(view) {
            view.removeFromSuperview()
        }
        let heights = rows.map { view in
            let size = view.fittingSize
            return ceil(view is NSSecureTextField ? max(26, size.height) : size.height)
        }
        let spacing: CGFloat = 9
        let padding: CGFloat = 14
        let height = 2 * padding + heights.reduce(0, +) + CGFloat(rows.count - 1) * spacing
        var y = height - padding
        for (view, h) in zip(rows, heights) {
            if view.superview == nil { accessory.addSubview(view) }
            y -= h
            let nested = view === encryptNames || view === methodRow
            let w = view is NSSecureTextField || view === hint || view === notice || view === volumeHint ? width : ceil(view.fittingSize.width)
            view.frame = NSRect(x: inset + (nested ? indent : 0), y: y, width: w, height: h)
            y -= spacing
        }
        accessory.contentSize = NSSize(width: width + 2 * inset, height: height)
        accessory.needsDisplay = true
        accessory.window?.recalculateKeyViewLoop()
    }

    // AppKit may retain the accessory after an unpresented or cancelled panel.
    func detach() {
        clearPassword()
        if let panel {
            if panel.delegate === self { panel.delegate = nil }
            if panel.accessoryView === accessory { panel.accessoryView = nil }
        }
        panel = nil
    }

    private func clearPassword() {
        password.stringValue = ""
        confirmation.stringValue = ""
    }

    @objc func update() {
        guard let panel else { return }
        panel.prompt = separate.state == .on ? tr("分别压缩", "Compress Separately") : tr("保存", "Save")
        let raw = allowsRaw && (inputCount <= 1 || separate.state == .on)
        for (i, item) in formats.enumerated() where item.singleStream { format.item(at: i)?.isEnabled = raw }
        if !raw && formats[format.indexOfSelectedItem].singleStream { format.selectItem(at: 0) }
        let newFormat = formats[format.indexOfSelectedItem]
        let seven = newFormat == .sevenZip
        level.isEnabled = newFormat != .tar
        if !seven { sfx.state = .off }
        let windows = seven && sfx.state == .on
        volume.isEnabled = supportsVolumes && newFormat.supportsEncryption && !windows
        if newFormat != selected || windows {
            splitMode.selectedSegment = SplitMode.off.rawValue
        }
        splitMode.setEnabled(newFormat == .zip, forSegment: SplitMode.independent.rawValue)
        if !newFormat.supportsEncryption { encrypt.state = .off }
        let current = panel.nameFieldStringValue
        let suffix = "." + (previousSFX ? "exe" : selected.rawValue)
        let base = current.lowercased().hasSuffix(suffix) ? String(current.dropLast(suffix.count)) : current
        let type = UTType(filenameExtension: "7z") ?? UTType(importedAs: "org.7-zip.7-zip-archive")
        if newFormat != selected || windows != previousSFX {
            let ext = (newFormat.rawValue as NSString).pathExtension
            let content = UTType(filenameExtension: ext.isEmpty ? newFormat.rawValue : ext) ?? .data
            panel.allowedContentTypes = [windows ? (UTType(filenameExtension: "exe") ?? .data) : seven ? type : content]
            var name = base
            if let originalName {
                let plain = (originalName as NSString).deletingPathExtension
                if newFormat.singleStream && base == plain { name = originalName }
                if selected.singleStream && !newFormat.singleStream && base == originalName { name = plain }
            }
            panel.nameFieldStringValue = name + "." + (windows ? "exe" : newFormat.rawValue)
            previousSFX = windows
            selected = newFormat
            zipMethod.selectItem(at: 0)
            encryptNames.state = .on
            clearPassword()
        }
        let enabled = encrypt.state == .on
        if !enabled {
            clearPassword()
            encryptNames.state = .on
            zipMethod.selectItem(at: 0)
        }
        layoutOptions(seven: seven, encrypted: enabled)
    }

    private var selectedVolumeSize: Int64? {
        let n = volume.indexOfSelectedItem
        guard mode != .off, n >= 0 else { return nil }
        if n < presets.count { return presets[n] * 1_000_000 }
        let text = customVolume.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let amount = Int64(text), amount > 0 else { return 0 }
        let unit: Int64 = [1_000, 1_000_000, 1_000_000_000][volumeUnit.indexOfSelectedItem]
        let (size, overflow) = amount.multipliedReportingOverflow(by: unit)
        return overflow ? 0 : size
    }

    func panel(_ sender: Any, validate url: URL) throws {
        if let size = selectedVolumeSize { try CompressionRequest.validateVolumeSize(size, format: selected) }
        guard url.lastPathComponent.lowercased().hasSuffix("." + (previousSFX ? "exe" : selected.rawValue)) else { throw ArchiveIssue.output }
        if encrypt.state == .on {
            let value = password.stringValue
            try CompressionRequest.validatePassword(value)
            guard value.utf8.elementsEqual(confirmation.stringValue.utf8) else {
                throw NSError(domain: "LookZip", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: tr("两次输入的密码不一致。", "The passwords do not match.")])
            }
        }
    }

    /// Freeze the settings while the save panel still owns the password fields.
    func separatePlan(_ files: [URL], target: URL) -> SeparateCompressionPlan? {
        guard separate.isEnabled, separate.state == .on else { return nil }
        return SeparateCompressionPlan(template: request(files, target: target),
                                       expandSingleFolder: expandSingleFolder, originalFolders: original.state == .on)
    }

    func request(_ files: [URL], target: URL) -> CompressionRequest {
        CompressionRequest(files, to: target, level: [1,6,9][level.indexOfSelectedItem],
                           filter: filter.state == .on, verify: verify.state == .on, format: selected,
                           password: encrypt.state == .on ? password.stringValue : nil,
                           zipEncryption: zipMethod.indexOfSelectedItem == 1 ? .zipCrypto : .aes256,
                           encryptFilenames: encryptNames.state == .on, volumeSize: selectedVolumeSize,
                           smartVolumes: selected == .zip && mode == .independent, windowsSFX: previousSFX)
    }
}
