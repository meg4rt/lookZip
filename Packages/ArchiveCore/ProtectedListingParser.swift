import Foundation

/// Parse complete lines directly from stdout. Only the final partial line crosses a read.
final class ProtectedListingParser {
    private let format: ProtectedFormat
    private var count = 0
    private var expected: [String: Int64]?

    init(format: ProtectedFormat) {
        self.format = format
    }

    // Consume the caller's dictionary without triggering copy-on-write. Each
    // successful lookup removes one entry, so duplicates and omissions both fail.
    convenience init(verifying input: inout [String: Int64]) {
        self.init(format: .sevenZip)
        expected = input
        input = [:]
    }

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
        guard chunk.count <= ProtectedCatalogLimits.listingBytes(for: format) - total else { throw ArchiveIssue.helperLimit }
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

    func finish() throws -> ProtectedCatalog {
        if !pending.isEmpty { try line(pending) }
        try finishItem()
        if let expected, !expected.isEmpty { throw ArchiveIssue.damaged }
        return ProtectedCatalog(format: format, items: items)
    }

    private func line<B: RandomAccessCollection>(_ bytes: B) throws where B.Element == UInt8 {
        let line = bytes.dropLast(bytes.last == 13 ? 1 : 0)
        if line.isEmpty {
            try finishItem()
            return
        }
        if count == 0 && fields.isEmpty && !sawPrompt && line.elementsEqual("Enter password:".utf8) {
            sawPrompt = true
            return
        }
        // A leading combining mark can form a grapheme with the separator's last space.
        // Field keys never contain '='. Leave all subsequent '=' bytes in the value.
        guard let equals = line.firstIndex(of: 0x3d), equals != line.startIndex else {
            throw ArchiveIssue.damaged
        }
        let left = line.index(before: equals)
        let right = line.index(after: equals)
        guard right != line.endIndex, line[left] == 0x20, line[right] == 0x20 else {
            throw ArchiveIssue.damaged
        }
        guard let key = String(bytes: line[..<left], encoding: .utf8),
              let value = String(bytes: line[line.index(after: right)...], encoding: .utf8)
        else { throw ArchiveIssue.encoding }
        guard fields.isEmpty ? key == "Path" : key != "Path", fields[key] == nil else {
            throw ArchiveIssue.ambiguousMember
        }
        guard fields.count < 128 else { throw ArchiveIssue.helperLimit }
        fields[key] = value
    }

    private func finishItem() throws {
        guard !fields.isEmpty else { return }
        defer { fields.removeAll(keepingCapacity: true) }
        guard count < ProtectedCatalogLimits.entries else { throw ArchiveIssue.helperLimit }
        guard let name = fields["Path"], let sizeText = fields["Size"],
            let size = Int64(sizeText), size >= 0, let flag = fields["Encrypted"],
            flag == "+" || flag == "-"
        else { throw ArchiveIssue.damaged }
        let path = try checkedPath(name)
        guard !path.isEmpty, name == path, !name.contains("\r") else { throw ArchiveIssue.unsafe }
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
        count += 1
        if expected != nil {
            guard !special, !folder || size == 0,
                  expected?.removeValue(forKey: name) == (folder ? -1 : size),
                  size == 0 || flag == "+" else { throw ArchiveIssue.damaged }
            return
        }
        guard names.insert(name).inserted else { throw ArchiveIssue.ambiguousMember }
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
                id: UInt64(count), name: name,
                type: special ? .other : (folder ? .folder : .file), size: size,
                packed: fields["Packed Size"].flatMap { Int64($0) }, date: date,
                encrypted: flag == "+", crc: crc))
    }
}
