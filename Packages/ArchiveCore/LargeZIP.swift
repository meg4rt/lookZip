import CArchive
import Darwin
import Foundation

/// The directory cursor owns a separate descriptor. Opening the payload stream at a local
/// header preserves central-directory IDs even when the local records are in a different order.
final class LargeZIP {
    private let directory: ZIPDirectory
    private let input: FileHandle
    private let password: String?
    private var current: ZIPRecord?

    init(_ directory: ZIPDirectory, url: URL, password: String?) throws {
        self.directory = directory
        input = try FileHandle(forReadingFrom: url)
        self.password = password
    }

    func next() throws -> ArchiveEntry? {
        try Task.checkCancellation()
        current = try directory.next()
        return current?.entry
    }

    func deferredRecord() throws -> DeferredZIPRecord? {
        guard let current, current.method == 9 else { return nil }
        let offset = try directory.validateLocalHeader(current)
        return DeferredZIPRecord(record: current, dataOffset: offset)
    }

    func consume(_ entry: ArchiveEntry, buffer: inout [UInt8],
                 write: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard let record = current, record.entry.id == entry.id else { throw ArchiveIssue.changed }
        try directory.validateLocalHeader(record)
        guard record.method != 9 else { throw ArchiveIssue.helperUnavailable }
        let fd = input.fileDescriptor
        guard lseek(fd, off_t(record.offset), SEEK_SET) == record.offset,
              let stream = archive_read_new() else { throw ArchiveIssue.damaged }
        defer { archive_read_free(stream) }
        func failure() -> ArchiveIssue { Reader.issue(stream, zip: true) }
        try withArchiveLocale {
            guard archive_read_support_format_zip_streamable(stream) == 0 else { throw ArchiveIssue.unsupported }
            if let password, !password.isEmpty {
                guard archive_read_add_passphrase(stream, password) == 0 else { throw ArchiveIssue.password }
            }
            guard archive_read_open_fd(stream, fd, 65536) == 0 else { throw failure() }
            var header: OpaquePointer?
            let status = archive_read_next_header(stream, &header)
            guard status == 0 || status == -20, let header,
                archive_entry_filetype(header) == 0o100000, archive_entry_hardlink(header) == nil
            else { throw failure() }
        }
        var crc: UInt32 = 0
        try Reader.readData(stream, entry: entry, buffer: &buffer, zip: true) { bytes in
            crc = lz_crc_update(crc, bytes.baseAddress, UInt32(bytes.count))
            try write(bytes)
        }
        if let expected = record.crc, crc != expected { throw ArchiveIssue.damaged }
    }
}
