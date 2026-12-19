import AppKit
import ArchiveCore
import SwiftUI

enum FinderAction: String, CaseIterable {
    case smart, named, extract, compress, zip, seven, eachZip, eachSeven
    var extracting: Bool { self == .smart || self == .named || self == .extract }
    var separate: Bool { self == .eachZip || self == .eachSeven }
    var format: CreationFormat { self == .seven || self == .eachSeven ? .sevenZip : .zip }
}

@MainActor final class FinderServiceProvider: NSObject, NSApplicationDelegate {
    private let coordinator = BatchTaskCoordinator()
    private var serviceLaunch = false
    private var started = false
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        started = true
    }
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !serviceLaunch
    }

    static func selection(_ board: NSPasteboard) -> [URL] {
        let urls = board.readObjects(forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let names = board.propertyList(forType: .init("NSFilenamesPboardType")) as? [String] ?? []
        let legacy = names.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        // Some providers expose the first file as a URL and the full selection as filenames.
        if urls.isEmpty { return legacy }
        if legacy.count > urls.count && urls.allSatisfy({ legacy.contains($0) }) { return legacy }
        return urls
    }

    @objc func lookZip(_ board: NSPasteboard, userData: String?,
                       error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.selection(board)
        guard let action = FinderAction(rawValue: userData ?? ""), !urls.isEmpty else {
            error.pointee = ArchiveIssue.invalidSelection.localizedDescription as NSString
            return
        }
        if !started || !NSApp.windows.contains(where: { $0.isVisible && !($0 is NSPanel) }) {
            serviceLaunch = true
        }
        coordinator.submit(action, urls) { [weak self] in
            guard let self, serviceLaunch,
                  !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) else { return }
            NSApp.terminate(nil)
        }
    }
}

private struct BatchOptions {
    var directory: URL?
    var smart = true
    var skipExisting = false
    var filter = true
    var reusePassword = false
}

private enum Job {
    case extract(URL)
    case compress(CompressionRequest)
    var name: String {
        switch self {
        case .extract(let source): source.lastPathComponent
        case .compress(let r): r.destination.lastPathComponent
        }
    }
}

@MainActor final class BatchTaskCoordinator: ObservableObject {
    @Published private(set) var title = ""
    @Published private(set) var detail = ""
    @Published private(set) var progress: ArchiveProgress?
    private var queue = [(FinderAction, [URL])]()
    private var draining = false
    private var cancelled = false
    var wasCancelled: Bool { cancelled }
    private var current: Task<ArchiveResult, Error>?
    private var generation = UUID()
    private let model = Model(cleanAbandoned: false)
    private var window: NSPanel?
    private var password: String?

    func submit(_ action: FinderAction, _ urls: [URL], finished: @escaping @MainActor () -> Void) {
        queue.append((action, urls))
        guard !draining else { return }
        draining = true
        Task {
            while !queue.isEmpty {
                let (action, urls) = queue.removeFirst()
                await run(action, urls)
            }
            draining = false
            finished()
        }
    }

    func cancelAll() { cancelled = true; current?.cancel() }
    func skip() { current?.cancel() }

    private func show() {
        guard window == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.hidesOnDeactivate = false
        panel.title = "LookZip"
        panel.contentView = NSHostingView(rootView: BatchProgressView(coordinator: self))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }

