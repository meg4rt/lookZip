import CArchive
import CryptoKit
import Darwin
import Foundation

/// All parts live in a private directory until a single exclusive directory rename.
final class VolumeWriter {
    private let input: FileHandle?
    private let folder: URL
    private let request: CompressionRequest
    private let limit: Int
    private var output: FileHandle?
    private var offset = 0
    private var parts = [URL]()
    private var hashes = [SHA256.Digest]()
    private var hash = SHA256()
    private var disk: Int { parts.count - 1 }
    private var consumed = 0
    private let report: (Int, String) throws -> Void

    init(source: URL? = nil, folder: URL, request: CompressionRequest, limit: Int,
         report: @escaping (Int, String) throws -> Void) throws {
        self.input = try source.map { try FileHandle(forReadingFrom: $0) }
        self.folder = folder
        self.request = request
        try CompressionRequest.validateVolumeSize(Int64(limit), format: request.format)
        self.limit = limit
        self.report = report
    }

    private func closePart() throws {
        if let output {
            try output.close()
            self.output = nil
            hashes.append(hash.finalize())
            hash = SHA256()
        }
    }

    private func nextPart() throws {
        try Task.checkCancellation()
        try closePart()
        guard parts.count < 256 else { throw ArchiveIssue.volumeLimit }
        let n = parts.count + 1
        let base = request.destination.deletingPathExtension().lastPathComponent
        let name = request.format == .zip
            ? base + String(format: ".z%02d", n)
            : request.destination.lastPathComponent + String(format: ".%03d", n)
        let url = folder.appendingPathComponent(name)
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw errno == ENOSPC ? ArchiveIssue.capacity : ArchiveIssue.output }
        output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        parts.append(url)
        offset = 0
    }

    private func reserve(_ bytes: Int) throws {
        guard bytes <= limit else { throw ArchiveIssue.invalidVolumeSize }
        if bytes > limit - offset { try nextPart() }
    }

    private func emit(_ bytes: Data) throws {
        try Task.checkCancellation()
        guard let output, let part = parts.last, bytes.count <= limit - offset else { throw ArchiveIssue.output }
        do { try output.write(contentsOf: bytes) }
        catch {
            let e = error as NSError
            if (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError)
                || (e.domain == NSPOSIXErrorDomain && e.code == ENOSPC) { throw ArchiveIssue.capacity }
            throw ArchiveIssue.output
        }
        hash.update(data: bytes)
        offset += bytes.count
        try report(bytes.count, part.lastPathComponent)
    }

    private func read(_ n: Int) throws -> Data {
        guard n > 0, let data = try input?.read(upToCount: n), data.count == n else { throw ArchiveIssue.damaged }
        consumed += n
        return data
    }

    private func copy(to end: Int) throws {
        guard end >= consumed else { throw ArchiveIssue.damaged }
        while consumed < end {
            try Task.checkCancellation()
            if offset == limit { try nextPart() }
            try autoreleasepool {
                try emit(read(min(1 << 20, end - consumed, limit - offset)))
            }
        }
    }

    /// Rebase the local header coordinates in each central record. Never cut a header across disks.
    private func splitZIP(_ source: URL, length: Int) throws {
        let directory = try ZIPDirectory(source, .automatic)
        let headers = try ZIPDirectory(source, .automatic)
        var locations = [(disk: Int, offset: Int)]()
        try emit(Data([0x50, 0x4b, 0x07, 0x08]))
        while let record = try directory.next() {
            try autoreleasepool {
                try Task.checkCancellation()
                let dataStart = try headers.validateLocalHeader(record)
                // A data descriptor immediately follows the preceding payload.
                let descriptor = record.offset - consumed
                guard descriptor >= 0 else { throw ArchiveIssue.damaged }
                try reserve(descriptor)
                try copy(to: record.offset)
                try reserve(dataStart - record.offset)
                locations.append((disk, offset))
                try copy(to: dataStart)
                guard let size = record.entry.compressedSize,
                      size <= directory.directoryOffset - dataStart else { throw ArchiveIssue.damaged }
                try copy(to: dataStart + Int(size))
            }
        }
        guard directory.directoryOffset >= consumed else { throw ArchiveIssue.damaged }
        try reserve(directory.directoryOffset - consumed)
        try copy(to: directory.directoryOffset)
        try finishDirectory(locations, read: read, remaining: { length - consumed })
    }

    private enum Phase { case header, data, directory }
    private var phase = Phase.header
    private var locations = [(disk: Int, offset: Int)]()
    private var metadata = Data()
    private(set) var failure: Error?

    func openStream(_ writer: OpaquePointer) throws {
        try nextPart()
        try emit(Data([80,75,7,8]))
        guard archive_write_set_bytes_per_block(writer, 0) == 0,
              archive_write_open(writer, Unmanaged.passUnretained(self).toOpaque(), nil, { _, opaque, ptr, count in
                  guard let opaque, let ptr else { return -1 }
                  let sink = Unmanaged<VolumeWriter>.fromOpaque(opaque).takeUnretainedValue()
                  guard sink.failure == nil else { return -1 }
                  do {
                      try autoreleasepool { try sink.receive(Data(bytes: ptr, count: count)) }
                      return count
                  } catch { sink.failure = error; return -1 }
              }, nil) == 0 else { throw ArchiveIssue.output }
    }

    private func receive(_ bytes: Data) throws {
        try Task.checkCancellation()
        if phase != .data {
            guard metadata.count + bytes.count <= 32 << 20 else { throw ArchiveIssue.helperLimit }
            metadata.append(bytes)
            return
        }
        // With zero block buffering, libarchive emits a descriptor as one write.
        if bytes.count == 16 || bytes.count == 24 { try reserve(bytes.count) }
        var i = 0
        while i < bytes.count {
            if offset == limit { try nextPart() }
            let n = min(limit - offset, bytes.count - i, 1 << 20)
            try emit(bytes.subdata(in: i..<i+n))
            i += n
        }
    }

    func beginHeader() { phase = .header }
    func endHeader() throws {
        guard try metadata.long(0) == 0x04034b50 else { throw ArchiveIssue.damaged }
        try reserve(metadata.count)
        locations.append((disk, offset))
        try emit(metadata)
        metadata.removeAll(keepingCapacity: true)
        phase = .data
    }
    func beginDirectory() { phase = .directory }

    func finishStream() throws -> URL {
        if let failure { throw failure }
        let last = folder.appendingPathComponent(request.destination.lastPathComponent)
        if disk == 0 && offset - 4 + metadata.count <= limit {
            // No split. Remove the four reserved marker bytes in place, keeping
            // libarchive's original single-disk central directory unchanged.
            try closePart()
            let file = try FileHandle(forUpdating: parts[0])
            defer { try? file.close() }
            var pos = 0
            while pos < offset - 4 {
                try Task.checkCancellation()
                try autoreleasepool {
                    try file.seek(toOffset: UInt64(pos + 4))
                    let n = min(1 << 20, offset - 4 - pos)
                    guard let bytes = try file.read(upToCount: n), bytes.count == n else { throw ArchiveIssue.damaged }
                    try file.seek(toOffset: UInt64(pos))
                    try file.write(contentsOf: bytes)
                    pos += n
                }
            }
            try file.seek(toOffset: UInt64(pos))
            try file.write(contentsOf: metadata)
            try file.close()
        } else {
            var cursor = 0
            func read(_ n: Int) throws -> Data {
                guard n >= 0, n <= metadata.count - cursor else { throw ArchiveIssue.damaged }
                defer { cursor += n }
                return metadata.subdata(in: cursor..<cursor+n)
            }
            try finishDirectory(locations, read: read, remaining: { metadata.count - cursor })
            try closePart()
        }
        try FileManager.default.moveItem(at: parts[disk], to: last)
        parts[disk] = last
        return last
    }

    private func finishDirectory(_ locations: [(disk: Int, offset: Int)], read: (Int) throws -> Data,
                                 remaining: () -> Int) throws {
        var firstDisk = 0, firstOffset = 0, entriesOnDisk = 0
        for (i, location) in locations.enumerated() {
            try autoreleasepool {
                var record = try read(46)
                guard try record.long(0) == 0x02014b50 else { throw ArchiveIssue.damaged }
                let extra = try 46 + record.word(28)
                let end = try extra + record.word(30)
                let length = try end + record.word(32)
                record.append(try read(length - 46))
                try record.setZIPLocation(disk: location.disk, offset: location.offset, extra: extra, end: end)
                let previous = disk
                try reserve(record.count)
                if disk != previous { entriesOnDisk = 0 }
                if i == 0 { firstDisk = disk; firstOffset = offset }
                try emit(record)
                entriesOnDisk += 1
            }
        }
        let footerSize = remaining()
        guard footerSize == 22 || footerSize == 98 else { throw ArchiveIssue.damaged }
        var footer = try read(footerSize)
        let previous = disk
        try reserve(footerSize)
        if disk != previous { entriesOnDisk = 0 }
        let end = footerSize - 22
        guard try footer.long(end) == 0x06054b50 else { throw ArchiveIssue.damaged }
        if end != 0 {
            guard try footer.long(0) == 0x06064b50, try footer.long(56) == 0x07064b50 else {
                throw ArchiveIssue.damaged
            }
            footer.storeZIP(UInt32(disk), at: 16)
            footer.storeZIP(UInt32(firstDisk), at: 20)
            footer.storeZIP(UInt64(entriesOnDisk), at: 24)
            footer.storeZIP(UInt64(firstOffset), at: 48)
            footer.storeZIP(UInt32(disk), at: 60)
            footer.storeZIP(UInt64(offset), at: 64)
            footer.storeZIP(UInt32(disk + 1), at: 72)
        }
        footer.storeZIP(UInt16(disk), at: end + 4)
        footer.storeZIP(UInt16(firstDisk), at: end + 6)
        footer.storeZIP(UInt16(clamping: entriesOnDisk), at: end + 8)
        footer.storeZIP(UInt32(firstOffset), at: end + 16)
        try emit(footer)
    }

    func write(source: URL, length: Int) throws -> URL {
        defer { try? input?.close(); try? output?.close() }
        try nextPart()
        if request.format == .zip {
            try splitZIP(source, length: length)
        } else {
            try copy(to: length)
        }
        try closePart()
        if request.format == .zip {
            let last = folder.appendingPathComponent(request.destination.lastPathComponent)
            try FileManager.default.moveItem(at: parts[disk], to: last)
            parts[disk] = last
            return last
        }
        return parts[0]
    }

    func verify(_ progress: (Int, String) throws -> Void) throws {
        for (url, digest) in zip(parts, hashes) {
            try Task.checkCancellation()
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var digestCheck = SHA256()
            while try autoreleasepool(invoking: {
                try Task.checkCancellation()
                guard let data = try file.read(upToCount: 1 << 20), !data.isEmpty else { return false }
                digestCheck.update(data: data)
                try progress(data.count, url.lastPathComponent)
                return true
            }) {}
            guard digestCheck.finalize() == digest else { throw ArchiveIssue.damaged }
        }
    }
}

