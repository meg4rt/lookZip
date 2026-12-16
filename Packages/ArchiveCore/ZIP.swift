import CArchive
import Foundation

// Central directory cursor. Never materialize the entire ZIP directory for Quick Look.
extension Data {
    fileprivate func integer(_ i: Int, _ n: Int) throws -> UInt64 {
        guard i >= 0, i + n <= count else { throw ArchiveIssue.damaged }
        var v: UInt64 = 0
        for k in 0..<n { v |= UInt64(self[startIndex + i + k]) << (8 * k) }
        return v
    }
    fileprivate func word(_ i: Int) throws -> Int { Int(try integer(i, 2)) }
    fileprivate func long(_ i: Int) throws -> Int { Int(try integer(i, 4)) }
    fileprivate func wide(_ i: Int) throws -> Int {
        let v = try integer(i, 8)
        guard v <= Int.max else { throw ArchiveIssue.damaged }
        return Int(v)
    }
}
struct ZIPRecord {
    let encryption: ZIPEncryption?
    let entry: ArchiveEntry, offset: Int, method: Int, flags: Int, crc: UInt32?, dosTime: UInt32
}
final class ZIPDirectory {
    let file: FileHandle, encoding: FilenameEncoding
    private var position = 0, end = 0, cacheStart = 0, cache = Data(), sequence = 0
    private let calendar = Calendar(identifier: .gregorian)
    private(set) var count = 0
    private(set) var directoryOffset = 0
    var large: Bool { count > 4096 || end - directoryOffset > 8 << 20 }
    init(_ url: URL, _ encoding: FilenameEncoding) throws {
        self.encoding = encoding
        file = try FileHandle(forReadingFrom: url)
        let length = Int(try file.seekToEnd())
        // Some downloaders append zero padding after the EOCD and its declared comment.
        // Keep the scan bounded even for a full-length comment and a padded ZIP64 locator.
        let recordSize = 22, paddingLimit = 4096, locatorSize = 20
        let start = max(0, length - recordSize - Int(UInt16.max) - paddingLimit - locatorSize)
        guard length >= recordSize else { throw ArchiveIssue.damaged }
        let tail = try read(start, length - start)
        guard
            let i = try stride(from: tail.count - recordSize, through: 0, by: -1).first(where: { k in
                guard tail[k] == 80, try tail.long(k) == 0x0605_4b50 else { return false }
                let end = try k + recordSize + tail.word(k + 20)
                guard end <= tail.count, tail.count - end <= paddingLimit else { return false }
                return tail[end...].allSatisfy { $0 == 0 }
            })
        else { throw ArchiveIssue.damaged }
        guard try tail.long(i + 4) == 0 else { throw ArchiveIssue.unsupported }
        count = try tail.word(i + 10)
        position = try tail.long(i + 16)
        var size = try tail.long(i + 12)
        if i >= locatorSize, try tail.long(i - locatorSize) == 0x0706_4b50 {
            let off = try tail.wide(i - 12)
            guard off <= length - 56 else { throw ArchiveIssue.damaged }
            let z = try read(off, 56)
            guard try z.long(0) == 0x0606_4b50, try z.long(16) == 0, try z.long(20) == 0 else {
                throw ArchiveIssue.unsupported
            }
            count = try z.wide(32)
            size = try z.wide(40)
            position = try z.wide(48)
        }
        guard size <= start + i, position <= start + i - size, count <= size / 46 else {
            throw ArchiveIssue.damaged
        }
        directoryOffset = position
        end = position + size
    }
    private func read(_ at: Int, _ n: Int) throws -> Data {
        if at < cacheStart || at + n > cacheStart + cache.count {
            try file.seek(toOffset: UInt64(at))
            cache = try file.read(upToCount: max(65536, n)) ?? Data()
            cacheStart = at
        }
        guard at - cacheStart + n <= cache.count else { throw ArchiveIssue.damaged }
        return cache.subdata(in: at - cacheStart..<at - cacheStart + n)
    }
    func next() throws -> ZIPRecord? {
        guard sequence < count else { return nil }
        guard end - position >= 46 else { throw ArchiveIssue.damaged }
        let header = try read(position, 46)
        guard try header.long(0) == 0x0201_4b50 else { throw ArchiveIssue.damaged }
        let n = try header.word(28)
        let x = try header.word(30)
        let c = try header.word(32)
        let flags = try header.word(8)
        guard n > 0, 46 + n + x + c <= end - position else { throw ArchiveIssue.damaged }
        let raw = try read(position + 46, n)
        let extra = try read(position + 46 + n, x)
        var size = try header.long(24)
        var packed = try header.long(20)
        var offset = try header.long(42)
        var crc: UInt32? = UInt32(try header.long(16))
        let method = try header.word(10)
        var encryption: ZIPEncryption?
        if flags & 0x41 == 1 && (method == 0 || method == 8) { encryption = .zipCrypto }
        var unicode: String?
        var date: Date?
        var p = 0
        while p + 4 <= x {
            let tag = try extra.word(p)
            let len = try extra.word(p + 2)
            p += 4
            guard len <= x - p else { throw ArchiveIssue.damaged }
            let field = extra.subdata(in: p..<p + len)
            p += len
            if tag == 1 {
                var a = 0
                if size == 0xffff_ffff {
                    size = try field.wide(a)
                    a += 8
                }
                if packed == 0xffff_ffff {
                    packed = try field.wide(a)
                    a += 8
                }
                if offset == 0xffff_ffff { offset = try field.wide(a) }
            } else if tag == 0x9901, method == 99, flags & 1 != 0, len >= 7 {
                let version = try field.word(0)
                if version == 2 { crc = nil } // AE-2 uses an authentication code instead of a CRC.
                if (version == 1 || version == 2) && field[2] == 0x41 && field[3] == 0x45 && field[4] == 3 {
                    encryption = .aes256
                }
            } else if tag == 0x7075, len >= 5, field[0] == 1,
                try field.long(1) == Int(raw.withUnsafeBytes { lz_crc($0.baseAddress, UInt32(n)) })
            {
                unicode = String(data: field.dropFirst(5), encoding: .utf8)
            } else if tag == 0x5455, len >= 5, field[0] & 1 == 1 {
                date = Date(timeIntervalSince1970: Double(try field.long(1)))
            }
        }
        guard offset < position, packed <= position - offset else { throw ArchiveIssue.damaged }
        if date == nil {
            let d = try header.word(14)
            let t = try header.word(12)
            if d > 0 {
                date = calendar.date(
                    from: DateComponents(
                        year: 1980 + (d >> 9), month: (d >> 5) & 15, day: d & 31, hour: t >> 11,
                        minute: (t >> 5) & 63, second: 2 * (t & 31)))
            }
        }
        let text = try unicode ?? encoding.decode(raw, unicode: flags & 2048 != 0)
        let mode = try header.word(40) & 0xf000
        let kind: ArchiveEntryType =
            mode != 0 && mode != 0x4000 && mode != 0x8000
            ? .other : (text.hasSuffix("/") || mode == 0x4000 ? .folder : .file)
        let path = try checkedPath(text)
        guard !path.isEmpty || kind == .folder else { throw ArchiveIssue.unsafe }
        position += 46 + n + x + c
        sequence += 1
        return .init(
            encryption: encryption,
            entry: .init(
                id: UInt64(sequence), path: path, rawPath: raw, type: kind, size: Int64(size),
                compressedSize: Int64(packed), modifiedDate: date, isEncrypted: flags & 1 != 0),
            offset: offset, method: method, flags: flags, crc: crc, dosTime: UInt32(try header.long(12)))
    }

    @discardableResult func validateLocalHeader(_ record: ZIPRecord) throws -> Int {
        let start = record.offset
        guard directoryOffset - start >= 30 else { throw ArchiveIssue.damaged }
        let local = try read(start, 30)
        let n = try local.word(26)
        let extra = try local.word(28)
        let space = directoryOffset - start - 30 - n - extra
        guard try local.long(0) == 0x0403_4b50, try local.word(8) == record.method,
            try local.word(6) & 9 == record.flags & 9, let packed = record.entry.compressedSize,
            space >= packed, n == record.entry.rawPath.count,
            try read(start + 30, n) == record.entry.rawPath
        else { throw ArchiveIssue.damaged }
        return start + 30 + n + extra
    }
}
