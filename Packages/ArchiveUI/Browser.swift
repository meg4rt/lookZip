import AppKit
import ArchiveCore
import UniformTypeIdentifiers

public func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
public func describe(_ summary: ArchiveSummary) -> String {
    var fields = [
        summary.format, tr("\(summary.files) 个文件", "\(summary.files) files"),
        tr("\(summary.folders) 个文件夹", "\(summary.folders) folders"),
    ]
    if summary.directoryOnly {
        fields.append(tr("分卷目录 · 未校验全部分卷", "Split archive · volumes not verified"))
    } else { fields.append(bytes(summary.packed)) }
    if !summary.directoryOnly && !summary.partial && !summary.unknown && summary.bytes > 0 {
        fields.append(tr("展开后 ", "Unpacked ") + bytes(summary.bytes))
        let savings = Int(max(0, 100 * (1 - Double(summary.packed) / Double(summary.bytes))))
        if savings > 0 { fields.append(tr("节省 ", "Saved ") + "\(savings)%") }
    }
    if summary.encrypted { fields.append(tr("已加密", "Encrypted")) }
    return fields.joined(separator: "   ·   ")
}
@MainActor public final class ListingView: NSScrollView, NSOutlineViewDelegate, NSOutlineViewDataSource {
    private final class Node {
        let entry: ArchiveEntry
        var children = [Node]()
        enum Action { case loading, more, retry, morePreview }
        let action: Action?
        var load: Task<Void, Never>?
        var previewLimit = ListingView.previewPageSize
        lazy var nextPreviewPage = Node(action: .morePreview)
        init(_ entry: ArchiveEntry) {
            self.entry = entry
            action = nil
        }
        init(action: Action) {
            self.action = action
            entry = .directory("", id: 0)
        }
        func discardChildren() {
            load?.cancel()
            load = nil
            for child in children { child.discardChildren() }
            children = []
        }
    }
    private var sidebarIndex: ArchiveIndex?
    private var showJunk = false
    private var rootLoad: Task<Void, Never>?
    private var roots = [Node](), directories = [String: Node]()
    nonisolated private static let previewPageSize = 200
    private var previewRootLimit = previewPageSize
    private lazy var nextPreviewRootPage = Node(action: .morePreview)
    private var previewIcons = [UTType: NSImage]()
    private let table = NSOutlineView()
    private let mode: Mode
    public enum Mode { case sidebar, preview, files }
    public var onSelect: (([ArchiveEntry]) -> Void)?, onOpen: ((ArchiveEntry) -> Void)?,
        onSort: ((ListingSort, Bool) -> Void)?
    private var updating = false
    public init(_ mode: Mode) {
        self.mode = mode
        super.init(frame: .zero)
        let cols: [(String, String, CGFloat)] = [
            ("name", tr("名称", "Name"), 350), ("type", tr("类型", "Kind"), 94), ("size", tr("大小", "Size"), 104),
            ("date", tr("修改日期", "Modified"), 155),
        ]
        for (key, label, width) in cols
        where key == "name" || (mode != .sidebar && (mode == .files || key != "type")) {
            let col = NSTableColumn(identifier: .init(key))
            col.title = label
            col.width = width
            col.minWidth = key == "name" ? 100 : 65
            if mode == .files { col.sortDescriptorPrototype = NSSortDescriptor(key: key, ascending: true) }
            table.addTableColumn(col)
        }
        table.outlineTableColumn = table.tableColumns[0]
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 27
        table.usesAlternatingRowBackgroundColors = mode != .sidebar
        if mode == .sidebar {
            table.headerView = nil
            table.style = .sourceList
            drawsBackground = false
        }
        table.allowsMultipleSelection = mode == .files
        table.delegate = self
        table.dataSource = self
        if mode == .files {
            table.target = self
            table.doubleAction = #selector(openRow)
        }
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        documentView = table
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func openRow() {
        if table.clickedRow >= 0, let node = table.item(atRow: table.clickedRow) as? Node {
            onOpen?(node.entry)
        }
    }
    public func selectAllRows() { table.selectAll(nil) }
    public func reset() {
        updating = true
        defer { updating = false }
        rootLoad?.cancel()
        rootLoad = nil
        if sidebarIndex != nil { for node in roots { node.discardChildren() } }
        sidebarIndex = nil
        roots = []
        directories = [:]
        previewRootLimit = Self.previewPageSize
        if mode == .preview { previewIcons.removeAll() }
        table.reloadData()
    }
    public func setSidebar(index: ArchiveIndex, page: DirectoryPage, showJunk: Bool) {
        reset()
        sidebarIndex = index
        self.showJunk = showJunk
        display(page, under: nil, offset: 0)
        if roots.count == 1, let root = roots.first, !root.children.isEmpty {
            table.expandItem(root)
        }
    }

    private func display(_ page: DirectoryPage, under parent: Node?, offset: Int) {
        updating = true
        defer { updating = false }
        var children = Array((parent?.children ?? roots).prefix(offset))
        for entry in page.entries {
            let node = Node(entry)
            // AppKit needs a child to display the disclosure triangle before expansion.
            if page.expandable.contains(entry.path) { node.children = [Node(action: .loading)] }
            children.append(node)
        }
        if page.hasNext { children.append(Node(action: .more)) }
        if let parent {
            parent.children = children
            table.reloadItem(parent, reloadChildren: true)
        } else {
            roots = children
            table.reloadData()
        }
    }

    private func loadChildren(of parent: Node?, offset: Int) {
        guard let index = sidebarIndex else { return }
        if let parent {
            guard parent.load == nil else { return }
        } else if rootLoad != nil { return }
        let path = parent?.entry.path ?? ""
        let task = Task { [weak self, weak parent, showJunk] in
            do {
                let page = try await index.directoryPage(parent: path, showJunk: showJunk, offset: offset)
                guard let self, !Task.isCancelled, self.sidebarIndex === index else { return }
                if let parent { parent.load = nil } else { self.rootLoad = nil }
                self.display(page, under: parent, offset: offset)
            } catch {
                guard let self, !Task.isCancelled, self.sidebarIndex === index else { return }
                if let parent {
                    parent.load = nil
                    parent.children = Array(parent.children.prefix(offset)) + [Node(action: .retry)]
                    self.table.reloadItem(parent, reloadChildren: true)
                } else {
                    self.rootLoad = nil
                    self.roots = Array(self.roots.prefix(offset)) + [Node(action: .retry)]
                    self.table.reloadData()
                }
            }
        }
        if let parent { parent.load = task } else { rootLoad = task }
    }

    public func outlineViewItemDidExpand(_ notification: Notification) {
        guard sidebarIndex != nil, let node = notification.userInfo?["NSObject"] as? Node,
              node.children.first?.action == .loading else { return }
        loadChildren(of: node, offset: 0)
    }

    public func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        if mode == .preview, node.previewLimit > Self.previewPageSize {
            node.previewLimit = Self.previewPageSize
            table.reloadItem(node, reloadChildren: true)
        }
        guard sidebarIndex != nil else { return }
        node.discardChildren()
        node.children = [Node(action: .loading)]
    }

