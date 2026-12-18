import CArchive
import CryptoKit
import Foundation

// Never carry thread-local state across an actor suspension.
func withArchiveLocale<T>(_ body: () throws -> T) throws -> T {
    guard let previous = lz_utf8_locale_enter() else { throw ArchiveIssue.encoding }
    defer { lz_utf8_locale_leave(previous) }
    return try body()
}

// Validate byte separators before any normalization or filesystem operation.
func checkedPath(_ text: String) throws -> String {
    let bytes = text.utf8.map { $0 == 92 ? UInt8(47) : $0 }
    guard !bytes.contains(0), bytes.first != 47, bytes.count < 65536, !(bytes.count >= 2 && bytes[1] == 58)
    else { throw ArchiveIssue.unsafe }
    let parts = bytes.split(separator: 47).filter { !$0.elementsEqual([46]) }
    guard parts.count <= 256, !parts.contains(where: { $0.elementsEqual([46, 46]) }) else {
        throw ArchiveIssue.unsafe
    }
    return parts.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "/")
}
func archiveSize(_ url: URL) throws -> Int64 {
    let props = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard props.isRegularFile == true, let size = props.fileSize else { throw ArchiveIssue.unsupported }
    return Int64(size)
}
func isZIP(_ url: URL) throws -> Bool {
    let f = try FileHandle(forReadingFrom: url)
    defer { try? f.close() }
    let b = try f.read(upToCount: 4) ?? Data()
    return url.pathExtension.lowercased() == "zip" || b == Data([80, 75, 3, 4])
        || b == Data([80, 75, 5, 6]) || b == Data([80, 75, 6, 6])
}
private struct PreviewExpired: Error {}

private final class PreviewInput {
    let context: OpaquePointer
    init(seconds: Double) throws {
        guard seconds > 0 else { throw PreviewExpired() }
        guard let value = lz_preview_new(min(seconds, 86399)) else { throw ArchiveIssue.capacity }
        context = value
    }
    var expired: Bool { lz_preview_expired(context) != 0 }
    var parts: OpaquePointer?
    deinit { lz_parts_free(parts); lz_preview_free(context) }
}

