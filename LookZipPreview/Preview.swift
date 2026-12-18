import AppKit
import ArchiveCore
import ArchiveUI
import UniformTypeIdentifiers
import Quartz

@objc(PreviewViewController)
final class PreviewViewController: NSViewController, @preconcurrency QLPreviewingController {
    private let titleLabel = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private let list = ListingView(.preview)
    private var scan: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var completion: ((Error?) -> Void)?
    private var generation = UUID()

    private func signalReady() {
        let callback = completion
        completion = nil
        callback?(nil)
    }

    private func stopPreview(clearContent: Bool = false) {
        generation = UUID()
        timer?.cancel()
        scan?.cancel()
        timer = nil
        scan = nil
        if clearContent {
            list.reset()
            titleLabel.stringValue = ""
            detail.stringValue = ""
            icon.image = nil
        }
        signalReady()
    }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 540))
        preferredContentSize = view.frame.size
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        detail.textColor = .secondaryLabelColor
        detail.font = .systemFont(ofSize: 12)
        for item in [icon, titleLabel, detail, list] as [NSView] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        for label in [titleLabel, detail] {
            label.lineBreakMode = .byTruncatingMiddle
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            icon.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            icon.widthAnchor.constraint(equalToConstant: 42),
            icon.heightAnchor.constraint(equalToConstant: 42),
            titleLabel.topAnchor.constraint(equalTo: icon.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),
            detail.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            detail.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            detail.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            list.topAnchor.constraint(equalTo: view.topAnchor, constant: 70),
            list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }
    func preparePreviewOfFile(at url: URL, completionHandler handler: @escaping (Error?) -> Void) {
        stopPreview()
        list.reset()
        completion = handler
        let token = generation
        _ = view  // Accessing the view also triggers lazy loading on Ventura.
        titleLabel.stringValue = url.lastPathComponent
        icon.image = NSWorkspace.shared.icon(for: .archive)
        detail.stringValue = tr("正在读取目录…", "Reading directory…")
        let request = ArchiveScanRequest(url, preview: true)
        let partial = tr("预览已达限制，请使用 LookZip 查看完整目录。", "Preview limit reached. Open in LookZip to view the full archive.")
        // Independent of the scan actor, including time spent inside a single library call.
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(request.seconds)) } catch { return }
            guard let self, self.generation == token else { return }
            self.detail.stringValue = partial
            self.stopPreview()
        }
        scan = Task { @MainActor [weak self] in
            var pending = [ArchiveEntry]()
            var updatedAt: ContinuousClock.Instant?
            let clock = ContinuousClock()
            do {
                for try await event in LibArchiveEngine().scan(request: request) {
                    guard let self, self.generation == token, !Task.isCancelled else { return }
                    switch event {
                    case .batch(let batch):
                        pending.append(contentsOf: batch)
                        let now = clock.now
                        if updatedAt.map({ $0.duration(to: now) >= .milliseconds(100) }) ?? true {
                            autoreleasepool { self.list.append(pending) }
                            pending.removeAll(keepingCapacity: true)
                            updatedAt = now
                            self.signalReady()
                            await Task.yield()
                        }
                    case .finished(let summary):
                        if !pending.isEmpty { autoreleasepool { self.list.append(pending) } }
                        self.detail.stringValue = summary.partial ? partial : describe(summary)
                        self.timer?.cancel()
                        self.signalReady()
                        return
                    }
                }
            } catch {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                if !pending.isEmpty { autoreleasepool { self.list.append(pending) } }
                if (error as? ArchiveIssue) == .unsupportedSolidRAR {
                    self.detail.stringValue = tr(
                        "快速预览暂不支持此固实 RAR，请使用 LookZip 打开。",
                        "Quick Look cannot preview this solid RAR archive. Open it in LookZip.")
                } else {
                    self.detail.stringValue = error.localizedDescription
                }
                self.timer?.cancel()
                self.signalReady()
            }
        }
    }
    override func viewDidDisappear() {
        super.viewDidDisappear()
        stopPreview(clearContent: true)
    }
}