    public func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let node = item as? Node, let action = node.action else { return true }
        if action == .morePreview {
            let parent = outlineView.parent(forItem: node) as? Node
            let row = outlineView.row(forItem: node)
            if let parent {
                parent.previewLimit += Self.previewPageSize
                table.reloadItem(parent, reloadChildren: true)
            } else {
                previewRootLimit += Self.previewPageSize
                table.reloadData()
            }
            if row >= 0 && row < table.numberOfRows { table.scrollRowToVisible(row) }
            return false
        }
        if action != .loading {
            let parent = outlineView.parent(forItem: node) as? Node
            let siblings = parent?.children ?? roots
            guard siblings.last === node else { return false }
            loadChildren(of: parent, offset: siblings.count - 1)
        }
        return false
    }

    public func setFiles(_ entries: [ArchiveEntry]) {
        updating = true
        defer { updating = false }
        table.deselectAll(nil)
        roots = entries.map(Node.init)
        table.reloadData()
        if !roots.isEmpty { table.scrollRowToVisible(0) }
    }
    private func directory(_ path: String) -> Node? {
        if path.isEmpty { return nil }
        if let node = directories[path] { return node }
        let e = ArchiveEntry.directory(path, id: UInt64.max - UInt64(directories.count))
        let node = Node(e)
        directories[path] = node
        if let parent = directory(e.parent) { parent.children.append(node) } else { roots.append(node) }
        return node
    }
    public func append(_ entries: [ArchiveEntry], showJunk: Bool = false) {
        updating = true
        defer { updating = false }
        let empty = roots.isEmpty
        for e in entries where showJunk || !e.junk {
            if e.folder {
                _ = directory(e.path)
            } else if mode == .preview {
                if let p = directory(e.parent) { p.children.append(Node(e)) } else { roots.append(Node(e)) }
            }
        }
        table.reloadData()
        if empty, roots.count == 1, let root = roots.first, root.entry.folder { table.expandItem(root) }
    }
    public func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let parent = item as? Node
        let count = parent?.children.count ?? roots.count
        let limit = parent?.previewLimit ?? previewRootLimit
        return mode == .preview && count > limit ? limit + 1 : count
    }
    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Node)?.children.isEmpty == false
    }
    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        let parent = item as? Node
        if mode == .preview, index == (parent?.previewLimit ?? previewRootLimit) {
            return parent?.nextPreviewPage ?? nextPreviewRootPage
        }
        return (parent?.children ?? roots)[index]
    }
    public func outlineViewSelectionDidChange(_ notification: Notification) {
        if !updating {
            onSelect?(table.selectedRowIndexes.compactMap {
                guard let node = table.item(atRow: $0) as? Node, node.action == nil else { return nil }
                return node.entry
            })
        }
    }
    public func outlineView(
        _ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
    ) {
        if let d = table.sortDescriptors.first {
            onSort?(
                ["size": ListingSort.size, "date": .date, "type": .type][d.key ?? ""] ?? .name, d.ascending)
        }
    }
    public func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any)
        -> NSView?
    {
        guard let node = item as? Node, let id = tableColumn?.identifier else { return nil }
        if let action = node.action {
            guard id == outlineView.outlineTableColumn?.identifier else { return nil }
            let message: String
            switch action {
            case .loading: message = tr("正在读取…", "Loading…")
            case .more: message = tr("显示更多文件夹…", "Show More Folders…")
            case .retry: message = tr("读取失败，点击重试", "Failed to load. Click to retry.")
            case .morePreview: message = tr("显示更多条目…", "Show More Items…")
            }
            let label = NSTextField(labelWithString: message)
            label.textColor = action == .loading ? .secondaryLabelColor : .linkColor
            return label
        }
        let e = node.entry
        let cell: NSTableCellView
        if let reused = table.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingMiddle
            label.font = .systemFont(ofSize: 13)
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            var anchor = cell.leadingAnchor
            if id.rawValue == "name" {
                let icon = NSImageView()
                icon.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(icon)
                cell.imageView = icon
                NSLayoutConstraint.activate([
                    icon.widthAnchor.constraint(equalToConstant: 18),
                    icon.heightAnchor.constraint(equalToConstant: 18),
                    icon.leadingAnchor.constraint(equalTo: anchor),
                    icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                ])
                anchor = icon.trailingAnchor
            }
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: anchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.toolTip = e.path
        switch id.rawValue {
        case "size":
            cell.textField?.stringValue = e.folder ? "—" : e.size.map(bytes) ?? "—"
            cell.textField?.alignment = .right
        case "date":
            cell.textField?.stringValue = e.modifiedDate?.formatted(date: .numeric, time: .shortened) ?? "—"
        case "type":
            cell.textField?.stringValue =
                e.folder ? tr("文件夹", "Folder") : (e.name as NSString).pathExtension.uppercased()
        default:
            cell.textField?.stringValue = (e.isEncrypted ? "🔒 " : "") + e.name
            let type: UTType =
                e.folder ? .folder : UTType(filenameExtension: (e.name as NSString).pathExtension) ?? .data
            if mode == .preview {
                // Bound the number of distinct icon assets loaded by one preview.
                let key = previewIcons.count >= 32 && previewIcons[type] == nil && !e.folder ? .data : type
                if previewIcons[key] == nil { previewIcons[key] = NSWorkspace.shared.icon(for: key) }
                cell.imageView?.image = previewIcons[key]
            } else {
                cell.imageView?.image = NSWorkspace.shared.icon(for: type)
            }
        }
        return cell
    }
}
