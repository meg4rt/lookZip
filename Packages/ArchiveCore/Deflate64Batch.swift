import CArchive
import Darwin
import Foundation

struct DeferredZIPRecord {
    let record: ZIPRecord
    let dataOffset: Int
}

private extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        var n = value.littleEndian
        Swift.withUnsafeBytes(of: &n) { append(contentsOf: $0) }
    }
}

/// A bounded ZIP containing only selected compressed payloads. Synthetic ASCII names
/// identify records, even if the original paths collide or contain CLI metacharacters.
final class Deflate64Batch {
    private struct Item {
        let source: DeferredZIPRecord
        let target: URL
        let size: Int64
        let packed: Int64
        let crc: UInt32
    }

    private let source: URL
    private let temporary: URL
    private let decoder: any Deflate64Decoder
    private let password: String?
    private var items: [Item] = []
    private var compressed: Int64 = 0
    private var total: Int64 = 0
    var full: Bool { items.count >= 512 || compressed >= 64 << 20 || total >= 256 << 20 }

    init(source: URL, workspace: URL, decoder: any Deflate64Decoder, password: String?) {
        self.source = source
        self.temporary = workspace.appendingPathComponent("selected.zip")
        self.decoder = decoder
        self.password = password
    }

    func shouldFlush(before member: DeferredZIPRecord) -> Bool {
        guard !items.isEmpty else { return false }
        let packed = member.record.entry.compressedSize ?? 0
        let size = member.record.entry.size ?? 0
        return packed > (64 << 20) - compressed || size > (256 << 20) - total
    }

    func enqueue(_ member: DeferredZIPRecord, target: URL) throws {
        let record = member.record
        guard let size = record.entry.size, let packed = record.entry.compressedSize,
              let crc = record.crc, size >= 0, packed >= 0, packed <= Int64.max - compressed,
              size <= Int64.max - total else { throw ArchiveIssue.damaged }
        guard record.flags & 0x2040 == 0 else { throw ArchiveIssue.unsupported }
        items.append(Item(source: member, target: target, size: size, packed: packed, crc: crc))
        compressed += packed
        total += size
    }