final class Reader {
    private var previewInput: PreviewInput?
    private let storedHandle: OpaquePointer?
    private var handle: OpaquePointer { storedHandle! }
    private let request: ArchiveScanRequest
    private var largeZIP: LargeZIP?
    private var serial = 0, raw = false, records: [ZIPRecord] = []
    var format: String {
        if largeZIP != nil { return "ZIP" }
        let s = archive_format_name(handle).map { String(cString: $0) } ?? "Archive"
        let f = archive_filter_name(handle, 0).map { String(cString: $0) } ?? "none"
        return f == "none" ? s : (raw ? f.uppercased() : s + " · " + f)
    }
    init(_ request: ArchiveScanRequest, password: String? = nil, forceStreaming: Bool = false, remaining: Double? = nil) throws {
        self.request = request
        let joined = request.preview && request.snapshot?.isMultipart == true
        let zip = try joined ? false : isZIP(request.url)
        if zip {
            let dir = try ZIPDirectory(request.url, request.encoding)
            if dir.large || forceStreaming {
                largeZIP = try LargeZIP(dir, url: request.url, password: password)
                storedHandle = nil
                return
            }
            while let record = try dir.next() {
                try Task.checkCancellation()
                records.append(record)
            }
            if records.contains(where: { $0.method == 9 }) {
                records.removeAll(keepingCapacity: false)
                let cursor = try ZIPDirectory(request.url, request.encoding)
                largeZIP = try LargeZIP(cursor, url: request.url, password: password)
                storedHandle = nil
                return
            }
            records.sort { $0.offset < $1.offset }
        }
        let input = try remaining.map { try PreviewInput(seconds: $0) }
        previewInput = input
        if joined, let input, let snapshot = request.snapshot {
            guard let parts = lz_parts_new(input.context) else { throw ArchiveIssue.capacity }
            input.parts = parts
            for member in snapshot.volumeNames {
                let url = request.url.deletingLastPathComponent().appendingPathComponent(member)
                guard lz_parts_add(parts, url.path) == 0 else { throw ArchiveIssue.missingVolume }
            }
        }
        func open(_ raw: Bool) throws -> OpaquePointer? {
            try withArchiveLocale { try openHandle(raw) }
        }
        func openHandle(_ raw: Bool) throws -> OpaquePointer? {
            guard let r = archive_read_new() else { throw ArchiveIssue.damaged }
            archive_read_support_filter_gzip(r)
            archive_read_support_filter_bzip2(r)
            archive_read_support_filter_xz(r)
            // Enable optional filters only for matching suffixes. Never invoke a CLI fallback.
            let ext = request.url.pathExtension.lowercased()
            if ["zst", "tzst"].contains(ext) && archive_read_support_filter_zstd(r) != 0
                || ext == "lz4" && archive_read_support_filter_lz4(r) != 0
                || ext == "lzma" && archive_read_support_filter_lzma(r) != 0 {
                archive_read_free(r)
                throw ArchiveIssue.unsupported
            }
            if raw {
                archive_read_support_format_raw(r)
            } else if zip || request.snapshot?.zipVolumeFormat == .splitZIP {
                archive_read_support_format_zip_seekable(r)
                // Preserve central directory ordinals. The extraction policy handles metadata.
                guard archive_read_set_format_option(r, "zip", "mac-ext", nil) == 0 else {
                    archive_read_free(r)
                    throw ArchiveIssue.unsupported
                }
            } else {
                archive_read_support_format_tar(r)
                switch ext {
                case "cab": archive_read_support_format_cab(r)
                case "cpio": archive_read_support_format_cpio(r)
                case "xar": archive_read_support_format_xar(r)
                case "lha", "lzh": archive_read_support_format_lha(r)
                default: break
                }
                archive_read_support_format_7zip(r)
                archive_read_support_format_rar(r)
                archive_read_support_format_rar5(r)
            }
            if let password, !password.isEmpty { archive_read_add_passphrase(r, password) }
            let status = input?.parts.map { lz_parts_open(r, $0) } ?? input.map { lz_preview_open(r, $0.context, request.url.path) }
                ?? archive_read_open_filename(r, request.url.path, 65536)
            if input?.expired == true {
                archive_read_free(r)
                throw PreviewExpired()
            }
            if status == 0
                && (!raw || archive_filter_code(r, 0) > 0)
            {
                return r
            }
            archive_read_free(r)
            return nil
        }
        if let r = try open(false) {
            storedHandle = r
        } else if !zip, ["xz", "bz2", "gz", "zst", "lzma", "lz4"].contains(request.url.pathExtension.lowercased()),
            !request.url.deletingPathExtension().lastPathComponent.lowercased().hasSuffix(".tar"),
            let r = try open(true)
        {
            storedHandle = r
            raw = true
        } else {
            throw zip ? ArchiveIssue.damaged : ArchiveIssue.unsupported
        }
    }
    deinit { if let storedHandle { archive_read_free(storedHandle) } }
    func next() throws -> ArchiveEntry? {
        if let largeZIP { return try largeZIP.next() }
        return try withArchiveLocale { try readHeader() }
    }
    private func readHeader() throws -> ArchiveEntry? {
        while true {
            try Task.checkCancellation()
            var ptr: OpaquePointer?
            let rc = archive_read_next_header(handle, &ptr)
            if previewInput?.expired == true { throw PreviewExpired() }
            if rc == 1 {
                guard records.isEmpty || serial == records.count else { throw ArchiveIssue.damaged }
                return nil
            }
            guard rc == 0 || (rc == -20 && !records.isEmpty), let e = ptr else { throw failure() }
            serial += 1
            let kind = archive_entry_filetype(e)
            let type: ArchiveEntryType =
                archive_entry_hardlink(e) != nil
                ? .other : (kind == 0o040000 ? .folder : (kind == 0o100000 ? .file : .other))
            if !records.isEmpty {
                guard serial <= records.count else { throw ArchiveIssue.damaged }
                let x = records[serial - 1].entry
                guard x.type == type || x.type == .other, type != .file || archive_entry_size(e) == x.size
                else { throw ArchiveIssue.damaged }
                return x
            }
            let data: Data
            if raw {
                data = Data(request.url.deletingPathExtension().lastPathComponent.utf8)
            } else if let name = archive_entry_pathname_utf8(e) ?? archive_entry_pathname(e) {
                data = Data(bytes: name, count: strlen(name))
            } else {
                throw ArchiveIssue.encoding
            }
            let path = try checkedPath(
                request.encoding.decode(data, unicode: raw || String(data: data, encoding: .utf8) != nil))
            if path.isEmpty && type == .folder { continue }
            guard !path.isEmpty else { throw ArchiveIssue.unsafe }
            let size = archive_entry_size_is_set(e) != 0 ? archive_entry_size(e) : nil
            let date =
                archive_entry_mtime_is_set(e) != 0
                ? Date(timeIntervalSince1970: Double(archive_entry_mtime(e))) : nil
            return .init(
                id: UInt64(serial), path: path, rawPath: data, type: type, size: size, compressedSize: nil,
                modifiedDate: date, isEncrypted: archive_entry_is_encrypted(e) != 0)
        }
    }
    func failure() -> ArchiveIssue { Self.issue(handle, zip: !records.isEmpty) }
    static func issue(_ handle: OpaquePointer, zip: Bool) -> ArchiveIssue {
        let s = archive_error_string(handle).map { String(cString: $0).lowercased() } ?? ""
        // libarchive reports this capability limit as fatal without validating the solid member.
        if s == "rar solid archive support unavailable" { return .unsupportedSolidRAR }
        if s.contains("passphrase") || s.contains("password") || s.contains("encrypt") {
            return zip ? .password : .encryptedDirectory
        }
        return s.contains("unsupported") ? .unsupported : .damaged
    }
    func deferredRecord() throws -> DeferredZIPRecord? {
        try largeZIP?.deferredRecord()
    }