    private func chooseDirectory(_ options: inout BatchOptions, extract: Bool) throws {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        let strategy = NSPopUpButton()
        strategy.addItems(withTitles: [tr("智能解压缩", "Smart Extract"), tr("解压到同名文件夹", "Named Folder")])
        let filter = NSButton(checkboxWithTitle: tr("忽略系统冗余文件", "Exclude macOS metadata"), target: nil, action: nil)
        filter.state = .on
        let skip = NSButton(checkboxWithTitle: tr("跳过重名项目（默认保留两者）", "Skip conflicts (default keeps both)"), target: nil, action: nil)
        let reuse = NSButton(checkboxWithTitle: tr("对本批次尝试使用相同密码", "Try the same password for this batch"), target: nil, action: nil)
        let original = NSButton(checkboxWithTitle: tr("使用各自原目录", "Use original folders"), target: nil, action: nil)
        if extract {
            let stack = NSStackView(views: [strategy, original, filter, skip, reuse])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.edgeInsets = .init(top: 12, left: 20, bottom: 12, right: 20)
            stack.setFrameSize(stack.fittingSize)
            p.accessoryView = stack
            p.isAccessoryViewDisclosed = true
        }
        guard p.runModal() == .OK, let dir = p.url else { throw CancellationError() }
        options.directory = original.state == .on ? nil : dir
        options.smart = strategy.indexOfSelectedItem == 0
        options.skipExisting = skip.state == .on
        options.filter = filter.state == .on
        options.reusePassword = reuse.state == .on
    }

    static func base(_ files: [URL]) -> String {
        guard files.count == 1, let first = files.first else { return "Archive" }
        return first.hasDirectoryPath ? first.lastPathComponent : first.deletingPathExtension().lastPathComponent
    }

    private func jobs(_ action: FinderAction, _ files: [URL], _ options: inout BatchOptions) async throws -> [Job] {
        if action.extracting {
            options.smart = action != .named
            if action == .extract { try chooseDirectory(&options, extract: true) }
            return files.map(Job.extract)
        }
        if action == .compress {
            let p = NSSavePanel()
            p.directoryURL = files[0].deletingLastPathComponent()
            p.nameFieldStringValue = Self.base(files) + ".zip"
            let controls = CreationOptions(panel: p, enableSevenZip: model.engine.capabilities.write.contains("7z"),
                                           inputs: files)
            defer { controls.detach() }
            guard p.runModal() == .OK, let url = p.url else { throw CancellationError() }
            if let plan = controls.separatePlan(files, target: url) {
                return try await plan.requests().map(Job.compress)
            }
            let merged = try await Task.detached { try FinderSelection(files, extracting: false, merge: true).files }.value
            return [.compress(controls.request(merged, target: url))]
        }
        if !action.separate && Set(files.map { $0.deletingLastPathComponent().path }).count > 1 {
            try chooseDirectory(&options, extract: false)
        }
        return (action.separate ? files.map { [$0] } : [files]).map { group in
            let dir = options.directory ?? group[0].deletingLastPathComponent()
            let target = dir.appendingPathComponent(Self.base(group) + "." + action.format.rawValue)
            return .compress(CompressionRequest(group, to: target, format: action.format))
        }
    }

    private func perform(_ job: Job, _ options: BatchOptions, _ token: UUID) async throws -> ArchiveResult {
        let report: ProgressHandler = { [weak self] value in
            Task { @MainActor in
                guard self?.generation == token else { return }
                self?.progress = value
            }
        }
        switch job {
        case .compress(let request):
            return try await model.engine.create(request: request, progress: report)
        case .extract(let source):
            var key = options.reusePassword ? password : nil
            var large = false
            while true {
                try Task.checkCancellation()
                do {
                    let result = try await model.engine.extract(request: .init(.init(source),
                        to: options.directory ?? source.deletingLastPathComponent(),
                        password: key, allowLarge: large, strategy: options.smart ? .smart : .namedFolder,
                        filterJunk: options.filter, skipExisting: options.skipExisting), progress: report)
                    if options.reusePassword, let key { password = key }
                    return result
                } catch let issue as ArchiveIssue where issue == .password || issue == .passwordOrDamaged {
                    try Task.checkCancellation()
                    guard let value = model.askPassword(retry: key != nil, uncertain: issue == .passwordOrDamaged),
                          !value.isEmpty else { throw CancellationError() }
                    if issue == .passwordOrDamaged, let key, key.utf8.elementsEqual(value.utf8) { throw issue }
                    key = value
                } catch ArchiveIssue.excessive {
                    guard !large else { throw ArchiveIssue.excessive }
                    let alert = NSAlert()
                    alert.messageText = ArchiveIssue.excessive.localizedDescription
                    alert.addButton(withTitle: tr("取消", "Cancel"))
                    alert.addButton(withTitle: tr("继续", "Continue"))
                    guard alert.runModal() == .alertSecondButtonReturn else { throw CancellationError() }
                    large = true
                }
            }
        }
    }