private extension Data {
    mutating func storeZIP<T: FixedWidthInteger>(_ value: T, at i: Int) {
        Swift.withUnsafeBytes(of: value.littleEndian) { replaceSubrange(i..<i + $0.count, with: $0) }
    }

    mutating func setZIPLocation(disk: Int, offset: Int, extra: Int, end: Int) throws {
        storeZIP(UInt16(disk), at: 34)
        if try long(42) != Int(UInt32.max) {
            storeZIP(UInt32(offset), at: 42)
            return
        }
        var i = extra
        while i + 4 <= end {
            let length = try word(i + 2)
            guard i + 4 + length <= end else { throw ArchiveIssue.damaged }
            if try word(i) == 1 {
                var field = i + 4
                if try long(24) == Int(UInt32.max) { field += 8 }
                if try long(20) == Int(UInt32.max) { field += 8 }
                guard field + 8 <= i + 4 + length else { throw ArchiveIssue.damaged }
                storeZIP(UInt64(offset), at: field)
                return
            }
            i += 4 + length
        }
        throw ArchiveIssue.damaged
    }
}

func volumeDigest(_ url: URL, progress: (Int) throws -> Void) throws -> SHA256.Digest {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var digest = SHA256()
    while try autoreleasepool(invoking: {
        try Task.checkCancellation()
        guard let block = try handle.read(upToCount: 1 << 20), !block.isEmpty else { return false }
        digest.update(data: block)
        try progress(block.count)
        return true
    }) {}
    return digest.finalize()
}
