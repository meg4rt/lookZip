import AppKit
import ArchiveCore
import UniformTypeIdentifiers

public func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
public func describe(_ summary: ArchiveSummary) -> String {
    var fields = [
        summary.format, tr("\(summary.files) 个文件", "\(summary.files) files"),
        tr("\(summary.folders) 个文件夹", "\(summary.folders) folders"), bytes(summary.packed),
    ]
    if !summary.partial && !summary.unknown && summary.bytes > 0 {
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
        init(_ entry: ArchiveEntry) { self.entry = entry }
    }
    private var roots = [Node](), directories = [String: Node]()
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
        roots = []
        directories = [:]
        table.reloadData()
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
        (item as? Node)?.children.count ?? roots.count
    }
    public func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? Node)?.children.isEmpty == false
    }
    public func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? Node)?.children ?? roots)[index]
    }
    public func outlineViewSelectionDidChange(_ notification: Notification) {
        if !updating {
            onSelect?(table.selectedRowIndexes.compactMap { (table.item(atRow: $0) as? Node)?.entry })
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
            cell.imageView?.image = NSWorkspace.shared.icon(for: type)
        }
        return cell
    }
}
