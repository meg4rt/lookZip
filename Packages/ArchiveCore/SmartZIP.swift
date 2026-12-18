import CArchive
import Darwin
import Foundation

struct WriteItem {
    let source: URL
    let path: String
    let directory: Bool
    let size: Int64
    let date: Date?
}

struct OversizedItem: LocalizedError {
    let name: String
    let minimum: Int64
    var errorDescription: String? {
        tr("“\(name)”需要至少 \(minimum) 字节，请增大分卷大小。",
           "“\(name)” needs at least \(minimum) bytes. Increase the volume size.")
    }
}

/// A counting sink in the first pass and a size-limited file in the second.
private final class ZIPOutput {
    let limit: Int64
    let fd: Int32
    var count: Int64 = 0
    var issue: ArchiveIssue?
    init(_ fd: Int32, limit: Int64) { self.fd = fd; self.limit = limit }
    func append(_ bytes: UnsafeRawPointer, _ n: Int) -> Int {
        guard n <= limit - count else { issue = .invalidVolumeSize; return -1 }
        if fd >= 0 {
            var i = 0
            while i < n {
                let written = Darwin.write(fd, bytes.advanced(by: i), n - i)
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else {
                    issue = errno == ENOSPC || errno == EDQUOT ? .capacity : .output
                    return -1
                }
                i += written
            }
        }
        count += Int64(n)
        return n
    }
}

struct SmartZIP {
    let request: CompressionRequest
    let manifest: InputManifest
    let limit: Int64
    let folder: URL

    func create(_ items: [WriteItem], progress: (Int, String) throws -> Void) throws -> URL {
        var sizes = [(index: Int, bytes: Int64)]()
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        for (index, item) in items.enumerated() {
            let size = try autoreleasepool {
                try write([item], to: nil, buffer: &buffer, progress: progress)
            }
            guard size <= limit else { throw OversizedItem(name: item.path, minimum: size) }
            sizes.append((index, size - 22))
        }
        try progress(0, tr("正在分组…", "Grouping…"))
        var bins = [(space: Int64, indices: [Int])]()
        for entry in sizes.sorted(by: { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.index < $1.index }) {
            try Task.checkCancellation()
            // Keep each independent ZIP within the classic entry count.
            let best = bins.indices.filter { bins[$0].space >= entry.bytes && bins[$0].indices.count < 65534 }
                .min { bins[$0].space < bins[$1].space }
            let slot = best ?? bins.count
            if best == nil {
                guard bins.count < 256 else { throw ArchiveIssue.volumeLimit }
                bins.append((limit - 22, []))
            }
            bins[slot].indices.append(entry.index)
            bins[slot].space -= entry.bytes
        }
        let base = request.destination.deletingPathExtension().lastPathComponent
        var first: URL?
        for (i, batch) in bins.enumerated() {
            let name = bins.count == 1 ? request.destination.lastPathComponent
                : base + String(format: "-%03d.zip", i + 1)
            let destination = folder.appendingPathComponent(name)
            if first == nil { first = destination }
            try autoreleasepool {
                let group = batch.indices.sorted().map { items[$0] }
                let written = try write(group, to: destination, buffer: &buffer, progress: progress)
                guard written <= limit, written == (try ArchiveSnapshot.read(destination)).size else {
                    throw ArchiveIssue.damaged
                }
                try progress(0, tr("正在校验 ", "Verifying ") + name)
                let directory = try ZIPDirectory(destination, .automatic)
                let headers = try ZIPDirectory(destination, .automatic)
                let reader = try Reader(.init(destination), password: request.password)
                for expected in group {
                    try Task.checkCancellation()
                    guard let record = try directory.next(), let entry = try reader.next(),
                          entry.path == expected.path, entry.folder == expected.directory,
                          entry.size == expected.size else { throw ArchiveIssue.damaged }
                    if request.password != nil && expected.size > 0 {
                        guard record.encryption == request.zipEncryption else { throw ArchiveIssue.damaged }
                        try headers.validateLocalHeader(record)
                    }
                    if request.verify && !entry.folder { try reader.consume(entry, buffer: &buffer) { _ in } }
                }
                guard try reader.next() == nil else { throw ArchiveIssue.damaged }
            }
        }
        guard let first else { throw ArchiveIssue.empty }
        return first
    }