    private func assemble() throws {
        let space = try FileManager.default.attributesOfFileSystem(forPath: temporary.deletingLastPathComponent().path)
        let available = (space[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        guard available >= compressed, available - compressed >= total else { throw ArchiveIssue.capacity }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArchiveIssue.output }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var directory = Data()
        for item in items {
            try Task.checkCancellation()
            let record = item.source.record
            let offset = try file.offset()
            let name = Data("entry-\(record.entry.id)".utf8)
            let big = max(item.size, item.packed) >= Int64(UInt32.max)
            let highOffset = offset >= UInt64(UInt32.max)
            let descriptor = record.flags & 9 == 9
            var fields = Data()
            fields.put(UInt16(big || highOffset ? 45 : 21))
            fields.put(UInt16(record.flags & (descriptor ? 15 : 7)))
            fields.put(UInt16(9))
            fields.put(record.dosTime)
            fields.put(item.crc)
            fields.put(big ? UInt32.max : UInt32(item.packed))
            fields.put(big ? UInt32.max : UInt32(item.size))
            fields.put(UInt16(name.count))
            func extra(central: Bool) -> Data {
                var body = Data()
                if big { body.put(UInt64(item.size)); body.put(UInt64(item.packed)) }
                if central && highOffset { body.put(offset) }
                var result = Data()
                if !body.isEmpty {
                    result.put(UInt16(1))
                    result.put(UInt16(body.count))
                    result.append(body)
                }
                return result
            }
            let localExtra = extra(central: false)
            var header = Data()
            header.put(UInt32(0x04034b50))
            header.append(fields)
            header.put(UInt16(localExtra.count))
            header.append(name)
            header.append(localExtra)
            try file.write(contentsOf: header)
            try input.seek(toOffset: UInt64(item.source.dataOffset))
            var left = item.packed
            while left > 0 {
                try Task.checkCancellation()
                let n: Int = try autoreleasepool {
                    guard let data = try input.read(upToCount: Int(min(left, 1 << 20))), !data.isEmpty
                    else { throw ArchiveIssue.changed }
                    try file.write(contentsOf: data)
                    return data.count
                }
                left -= Int64(n)
            }
            if descriptor {
                // Traditional encryption uses the DOS time check byte when bit 3 is set.
                var d = Data()
                d.put(UInt32(0x08074b50))
                d.put(item.crc)
                if big { d.put(UInt64(item.packed)); d.put(UInt64(item.size)) }
                else { d.put(UInt32(item.packed)); d.put(UInt32(item.size)) }
                try file.write(contentsOf: d)
            }
            let centralExtra = extra(central: true)
            directory.put(UInt32(0x02014b50))
            directory.put(UInt16(45))
            directory.append(fields)
            directory.put(UInt16(centralExtra.count))
            directory.append(Data(repeating: 0, count: 10))
            directory.put(highOffset ? UInt32.max : UInt32(offset))
            directory.append(name)
            directory.append(centralExtra)
        }
        let start = try file.offset()
        let length = UInt32(directory.count)
        if start >= UInt64(UInt32.max) {
            directory.put(UInt32(0x06064b50))
            directory.put(UInt64(44))
            directory.put(UInt16(45)); directory.put(UInt16(45))
            directory.put(UInt64(0))
            directory.put(UInt64(items.count)); directory.put(UInt64(items.count))
            directory.put(UInt64(length)); directory.put(start)
            directory.put(UInt32(0x07064b50))
            directory.put(UInt32(0)); directory.put(start + UInt64(length)); directory.put(UInt32(1))
        }
        directory.put(UInt32(0x06054b50))
        directory.put(UInt32(0))
        directory.put(UInt16(items.count)); directory.put(UInt16(items.count))
        directory.put(length); directory.put(UInt32(clamping: start)); directory.put(UInt16(0))
        try file.write(contentsOf: directory)
        try file.close()
    }

    func flush(_ write: (FileHandle, UnsafeRawBufferPointer, String) throws -> Void) throws {
        guard !items.isEmpty else { return }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try assemble()
        var index = 0
        var actual: Int64 = 0
        var crc: UInt32 = 0
        var sink: FileHandle?
        defer { try? sink?.close() }
        func completeEntries() throws {
            while index < items.count && actual == items[index].size {
                try Task.checkCancellation()
                let item = items[index]
                guard crc == item.crc else { throw ArchiveIssue.damaged }
                try sink?.close()
                sink = nil
                if let date = item.source.record.entry.modifiedDate {
                    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.target.path)
                }
                index += 1
                actual = 0
                crc = 0
            }
        }
        let encrypted = items.contains { $0.source.record.entry.isEncrypted }
        try decoder.decodeBatch(archive: temporary, password: encrypted ? password : nil, size: total) { data in
            var pos = 0
            while pos < data.count {
                try Task.checkCancellation()
                try completeEntries()
                guard index < items.count else { throw ArchiveIssue.helperLimit }
                let item = items[index]
                if sink == nil {
                    let fd = open(item.target.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ArchiveIssue.output }
                    sink = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                }
                guard let sink else { throw ArchiveIssue.output }
                let n = min(data.count - pos, Int(item.size - actual), 1 << 20)
                let part = UnsafeRawBufferPointer(rebasing: data[pos..<(pos+n)])
                crc = lz_crc_update(crc, part.baseAddress, UInt32(n))
                try write(sink, part, item.source.record.entry.name)
                pos += n
                actual += Int64(n)
            }
        }
        try completeEntries()
        guard index == items.count else { throw ArchiveIssue.damaged }
        items.removeAll(keepingCapacity: true)
        total = 0
        compressed = 0
    }
}
