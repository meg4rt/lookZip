import CArchive
import Darwin
import Foundation

public enum ProtectedFormat: String, Sendable, Codable {
    case zip, splitZIP
    case sevenZip = "7z"
    case rar, rar5
    case splitSevenZip = "*:r"
    var label: String {
        switch self {
        case .sevenZip, .splitSevenZip: "7z"
        case .zip, .splitZIP: "ZIP"
        case .rar, .rar5: rawValue.uppercased()
        }
    }

    static func detect(_ url: URL) throws -> Self? {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let prefix = try file.read(upToCount: 8) ?? Data()
        if prefix.starts(with: [0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c]) { return .sevenZip }
        if prefix.starts(with: [82, 97, 114, 33, 26, 7, 1, 0]) { return .rar5 }
        if prefix.starts(with: [82, 97, 114, 33, 26, 7, 0]) { return .rar }
        return nil
    }
}

/// Shared admission limits for the app's protected archive listing and writer.
public enum ProtectedCatalogLimits {
    public static let entries = 100_000
    public static func listingBytes(for format: ProtectedFormat) -> Int {
        format == .sevenZip ? 64 << 20 : 32 << 20
    }

    // LZL2 consists of an 8-byte header and a 33-byte record prefix per name.
    struct WriterBudget {
        private(set) var remaining = listingBytes(for: .sevenZip) - 8
        private(set) var count = 0

        mutating func admit(_ path: String) throws {
            guard !path.utf8.contains(10), !path.utf8.contains(13) else { throw ArchiveIssue.ambiguousMember }
            let estimate = path.utf8.count + 33
            guard count < entries, estimate <= remaining else { throw ArchiveIssue.protectedWriteLimit }
            remaining -= estimate
            count += 1
        }
    }
}

public protocol ProtectedArchiveDecoder: Sendable {
    func readDirectory(_ url: URL, format: ProtectedFormat, password: String?,
                       receive: (UnsafeRawBufferPointer) throws -> Void) throws
    func extractMembers(
        _ ids: [UInt64], from url: URL, format: ProtectedFormat, password: String?,
        size: Int64, write: (UnsafeRawBufferPointer) throws -> Void) throws
}

struct ProtectedCatalog {
    struct Item {
        let id: UInt64
        let name: String
        let type: ArchiveEntryType
        let size: Int64
        let packed: Int64?
        let date: Date?
        let encrypted: Bool
        let crc: UInt32?

        var entry: ArchiveEntry {
            ArchiveEntry(id: id, path: name, rawPath: Data(name.utf8), type: type, size: size,
                         compressedSize: packed, modifiedDate: date, isEncrypted: encrypted)
        }
    }
    let format: ProtectedFormat
    let items: [Item]

    static func open(
        _ request: ArchiveScanRequest, format: ProtectedFormat,
        decoder: any ProtectedArchiveDecoder
    ) throws -> Self {
        let parser = ProtectedListingParser(format: format)
        try decoder.readDirectory(request.url, format: format, password: request.directoryPassword) {
            try parser.feed($0)
        }
        return try parser.finish()
    }

    static func parse(_ bytes: Data, format: ProtectedFormat) throws -> Self {
        let parser = ProtectedListingParser(format: format)
        try bytes.withUnsafeBytes { try parser.feed($0) }
        return try parser.finish()
    }

    /// A solid archive may require decoding the same prefix repeatedly if every file
    /// starts a new process. Only group entries with individual CRCs to verify ordering.
    func flush(
        _ targets: [(Item, URL)], from source: URL, password: String?,
        decoder: any ProtectedArchiveDecoder,
        write: (FileHandle, UnsafeRawBufferPointer, String) throws -> Void
    ) throws {
        guard !targets.isEmpty else { return }
        var total: Int64 = 0
        for (item, _) in targets {
            guard item.size >= 0, item.size <= Int64.max - total else {
                throw ArchiveIssue.damaged
            }
            total += item.size
        }
        var index = 0
        var count: Int64 = 0
        var crc: UInt32 = 0
        var sink: FileHandle?
        defer { try? sink?.close() }

        func finishFiles() throws {
            while index < targets.count && targets[index].0.size == count {
                try Task.checkCancellation()
                let (item, url) = targets[index]
                if let expected = item.crc, crc != expected { throw ArchiveIssue.damaged }
                try sink?.close()
                sink = nil
                if let date = item.date {
                    try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
                }
                count = 0
                crc = 0
                index += 1
            }
        }

        try decoder.extractMembers(
            targets.map { $0.0.id }, from: source, format: format,
            password: password, size: total
        ) { chunk in
            var pos = 0
            while pos < chunk.count {
                try finishFiles()
                guard index < targets.count else {
                    throw ArchiveIssue.damaged
                }
                let (item, url) = targets[index]
                if sink == nil {
                    let fd = Darwin.open(url.path, O_WRONLY | O_NOFOLLOW | O_CLOEXEC)
                    guard fd >= 0 else { throw ArchiveIssue.output }
                    sink = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                }
                guard let sink else { throw ArchiveIssue.output }
                let n = min(chunk.count - pos, Int(item.size - count), 1 << 20)
                let data = UnsafeRawBufferPointer(rebasing: chunk[pos..<(pos + n)])
                count += Int64(n)
                crc = lz_crc_update(crc, data.baseAddress, UInt32(data.count))
                try write(sink, data, (item.name as NSString).lastPathComponent)
                pos += n
            }
        }
        try finishFiles()
        guard index == targets.count else { throw ArchiveIssue.damaged }
    }
}
