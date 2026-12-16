import Foundation

/// Parse complete lines directly from stdout. Only the final partial line crosses a read.
final class ProtectedListingParser {
    private var pending = Data()
    private var total = 0
    private var items: [ProtectedCatalog.Item] = []
    private var names = Set<String>()
    private var fields = [String: String]()
    private var sawPrompt = false
    private let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
    private var lastDate: (String, Date?)?

    func feed(_ chunk: UnsafeRawBufferPointer) throws {
        guard chunk.count <= (8 << 20) - total else { throw ArchiveIssue.helperLimit }
        total += chunk.count
        var start = 0
        while start < chunk.count {
            try Task.checkCancellation()
            let end = chunk[start...].firstIndex(of: 10) ?? chunk.count
            let part = chunk[start..<end]
            guard part.count <= (128 << 10) - pending.count else { throw ArchiveIssue.helperLimit }
            if end == chunk.count {
                pending.append(contentsOf: part)
                return
            }
            if pending.isEmpty {
                try line(part)
            } else {
                pending.append(contentsOf: part)
                try line(pending)
                pending.removeAll(keepingCapacity: true)
            }
            start = end + 1
        }
    }

    func finish(format: ProtectedFormat) throws -> ProtectedCatalog {
        if !pending.isEmpty { try line(pending) }
        try finishItem()
        return ProtectedCatalog(format: format, items: items)
    }

    private func line<B: Collection>(_ bytes: B) throws where B.Element == UInt8 {
        if bytes.isEmpty || (bytes.count == 1 && bytes.first == 13) {
            try finishItem()
            return
        }
        guard var text = String(bytes: bytes, encoding: .utf8) else { throw ArchiveIssue.encoding }
        if text.last == "\r" { text.removeLast() }
        if items.isEmpty && fields.isEmpty && !sawPrompt && text == "Enter password:" {
            sawPrompt = true
            return
        }
        guard let sep = text.range(of: " = ") else { throw ArchiveIssue.damaged }
        let key = String(text[..<sep.lowerBound])
        guard fields.isEmpty ? key == "Path" : key != "Path", fields[key] == nil else {
            throw ArchiveIssue.ambiguousMember
        }
        guard fields.count < 128 else { throw ArchiveIssue.helperLimit }
        fields[key] = String(text[sep.upperBound...])
    }

    private func finishItem() throws {
        guard !fields.isEmpty else { return }
        defer { fields.removeAll(keepingCapacity: true) }
        guard items.count < 50_000 else { throw ArchiveIssue.helperLimit }
        guard let name = fields["Path"], let sizeText = fields["Size"],
            let size = Int64(sizeText), size >= 0, let flag = fields["Encrypted"],
            flag == "+" || flag == "-"
        else { throw ArchiveIssue.damaged }
        let path = try checkedPath(name)
        guard !path.isEmpty, name == path, !name.contains("\r") else { throw ArchiveIssue.unsafe }
        guard names.insert(name).inserted else { throw ArchiveIssue.ambiguousMember }
        let attrs = fields["Attributes"] ?? ""
        let special =
            ["Symbolic Link", "Hard Link", "Copy Link"].contains { !(fields[$0] ?? "").isEmpty }
            || fields["Alternate Stream"] == "+"
            || attrs.split(separator: " ").contains {
                $0.count >= 10 && !"d-".contains($0.first ?? "-")
            }
        let folder =
            fields["Folder"] == "+" || attrs.hasPrefix("D")
            || attrs.split(separator: " ").contains { $0.count >= 10 && $0.first == "d" }
        let crcText = fields["CRC"] ?? ""
        let crc = UInt32(crcText, radix: 16)
        guard crcText.isEmpty || (crc != nil && crcText.count == 8) else { throw ArchiveIssue.damaged }
        var date: Date?
        if let modified = fields["Modified"], !modified.isEmpty {
            let value = String(modified.prefix(19))
            if lastDate?.0 != value {
                lastDate = (value, autoreleasepool { timestamp.date(from: value) })
            }
            date = lastDate?.1
        }
        items.append(
            .init(
                id: UInt64(items.count + 1), name: name,
                type: special ? .other : (folder ? .folder : .file), size: size,
                packed: fields["Packed Size"].flatMap { Int64($0) }, date: date,
                encrypted: flag == "+", crc: crc))
    }
}
