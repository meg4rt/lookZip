import CArchive
import Foundation

enum VolumeHeader {
    // nil means the main header is encrypted and volume membership is unknown.
    static func rarFlag(_ url: URL) throws -> Bool? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 64) ?? Data()
        guard data.starts(with: [82, 97, 114, 33, 26, 7]) else { return false }
        guard data.count >= 14 else { throw ArchiveIssue.damaged }
        if data[6] == 0 {
            guard data[9] == 0x73 else { throw ArchiveIssue.damaged }
            return data[10] & 1 != 0
        }
        guard data[6] == 1, data[7] == 0 else { throw ArchiveIssue.damaged }
        var i = 12
        var end = data.count
        func vint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard i < end else { throw ArchiveIssue.damaged }
                let byte = data[i]
                i += 1
                guard shift != 63 || byte <= 1 else { throw ArchiveIssue.damaged }
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
            }
            throw ArchiveIssue.damaged
        }
        let length = try vint()
        guard length > 0, length <= 2 << 20 else { throw ArchiveIssue.damaged }
        end = min(data.count, i + Int(length))
        let type = try vint()
        if type == 4 { return nil }
        guard type == 1 else { throw ArchiveIssue.damaged }
        let flags = try vint()
        if flags & 1 != 0 { _ = try vint() }
        if flags & 2 != 0 { _ = try vint() }
        return try vint() & 1 != 0
    }

    static func checkSplitLength(_ url: URL, available: Int64) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: 32) ?? Data()
        guard data.count == 32, data.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c])
        else { throw ArchiveIssue.damaged }
        let crc = data.withUnsafeBytes { lz_crc($0.baseAddress?.advanced(by: 12), 20) }
        guard
            crc
                == data.withUnsafeBytes({
                    UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))
                })
        else { throw ArchiveIssue.damaged }
        let offset = data.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: UInt64.self))
        }
        let size = data.withUnsafeBytes {
            UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: 20, as: UInt64.self))
        }
        guard offset <= UInt64(Int64.max) - 32, size <= UInt64(Int64.max) - offset - 32
        else { throw ArchiveIssue.damaged }
        guard available >= 0, UInt64(available) >= 32 + offset + size else {
            throw ArchiveIssue.missingVolume
        }
    }
}