    func consume(_ entry: ArchiveEntry, buffer: inout [UInt8], write: (UnsafeRawBufferPointer) throws -> Void)
        throws
    {
        if let largeZIP {
            try largeZIP.consume(entry, buffer: &buffer, write: write)
            return
        }
        try Self.readData(handle, entry: entry, buffer: &buffer, zip: !records.isEmpty, write: write)
    }

    static func readData(_ handle: OpaquePointer, entry: ArchiveEntry, buffer: inout [UInt8],
                         zip: Bool, write: (UnsafeRawBufferPointer) throws -> Void) throws {
        var actual: Int64 = 0
        while true {
            try Task.checkCancellation()
            let n = buffer.withUnsafeMutableBytes { archive_read_data(handle, $0.baseAddress, $0.count) }
            if n == 0 { break }
            guard n > 0, Int64(n) <= Int64.max - actual else { throw issue(handle, zip: zip) }
            actual += Int64(n)
            if let size = entry.size, actual > size { throw ArchiveIssue.damaged }
            try buffer.withUnsafeBytes { try write(UnsafeRawBufferPointer(rebasing: $0[..<n])) }
        }
        if let size = entry.size, size != actual { throw ArchiveIssue.damaged }
    }
}

// A pull-based stream gives the indexer backpressure, even on million-entry archives.
actor ScanCursor {
    let request: ArchiveScanRequest
    private var started: Double?, summary = ArchiveSummary(), zip: ZIPDirectory?, reader: Reader?, finished = false,
        exhausted = false, first = true, cost = 0
    let helper: (any ProtectedArchiveDecoder)?
    private(set) var catalog: ProtectedCatalog?
    private var prefixDigest = SHA256()
    private func hashEntry(_ entry: ArchiveEntry, into digest: inout SHA256) {
        digest.update(data: Data(entry.path.precomposedStringWithCanonicalMapping.utf8))
        digest.update(data: Data([0, entry.folder ? 1 : 0]))
    }
    private func activateHelper(_ format: ProtectedFormat, decoder: any ProtectedArchiveDecoder) throws {
        try summary.snapshot?.validate(request.url)
        let bound = ArchiveScanRequest(request.url, encoding: request.encoding, snapshot: summary.snapshot,
                                       directoryPassword: request.directoryPassword)
        let loaded = try ProtectedCatalog.open(bound, format: format, decoder: decoder)
        guard loaded.items.count >= position else { throw ArchiveIssue.changed }
        if position > 0 {
            var digest = SHA256()
            for item in loaded.items.prefix(position) { hashEntry(item.entry, into: &digest) }
            guard digest.finalize() == prefixDigest.finalize() else { throw ArchiveIssue.ambiguousMember }
        }
        reader = nil
        catalog = loaded
        summary.format = format.label
        summary.encrypted = loaded.items.contains { $0.encrypted } || request.directoryPassword != nil
    }
    private var position = 0
    init(_ r: ArchiveScanRequest, helper: (any ProtectedArchiveDecoder)?) {
        request = r
        self.helper = r.preview ? nil : helper
    }
    func next() throws -> ArchiveScanEvent? { try autoreleasepool { try scanBatch() } }
    private func partialResult() -> ArchiveScanEvent {
        summary.partial = true
        finished = true
        return .finished(summary)
    }
    private func scanBatch() throws -> ArchiveScanEvent? {
        if finished { return nil }
        if started == nil {
            started = ProcessInfo.processInfo.systemUptime
            let snapshot = try request.snapshot ?? (helper == nil ? ArchiveSnapshot.read(request.url) : ArchiveSnapshot.archive(request.url))
            try snapshot.validate(request.url)
            summary.snapshot = snapshot
            summary.packed = try snapshot.isMultipart ? snapshot.packedBytes : archiveSize(request.url)
            if request.preview && request.seconds <= 0 { return partialResult() }
            if request.preview && request.url.pathExtension == "001"
                && ["zip","7z"].contains(request.url.deletingPathExtension().pathExtension.lowercased()) {
                do {
                    let set = try ArchiveSnapshot.archive(request.url)
                    summary.snapshot = set
                    summary.packed = try set.packedBytes
                    let joined = ArchiveScanRequest(request.url, preview: true, snapshot: set)
                    reader = try Reader(joined, remaining: request.seconds - (ProcessInfo.processInfo.systemUptime - started!))
                } catch is PreviewExpired { return partialResult() }
                catch let issue as ArchiveIssue { throw issue }
                catch { throw ArchiveIssue.volumeAccess }
            } else if request.preview && request.url.pathExtension.lowercased() == "rar",
                      try VolumeHeader.rarFlag(request.url) == true {
                // RAR volumes have their own headers and cannot be concatenated like .7z.001.
                throw ArchiveIssue.rarVolumePreview
            } else if snapshot.isMultipart {
                guard let helper else { throw ArchiveIssue.helperUnavailable }
                if let format = snapshot.zipVolumeFormat {
                    try activateHelper(format, decoder: helper)
                } else {
                    guard let kind = try ProtectedFormat.detect(request.url) else { throw ArchiveIssue.unsupported }
                    try activateHelper(kind == .sevenZip ? .splitSevenZip : kind, decoder: helper)
                }
            } else if ArchiveSnapshot.isZIPPart(request.url) {
                guard request.preview, request.url.pathExtension.lowercased().hasPrefix("z") else { throw ArchiveIssue.splitZIP }
                let last = request.url.deletingPathExtension().appendingPathExtension("zip")
                let handle = try ZIPDirectory.previewFile(last)
                let listing = try ZIPDirectory(last, request.encoding, preview: true, opened: handle)
                guard listing.previewDisks > 1 else { throw ArchiveIssue.missingVolume }
                zip = listing
                summary.format = "ZIP"
                summary.directoryOnly = true
            } else if try isZIP(request.url) {
                zip = try ZIPDirectory(request.url, request.encoding, preview: request.preview)
                summary.directoryOnly = (zip?.previewDisks ?? 1) > 1
                summary.format = "ZIP"
            } else {
                let remaining = request.seconds - (ProcessInfo.processInfo.systemUptime - started!)
                do {
                    reader = try Reader(request, remaining: request.preview ? remaining : nil)
                } catch is PreviewExpired { return partialResult() }
            }
        }
        var batch = [ArchiveEntry]()
        while !exhausted && batch.count < (first ? 200 : 500) {
            try Task.checkCancellation()
            let count = summary.files + summary.folders
            if request.preview
                && (count >= request.limit
                    || ProcessInfo.processInfo.systemUptime - started! >= request.seconds
                    || cost >= 8 * 1024 * 1024)
            {
                summary.partial = zip?.count != count
                break
            }
            let entry: ArchiveEntry?
            if let catalog {
                entry = position < catalog.items.count ? catalog.items[position].entry : nil
                position += 1
            } else if let zip {
                entry = try zip.next()?.entry
            } else {
                do {
                    let candidate = try reader?.next()
                    if let helper, candidate?.isEncrypted == true,
                       let format = try ProtectedFormat.detect(request.url) {
                        try activateHelper(format, decoder: helper)
                        continue
                    }
                    if let candidate, helper != nil {
                        hashEntry(candidate, into: &prefixDigest)
                        position += 1
                    }
                    entry = candidate
                } catch ArchiveIssue.encryptedDirectory {
                    guard let helper, let format = try ProtectedFormat.detect(request.url)
                    else { throw ArchiveIssue.encryptedDirectory }
                    guard request.directoryPassword != nil else { throw ArchiveIssue.password }
                    try activateHelper(format, decoder: helper)
                    continue
                } catch is PreviewExpired {
                    summary.partial = true
                    exhausted = true
                    break
                }
                summary.format = reader?.format ?? ""
            }
            guard let entry else {
                exhausted = true
                break
            }
            // Budget also accounts for implied directories and their path strings.
            let depth = entry.path.utf8.reduce(0) { $0 + ($1 == 47 ? 1 : 0) }
            cost += (entry.rawPath.count + 128) * (1 + depth)
            try summary.add(entry)
            batch.append(entry)
        }
        first = false
        if !batch.isEmpty { return .batch(batch) }
        finished = true
        zip = nil
        reader = nil
        try summary.snapshot?.validate(request.url)
        return .finished(summary)
    }
}
extension LibArchiveEngine {
    public func scan(request: ArchiveScanRequest) -> AsyncThrowingStream<ArchiveScanEvent, Error> {
        let cursor = ScanCursor(request, helper: protectedDecoder)
        return AsyncThrowingStream(unfolding: { try await cursor.next() })
    }
}