    private func write(_ items: [WriteItem], to destination: URL?, buffer: inout [UInt8],
                       progress: (Int, String) throws -> Void) throws -> Int64 {
        let fd = destination.map { open($0.path, O_WRONLY | O_EXCL | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600) } ?? -1
        guard destination == nil || fd >= 0 else { throw ArchiveIssue.output }
        var openFD = fd >= 0
        defer { if openFD { close(fd) } }
        let sink = ZIPOutput(fd, limit: destination == nil ? Int64.max : limit)
        defer { withExtendedLifetime(sink) {} }
        guard let writer = archive_write_new() else { throw ArchiveIssue.output }
        defer { archive_write_free(writer) }
        guard archive_write_set_format_zip(writer) == 0,
              archive_write_set_options(writer, "zip:compression-level=\(min(9,max(1,request.level))),zip:hdrcharset=UTF-8") == 0,
              archive_write_set_bytes_per_block(writer, 0) == 0 else { throw ArchiveIssue.output }
        if let key = request.password {
            guard archive_write_set_options(writer, "zip:encryption=\(request.zipEncryption.rawValue)") == 0,
                  archive_write_set_passphrase(writer, key) == 0 else { throw ArchiveIssue.unsupported }
        }
        guard archive_write_open(writer, Unmanaged.passUnretained(sink).toOpaque(), nil, { _, opaque, data, n in
            guard let opaque, let data else { return -1 }
            return Unmanaged<ZIPOutput>.fromOpaque(opaque).takeUnretainedValue().append(data, n)
        }, nil) == 0 else { throw ArchiveIssue.output }
        for item in items {
            try Task.checkCancellation()
            let stamp = try manifest.validate(item.source, as: item.path)
            guard let entry = archive_entry_new() else { throw ArchiveIssue.output }
            defer { archive_entry_free(entry) }
            archive_entry_set_pathname_utf8(entry, item.path)
            archive_entry_set_size(entry, item.size)
            archive_entry_set_filetype(entry, item.directory ? 0o040000 : 0o100000)
            archive_entry_set_perm(entry, item.directory ? 0o755 : 0o644)
            if let date = item.date { archive_entry_set_mtime(entry, Int(date.timeIntervalSince1970), 0) }
            guard archive_write_header(writer, entry) == 0 else { throw sink.issue ?? ArchiveIssue.output }
            if !item.directory {
                let input = open(item.source.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                guard input >= 0 else { throw ArchiveIssue.changed }
                defer { close(input) }
                try stamp.validate(fileDescriptor: input)
                var left = item.size
                let label = (destination == nil ? tr("试压 ", "Measuring ") : tr("压缩 ", "Writing ")) + item.path
                while left > 0 {
                    try Task.checkCancellation()
                    let n = buffer.withUnsafeMutableBytes { Darwin.read(input, $0.baseAddress, min($0.count, Int(left))) }
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw ArchiveIssue.changed }
                    guard buffer.withUnsafeBytes({ archive_write_data(writer, $0.baseAddress, n) }) == n
                    else { throw sink.issue ?? ArchiveIssue.output }
                    left -= Int64(n)
                    try progress(n, label)
                }
                try stamp.validate(fileDescriptor: input)
            }
            guard archive_write_finish_entry(writer) == 0 else { throw sink.issue ?? ArchiveIssue.output }
        }
        guard archive_write_close(writer) == 0 else { throw sink.issue ?? ArchiveIssue.output }
        if openFD {
            openFD = false
            guard close(fd) == 0 else { throw ArchiveIssue.output }
        }
        return sink.count
    }
}
