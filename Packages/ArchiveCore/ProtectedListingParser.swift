import Foundation

/// LZL2 is little endian. Keep only an incomplete record between pipe reads.
final class ProtectedListingParser {
    private let format: ProtectedFormat
    private var expected: Int?
    private var pending = Data()
    private var total = 0
    private var items = [ProtectedCatalog.Item]()

    init(format: ProtectedFormat) { self.format = format }

    func feed(_ chunk: UnsafeRawBufferPointer) throws {
        guard chunk.count <= ProtectedCatalogLimits.listingBytes(for: format) - total else {
            throw ArchiveIssue.helperLimit
        }
        total += chunk.count
        pending.append(contentsOf: chunk)
        var offset = 0
        try pending.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func read<T: FixedWidthInteger>(_ delta: Int, _: T.Type) -> T {
                T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + delta, as: T.self))
            }
            if expected == nil {
                guard bytes.count >= 8 else { return }
                guard read(0, UInt32.self) == 0x324c5a4c else { throw ArchiveIssue.damaged }
                let count = Int(read(4, UInt32.self))
                guard count <= ProtectedCatalogLimits.entries else { throw ArchiveIssue.helperLimit }
                expected = count
                offset = 8
            }
            while bytes.count - offset >= 33 {
                try Task.checkCancellation()
                guard let expected, items.count < expected else { throw ArchiveIssue.damaged }
                let length = Int(read(0, UInt32.self))
                guard (1...65535).contains(length) else { throw ArchiveIssue.damaged }
                guard bytes.count - offset >= 33 + length else { break }
                let flags = bytes[offset + 4]
                guard flags < 16, flags & 3 != 3 else { throw ArchiveIssue.damaged }
                let type: ArchiveEntryType = flags & 3 == 2 ? .other : flags & 3 == 1 ? .folder : .file
                let size = read(5, Int64.self), packed = read(13, Int64.self)
                guard size >= 0, packed >= -1, type != .folder || size == 0 else { throw ArchiveIssue.damaged }
                let ticks = read(21, UInt64.self)
                let date = ticks == 0 ? nil : Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600)
                let end = offset + 33 + length
                guard let path = String(bytes: bytes[(offset+33)..<end], encoding: .utf8) else {
                    throw ArchiveIssue.encoding
                }
                guard try checkedPath(path) == path else { throw ArchiveIssue.unsafe }
                items.append(.init(id: UInt64(items.count + 1), name: path, type: type, size: size,
                    packed: packed < 0 ? nil : packed, date: date, encrypted: flags & 4 != 0,
                    crc: flags & 8 != 0 ? read(29, UInt32.self) : nil))
                offset = end
            }
        }
        if offset > 0 { pending.removeFirst(offset) }
    }

    func finish() throws -> ProtectedCatalog {
        guard pending.isEmpty, expected == items.count else { throw ArchiveIssue.damaged }
        return ProtectedCatalog(format: format, items: items)
    }
}