    func compress(_ requests: [CompressionRequest]) async -> [URL] {
        await execute(requests.map(Job.compress), options: BatchOptions(), extracting: false, ignored: 0)
    }

    private func run(_ action: FinderAction, _ urls: [URL]) async {
        do {
            let selection = try await Task.detached {
                try FinderSelection(urls, extracting: action.extracting, merge: action == .zip || action == .seven)
            }.value
            guard !selection.files.isEmpty else { throw ArchiveIssue.noExtractableItems }
            var options = BatchOptions()
            let pending = try await jobs(action, selection.files, &options)
            _ = await execute(pending, options: options, extracting: action.extracting, ignored: selection.skipped)
        } catch is CancellationError {} catch { NSAlert(error: error).runModal() }
    }

    private func execute(_ jobs: [Job], options: BatchOptions, extracting: Bool, ignored: Int) async -> [URL] {
        guard !Task.isCancelled else { return [] }
        var pending = jobs
        var outputs = [URL]()
        cancelled = false
        defer {
            generation = UUID()
            password = nil
            window?.orderOut(nil)
            window?.contentView = nil
            window = nil
        }
        let delay = Task {
            try await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { show() }
        }
        defer { delay.cancel() }
        if pending.count > 1 { show() }
        var skipped = ignored
        repeat {
            var failures = [Job](), messages = [String]()
            for (i, job) in pending.enumerated() {
                if cancelled { return outputs }
                title = "\(i + 1) / \(pending.count)    " + job.name
                detail = extracting ? tr("正在解压", "Extracting") : tr("正在压缩", "Compressing")
                progress = nil
                let token = UUID()
                generation = token
                let task = Task { try await perform(job, options, token) }
                current = task
                do {
                    let result = try await task.value
                    outputs.append(result.url)
                    skipped += result.skipped
                }
                catch is CancellationError { skipped += 1 }
                catch ArchiveIssue.conflict { skipped += 1 }
                catch {
                    failures.append(job)
                    messages.append(job.name + " · " + error.localizedDescription)
                }
                generation = UUID()
                current = nil
            }
            if cancelled || (failures.isEmpty && skipped == 0) { return outputs }
            delay.cancel()
            window?.orderOut(nil)
            let a = NSAlert()
            a.messageText = tr("失败 \(failures.count) 项，跳过 \(skipped) 项", "Failed \(failures.count), skipped \(skipped)")
            a.informativeText = messages.prefix(8).joined(separator: "\n")
            a.addButton(withTitle: tr("关闭", "Close"))
            if !failures.isEmpty { a.addButton(withTitle: tr("重试失败项", "Retry Failed")) }
            guard a.runModal() == .alertSecondButtonReturn else { return outputs }
            pending = failures
            skipped = 0
            show()
            window?.makeKeyAndOrderFront(nil)
        } while !pending.isEmpty
        return outputs
    }
}

private struct BatchProgressView: View {
    @ObservedObject var coordinator: BatchTaskCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(coordinator.title).font(.headline).lineLimit(1).truncationMode(.middle)
            if let p = coordinator.progress, let total = p.total, total > 0 {
                ProgressView(value: Double(min(p.bytes, total)), total: Double(total))
                Text(p.name).lineLimit(1).truncationMode(.middle)
                Text(ByteCountFormatter.string(fromByteCount: Int64(p.rate), countStyle: .file) + "/s")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().progressViewStyle(.linear)
                Text(coordinator.detail)
            }
            HStack {
                Spacer()
                Button(tr("跳过当前", "Skip")) { coordinator.skip() }
                Button(tr("取消全部", "Cancel All")) { coordinator.cancelAll() }
            }
        }.frame(width: 380).padding(20)
    }
}
