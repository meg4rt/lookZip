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
        return LibArchiveEngine(deflate64: helper, protectedDecoder: helper)
    }()
    private var transferID = UUID()
    private var index = ArchiveIndex(), scan: Task<Void, Never>?, search: Task<Void, Never>?,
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
        scan?.cancel()
        search?.cancel()
        scan = nil
        search = nil
        transferID = UUID()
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
        index = ArchiveIndex()
        files.reset()
        sidebar.reset()
        source = nil
        selection = []
        loading = false
    }
    func receive(_ urls: [URL]) {
        guard !running else { return }
        if urls.count == 1, let url = urls.first,
            (engine.capabilities.read.contains(url.pathExtension.lowercased()) || url.lastPathComponent.lowercased().contains(".7z.")), !url.hasDirectoryPath
        {
            open(url)
        } else {
            create(urls)
        }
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
            var password: String?
            while !Task.isCancelled {
                let db = ArchiveIndex()
                index = db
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
                            let folders = await db.directories()
                            try Task.checkCancellation()
                            summary = s
                            sidebar.append(folders, showJunk: showJunk)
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
        guard number >= 0 else { return }
        search?.cancel()
        files.reset()
        selection = []
        guard source != nil, !loading else { return }
        paging = true
        let db = index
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
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.prompt = tr("添加到 ZIP", "Add to ZIP")
        if p.runModal() == .OK { create(p.urls) }
    }
    func create(_ urls: [URL]) {
        guard !running, !urls.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue =
            (urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Archive") + ".zip"
        let level = NSPopUpButton()
        level.addItems(withTitles: [tr("快速", "Fast"), tr("标准", "Normal"), tr("最高", "Best")])
        level.selectItem(at: 1)
        let filter = NSButton(
            checkboxWithTitle: tr("忽略系统冗余文件", "Exclude macOS metadata"), target: nil, action: nil)
        filter.state = .on
        let verify = NSButton(
            checkboxWithTitle: tr("完整读取校验", "Verify all contents"), target: nil, action: nil)
        verify.state = .on
        let stack = NSStackView(views: [level, filter, verify])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 300, height: 95)
        panel.accessoryView = stack
        guard panel.runModal() == .OK, let target = panel.url else { return }
        let r = CompressionRequest(
            urls, to: target, level: [1, 6, 9][level.indexOfSelectedItem], filter: filter.state == .on,
            verify: verify.state == .on)
        execute(tr("正在压缩", "Compressing")) { [engine] callback in
            try await engine.create(request: r, progress: callback)
        }
    }
    func askPassword(opening: Bool = false, retry: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = retry ? tr("密码不正确，请重试", "Incorrect password. Try again.")
            : tr("输入压缩包密码", "Enter archive password")
        if opening {
            alert.informativeText = tr("此压缩包的目录已加密。解压时需要再次输入密码。",
                                       "The directory is encrypted. You will be asked again when extracting.")
        }
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: opening ? tr("打开", "Open") : tr("解压", "Extract"))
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
                } catch ArchiveIssue.password {
                    guard !Task.isCancelled, let value = self.askPassword(retry: password != nil), !value.isEmpty else { throw CancellationError() }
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
    func cancel() { if running { operation?.cancel() } else if loading { close() } }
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
