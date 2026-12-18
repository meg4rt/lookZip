import CArchive
import Foundation

private actor Slots {
    private var active = 0
    private let limit: Int
    private var queue = [UUID]()
    init(_ limit: Int) { self.limit = limit }
    func run(_ operation: @Sendable () async throws -> ArchiveResult) async throws -> ArchiveResult {
        let id = UUID()
        queue.append(id)
        do {
            while active >= limit || queue.first != id { try await Task.sleep(for: .milliseconds(50)) }
            try Task.checkCancellation()
        } catch {
            queue.removeAll { $0 == id }
            throw error
        }
        queue.removeFirst()
        active += 1
        defer { active -= 1 }
        return try await operation()
    }
}
private let writers = Slots(1)
private let extractors = Slots(2)
private struct Meter {
    let start = ProcessInfo.processInfo.systemUptime, total: Int64?, notify: ProgressHandler
    var value: Int64 = 0, last: Double = 0
    mutating func update(_ amount: Int, _ name: String, force: Bool = false) throws {
        try Task.checkCancellation()
        guard amount <= Int64.max - value else { throw ArchiveIssue.damaged }
        value += Int64(amount)
        let now = ProcessInfo.processInfo.systemUptime
        if force || now - last >= 0.1 {
            last = now
            notify(
                .init(name: name, bytes: value, total: total, rate: Double(value) / max(0.001, now - start)))
        }
    }
}
private func freeSpace(_ url: URL) throws -> Int64 {
    let a = try FileManager.default.attributesOfFileSystem(forPath: url.path)
    guard let n = a[.systemFreeSize] as? NSNumber else { throw ArchiveIssue.capacity }
    return n.int64Value
}
private func numbered(_ name: String, _ n: Int, folder: Bool) -> String {
    if n == 1 { return name }
    let ext = (name as NSString).pathExtension
    if folder || ext.isEmpty { return "\(name) \(n)" }
    return "\((name as NSString).deletingPathExtension) \(n).\(ext)"
}
// Private sibling staging, then a single exclusive rename. The destination is never removed.
final class Workspace {
    let folder: URL
    private let journal: URL
    private let ownerFD: Int32
    static var records: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("LookZip/Transactions", isDirectory: true)
    }
    init(_ parent: URL, records: URL? = Workspace.records) throws {
        guard let records else { throw ArchiveIssue.output }
        let token = UUID().uuidString
        folder = parent.appendingPathComponent(".lookzip-" + token, isDirectory: true)
        journal = records.appendingPathComponent(token)
        guard mkdir(folder.path, 0o700) == 0 else { throw ArchiveIssue.output }
        // Do not write any payload until the locked stage is discoverable after a crash.
        var fd: Int32 = -1
        do {
            let marker = folder.appendingPathComponent("owner")
            try Data(token.utf8).write(to: marker, options: .withoutOverwriting)
            fd = open(marker.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ArchiveIssue.output }
            try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
            try Data(folder.path.utf8).write(to: journal, options: .atomic)
            ownerFD = fd
        } catch {
            try? FileManager.default.removeItem(at: folder)
            if fd >= 0 { close(fd) }
            throw ArchiveIssue.output
        }
    }
    deinit {
        // Keep the journal for another cleanup attempt if the stage is still present.
        if (try? FileManager.default.removeItem(at: folder)) != nil {
            try? FileManager.default.removeItem(at: journal)
        }
        close(ownerFD)
    }
    func commit(_ payload: URL, name: String, directory: Bool, skipExisting: Bool = false) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw ArchiveIssue.unsafe }
        var n = 1
        while true {
            try Task.checkCancellation()
            let dest = folder.deletingLastPathComponent().appendingPathComponent(
                numbered(name, n, folder: directory), isDirectory: directory)
            let rc = lz_commit(payload.path, dest.path)
            if rc == 0 { return dest }
            guard rc == EEXIST else { throw ArchiveIssue.output }
            if skipExisting { throw ArchiveIssue.conflict }
            n += 1
        }
    }
}
extension LibArchiveEngine {
    public static func cleanAbandonedTasks() {
        guard let records = Workspace.records else { return }
        cleanAbandonedTasks(in: records)
    }
    static func cleanAbandonedTasks(in records: URL) {
        let fm = FileManager.default
        for file in (try? fm.contentsOfDirectory(at: records, includingPropertiesForKeys: nil))
            ?? []
        {
            let id = file.lastPathComponent
            guard UUID(uuidString: id) != nil, let path = try? String(contentsOf: file, encoding: .utf8)
            else { continue }
            let folder = URL(fileURLWithPath: path)
            guard folder.lastPathComponent == ".lookzip-" + id,
                (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                (try? String(contentsOf: folder.appendingPathComponent("owner"), encoding: .utf8)) == id
            else { continue }
            let fd = open(folder.appendingPathComponent("owner").path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { continue }
            if (try? fm.removeItem(at: folder)) != nil { try? fm.removeItem(at: file) }
        }
    }
    public func extract(request r: ExtractionRequest, progress: @escaping ProgressHandler = { _ in })
        async throws -> ArchiveResult
    {
        try await extractors.run { try await self.unpack(r, progress) }
    }
    private func unpack(_ r: ExtractionRequest, _ progress: @escaping ProgressHandler) async throws
        -> ArchiveResult
    {
        let source = r.source.url
        let original = try r.source.snapshot ?? (protectedDecoder == nil ? ArchiveSnapshot.read(source) : ArchiveSnapshot.archive(source))
        try original.validate(source)
        let packed = try original.packedBytes
        var report = ArchiveSummary()
        var matches = 0
        let scanRequest = ArchiveScanRequest(source, encoding: r.source.encoding, snapshot: original,
                                             directoryPassword: r.password)
        let cursor = ScanCursor(scanRequest, helper: protectedDecoder)
        while let event = try await cursor.next() {
            if case .batch(let batch) = event {
                for e in batch where r.includes(e) {
                    try report.add(e)
                    matches += 1
                }
            }
        }
        let catalog = await cursor.catalog
        if matches == 0 && r.ids != nil { throw ArchiveIssue.invalidSelection }
        if report.encrypted, catalog == nil, try !isZIP(source) { throw ArchiveIssue.unsupported }
        if report.encrypted && (r.password ?? "").isEmpty { throw ArchiveIssue.password }
        let threshold: Int64 = 20 * 1024 * 1024 * 1024
        if !r.allowLarge
            && (report.bytes > threshold
                || (report.bytes > 100 * 1024 * 1024 && report.bytes / max(packed, 1) > 500))
        {
            throw ArchiveIssue.excessive
        }
        guard try freeSpace(r.destination) >= report.bytes else { throw ArchiveIssue.capacity }
        return try autoreleasepool {
            try extractEntries(
                r, progress, source: source, original: original, report: report,
                expected: matches, threshold: threshold, catalog: catalog)
        }
    }
    private func extractEntries(
        _ r: ExtractionRequest, _ progress: @escaping ProgressHandler, source: URL,
        original: ArchiveSnapshot, report: ArchiveSummary, expected: Int, threshold: Int64, catalog: ProtectedCatalog?
    ) throws -> ArchiveResult {
        var matches = expected
        let work = try Workspace(r.destination)
        let payload = work.folder.appendingPathComponent("result", isDirectory: true)
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: false)
        try original.validate(source)
        let reader = catalog == nil ? try Reader(r.source, password: r.password) : nil
        var position = 0
        func nextEntry() throws -> ArchiveEntry? {
            guard let catalog else { return try reader?.next() }
            try Task.checkCancellation()
            guard position < catalog.items.count else { return nil }
            defer { position += 1 }
            return catalog.items[position].entry
        }
        let pending = deflate64.map {
            Deflate64Batch(source: source, workspace: work.folder, decoder: $0, password: r.password)
        }
        var meter = Meter(total: report.unknown ? nil : report.bytes, notify: progress)
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        var skipped = 0
        var renamed = 0
        var checkAt: Int64 = 0
        func write(_ file: FileHandle, _ part: UnsafeRawBufferPointer, _ name: String) throws {
            try meter.update(part.count, name)
            if !r.allowLarge && meter.value > threshold { throw ArchiveIssue.excessive }
            if meter.value >= checkAt {
                guard try freeSpace(payload) >= Int64(part.count) else { throw ArchiveIssue.capacity }
                checkAt = meter.value &+ (8 << 20)
            }
            try file.write(contentsOf: part)
        }
        var targets: [(ProtectedCatalog.Item, URL)] = []
        var argumentBytes = 0
        func flushTargets() throws {
            guard !targets.isEmpty else { return }
            guard let catalog, let protectedDecoder else { throw ArchiveIssue.helperUnavailable }
            try catalog.flush(targets, from: source, password: r.password, decoder: protectedDecoder, write: write)
            targets.removeAll(keepingCapacity: true)
            argumentBytes = 0
        }
        while let entry = try autoreleasepool(invoking: { try nextEntry() }) {
            guard r.includes(entry) else { continue }
            matches -= 1
            guard entry.type != .other else {
                skipped += 1
                continue
            }
            let path = try checkedPath(entry.path)
            if path.isEmpty && entry.folder { continue }
            guard !path.isEmpty else { throw ArchiveIssue.unsafe }
            try autoreleasepool {
                var target = payload.appendingPathComponent(path)
                if entry.folder {
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                    return
                }
                let parent = target.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
                var n = 1
                var fd: Int32
                repeat {
                    target = parent.appendingPathComponent(numbered(entry.name, n, folder: false))
                    fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
                    if fd < 0 {
                        guard errno == EEXIST else { throw ArchiveIssue.output }
                        try Task.checkCancellation()
                    }
                    n += 1
                } while fd < 0
                if n > 2 { renamed += 1 }
                let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                if let catalog {
                    try file.close()
                    let item = catalog.items[position - 1]
                    let cost = item.name.utf8.count + 1
                    // Empty entries consume no bytes, so they cannot shift a batch boundary.
                    // Keep nonempty entries without a CRC isolated.
                    let isolate = item.crc == nil && item.size > 0
                    if isolate || targets.count >= 256 || argumentBytes + cost > 64 << 10 {
                        try flushTargets()
                    }
                    targets.append((item, target))
                    argumentBytes += cost
                    if isolate { try flushTargets() }
                    return
                } else if let reader, let member = try reader.deferredRecord() {
                    try file.close()
                    guard let pending else { throw ArchiveIssue.helperUnavailable }
                    if pending.shouldFlush(before: member) { try pending.flush(write) }
                    try pending.enqueue(member, target: target)
                    if pending.full { try pending.flush(write) }
                    return
                } else if let reader {
                    try reader.consume(entry, buffer: &buffer) { try write(file, $0, entry.name) }
                } else { throw ArchiveIssue.changed }
                try file.close()
                if let date = entry.modifiedDate {
                    try? FileManager.default.setAttributes(
                        [.modificationDate: date], ofItemAtPath: target.path)
                }
            }
        }
        try flushTargets()
        try pending?.flush(write)
        guard matches == 0 else { throw ArchiveIssue.changed }
        var stem = source.deletingPathExtension()
        if original.isMultipart {
            if catalog?.format == .splitSevenZip || catalog?.format == .splitZIP { stem.deletePathExtension() }
            else if catalog?.format != .zip && stem.pathExtension.lowercased().hasPrefix("part") { stem.deletePathExtension() }
        }
        if stem.pathExtension.lowercased() == "tar" { stem.deletePathExtension() }
        try meter.update(0, "", force: true)
        try original.validate(source)
        var item = payload
        var name = stem.lastPathComponent
        var isDirectory = true
        if r.strategy == .smart || r.filterJunk {
            // Treat enumeration errors as failures. Never publish just the first item
            // when the rest of the directory could not be inspected.
            var enumerationError: Error?
            guard let children = FileManager.default.enumerator(at: payload, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants], errorHandler: { _, error in
                    enumerationError = error
                    return false
                }) else { throw ArchiveIssue.output }
            let first = children.nextObject() as? URL
            let second = children.nextObject()
            if let enumerationError { throw enumerationError }
            guard let first else { throw ArchiveIssue.noExtractableItems }
            if r.strategy == .smart && second == nil {
                item = first
                name = first.lastPathComponent
                isDirectory = try first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
            }
        }
        let result = try work.commit(item, name: name, directory: isDirectory, skipExisting: r.skipExisting)
        return .init(url: result, skipped: skipped, renamed: renamed)
    }
    public func create(request r: CompressionRequest, progress: @escaping ProgressHandler = { _ in })
        async throws -> ArchiveResult
    {
        try await writers.run { try await self.runWriter(r, progress) }
    }
    private func runWriter(_ r: CompressionRequest, _ progress: @escaping ProgressHandler) async throws
        -> ArchiveResult
    {
        try autoreleasepool { try withArchiveLocale { try pack(r, progress) } }
    }
    private func pack(_ r: CompressionRequest, _ progress: @escaping ProgressHandler) throws -> ArchiveResult
    {
        if r.windowsSFX && (r.format != .sevenZip || r.volumeSize != nil || r.smartVolumes) {
            throw ArchiveIssue.unsupported
        }
        if !r.format.supportsEncryption {
            guard r.password == nil, r.volumeSize == nil, !r.smartVolumes,
                  r.destination.lastPathComponent.lowercased().hasSuffix("." + r.format.rawValue) else {
                throw ArchiveIssue.unsupported
            }
            if r.format.singleStream {
                guard r.files.count == 1, try ArchiveSnapshot.read(r.files[0], follow: false).isRegular else {
                    throw ArchiveIssue.invalidSelection
                }
            }
        }
        if let password = r.password { try CompressionRequest.validatePassword(password) }
        if r.format == .sevenZip {
            guard sevenZipWriter != nil else { throw ArchiveIssue.helperUnavailable }
            guard r.destination.pathExtension.lowercased() == (r.windowsSFX ? "exe" : "7z") else { throw ArchiveIssue.output }
        }
        if let limit = r.volumeSize {
            try CompressionRequest.validateVolumeSize(limit, format: r.format)
            guard r.destination.pathExtension.lowercased() == r.format.rawValue else { throw ArchiveIssue.output }
        }
        let dir = r.destination.deletingLastPathComponent()
        let work = try Workspace(dir)
        let tmp = work.folder.appendingPathComponent("archive." + r.format.rawValue)
        var total: Int64 = 0
        var count = 0
        var skipped = 0
        var renamed = 0
        func walk(_ body: (URL, String, Bool, Int64, Date?) throws -> Void) throws {
            var used = Set<String>()
            func visit(_ url: URL, _ path: String, _ depth: Int) throws {
                try Task.checkCancellation()
                guard depth <= 256 else { throw ArchiveIssue.unsafe }
                if (r.filter && ArchiveEntry.junk(path))
                    || url.lastPathComponent == work.folder.lastPathComponent
                {
                    return
                }
                // A retried request can carry cached sizes from a previous transaction.
                var fresh = url
                fresh.removeAllCachedResourceValues()
                let v = try fresh.resourceValues(forKeys: [
                    .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
                    .contentModificationDateKey,
                ])
                if v.isSymbolicLink == true || (v.isRegularFile != true && v.isDirectory != true) {
                    skipped += 1
                    return
                }
                let folder = v.isDirectory == true
                guard try checkedPath(path) == path else { throw ArchiveIssue.unsafe }
                try autoreleasepool {
                    try body(
                        url, path, folder, folder ? 0 : Int64(v.fileSize ?? 0), v.contentModificationDate)
                }
                if folder {
                    for child in try FileManager.default.contentsOfDirectory(
                        at: url, includingPropertiesForKeys: nil)
                    { try visit(child, path + "/" + child.lastPathComponent, depth + 1) }
                }
            }
            for file in r.files {
                var name = file.lastPathComponent
                var n = 1
                while !used.insert(name.lowercased()).inserted {
                    n += 1
                    name = numbered(file.lastPathComponent, n, folder: file.hasDirectoryPath)
                }
                if n > 1 { renamed += 1 }
                try visit(file, name, 0)
            }
        }
        // Freeze the input manifest before opening the writer. Keep the original URL
        // so that an atomic replacement after the last read is also detected.
        let inputs = InputManifest()
        let parts = work.folder.appendingPathComponent("parts", isDirectory: true)
        if r.volumeSize != nil {
            try FileManager.default.createDirectory(at: parts, withIntermediateDirectories: false)
        }
        func publish(_ entry: URL, zipWriter: VolumeWriter? = nil) throws -> ArchiveResult {
            try Task.checkCancellation()
            let snapshot = try ArchiveSnapshot.archive(entry)
            if !snapshot.isMultipart {
                try inputs.validateAll()
                return .init(url: try work.commit(entry, name: r.destination.lastPathComponent, directory: false),
                             skipped: skipped, renamed: renamed)
            }
            guard let protectedDecoder else { throw ArchiveIssue.helperUnavailable }
            let totalBytes = try snapshot.packedBytes
            var checking = Meter(total: totalBytes, notify: progress)
            let format: ProtectedFormat = r.format == .zip ? .zip : .splitSevenZip
            let catalog = try ProtectedCatalog.open(.init(entry, directoryPassword: r.password),
                                                     format: format, decoder: protectedDecoder)
            guard catalog.items.count == count else { throw ArchiveIssue.damaged }
            if r.format == .zip {
                let files = catalog.items.filter { $0.type == .file }
                guard files.allSatisfy({ $0.size == 0 || $0.encrypted == (r.password != nil) }) else {
                    throw ArchiveIssue.damaged
                }
                if r.verify && !files.isEmpty {
                    try protectedDecoder.extractMembers(files.map(\.id), from: entry, format: .zip,
                        password: r.password, size: total) { _ in try Task.checkCancellation() }
                }
            }
            if let zipWriter {
                try zipWriter.verify { n, part in
                    try checking.update(n, tr("正在校验分卷 ", "Verifying volume ") + part)
                }
            } else {
                try verifyNumberedParts(snapshot.volumeNames, in: parts) { n, part in
                    try checking.update(n, tr("正在校验分卷 ", "Verifying volume ") + part)
                }
            }
            guard checking.value == totalBytes else { throw ArchiveIssue.damaged }
            try snapshot.validate(entry)
            try checking.update(0, tr("分卷校验完成", "Volumes verified"), force: true)
            try inputs.validateAll()
            let name = r.destination.deletingPathExtension().lastPathComponent
            let group = try work.commit(parts, name: name, directory: true)
            return .init(url: group.appendingPathComponent(entry.lastPathComponent), skipped: skipped, renamed: renamed)
        }
        func verifyNumberedParts(_ names: [String], in folder: URL, update: (Int, String) throws -> Void) throws {
            for part in names {
                let url = folder.appendingPathComponent(part)
                let digest = try volumeDigest(url) { n in try update(n, part) }
                guard try volumeDigest(url, progress: { _ in }) == digest else { throw ArchiveIssue.damaged }
            }
        }
        var smartItems = [WriteItem]()
        var manifest = SevenZipManifest(encrypted: r.password != nil)
        if r.format == .sevenZip {
            progress(.init(name: tr("正在检查文件…", "Checking files…"), bytes: 0, total: nil, rate: 0))
        }
        try walk { url, path, folder, n, date in
            if r.smartVolumes {
                smartItems.append(WriteItem(source: url, path: path, directory: folder, size: n, date: date))
            }
            let stamp = try ArchiveSnapshot.read(url, follow: false)
            guard folder || stamp.size == n else { throw ArchiveIssue.changed }
            try inputs.record(url, as: path, stamp: stamp)
            if r.format == .sevenZip {
                try manifest.append(url, path: path, folder: folder, size: n, stamp: stamp)
            }
            guard n <= Int64.max - total else { throw ArchiveIssue.capacity }
            total += n
            count += 1
        }
        guard count > 0 else { throw ArchiveIssue.empty }
        if r.password != nil && !r.encryptFilenames && total == 0 { throw ArchiveIssue.nothingToEncrypt }
        if r.smartVolumes {
            guard let limit = r.volumeSize, r.format == .zip else { throw ArchiveIssue.invalidVolumeSize }
            guard total <= Int64.max / 2 else { throw ArchiveIssue.capacity }
            var meter = Meter(total: total * 2, notify: progress)
            let output = try SmartZIP(request: r, manifest: inputs, limit: limit, folder: parts).create(smartItems) { n, label in
                try meter.update(n, label, force: n == 0)
            }
            try inputs.validateAll()
            let single = output.lastPathComponent == r.destination.lastPathComponent
            let name = single ? output.lastPathComponent : r.destination.deletingPathExtension().lastPathComponent
            let url = try work.commit(single ? output : parts, name: name, directory: !single)
            return .init(url: single ? url : url.appendingPathComponent(output.lastPathComponent), skipped: skipped, renamed: renamed)
        }
        if r.format == .sevenZip, let sevenZipWriter {
            guard try freeSpace(dir) > 0 else { throw ArchiveIssue.capacity }
            var phase: SevenZipPhase?
            var meter = Meter(total: total, notify: progress)
            let base = r.volumeSize == nil ? tmp : parts.appendingPathComponent(r.destination.lastPathComponent)
            if r.volumeSize != nil {
                try meter.update(0, tr("正在分卷 ", "Splitting ") + base.lastPathComponent, force: true)
                try Task.checkCancellation()
            }
            try sevenZipWriter.createArchive(manifest, to: base, volumeSize: r.volumeSize, windowsSFX: r.windowsSFX, level: r.level, password: r.password,
                                             encryptFilenames: r.encryptFilenames, verify: r.verify) { next, bytes in
                let changed = phase != next
                if changed {
                    phase = next
                    meter = Meter(total: total > 0 && (next == .writing || r.verify) ? total : nil, notify: progress)
                }
                guard bytes >= meter.value, bytes <= total else { throw ArchiveIssue.helperFailure }
                let label = next == .writing ? tr("正在创建 7z…", "Creating 7z…") : tr("正在校验…", "Verifying…")
                try meter.update(Int(bytes - meter.value), label, force: changed || bytes == total)
                try Task.checkCancellation()
            }
            // The writer reopens the output and checks every name, size, type and encryption flag.
            var entry = r.volumeSize == nil ? tmp : base.appendingPathExtension("001")
            if r.volumeSize != nil && !FileManager.default.fileExists(atPath: base.appendingPathExtension("002").path) {
                try FileManager.default.moveItem(at: entry, to: tmp)
                entry = tmp
            }
            if !r.windowsSFX, try ProtectedFormat.detect(entry) != .sevenZip { throw ArchiveIssue.damaged }
            return try publish(entry)
        }

        skipped = 0
        renamed = 0
        var meter = Meter(total: total, notify: progress)
        var written = 0
        var buffer = [UInt8](repeating: 0, count: 1 << 20)
        func streamInput(_ url: URL, _ path: String, _ size: Int64, _ stamp: ArchiveSnapshot,
                         emit: (UnsafeRawBufferPointer) throws -> Void) throws {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
            guard fd >= 0 else { throw ArchiveIssue.changed }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            try stamp.validate(fileDescriptor: fd)
            var left = size
            while true {
                try Task.checkCancellation()
                let bytes = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
                if bytes < 0 && errno == EINTR { continue }
                if bytes == 0 { break }
                guard bytes > 0, left >= bytes else { throw ArchiveIssue.changed }
                try buffer.withUnsafeBytes { try emit(UnsafeRawBufferPointer(rebasing: $0[..<bytes])) }
                left -= Int64(bytes)
                try meter.update(bytes, path)
            }
            guard left == 0 else { throw ArchiveIssue.changed }
            try stamp.validate(fileDescriptor: fd)
        }

        // Own the descriptor even if libarchive enters a fatal state and skips its close callback.
        let split = try r.volumeSize.map { limit in
            try VolumeWriter(folder: parts, request: r, limit: Int(limit)) { _, _ in }
        }
        let outputFD = split != nil ? -1 : open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard split != nil || outputFD >= 0 else { throw ArchiveIssue.output }
        var descriptorOpen = outputFD >= 0
        defer { if descriptorOpen { _ = close(outputFD) } }
        guard let writer = archive_write_new() else { throw ArchiveIssue.output }
        var needsClose = false
        defer {
            // Finish the active deflater on cancellation. The workspace discards this output.
            // Cleanup must not replace the original cancellation or I/O error.
            if needsClose { _ = archive_write_close(writer) }
            archive_write_free(writer)
        }
        if r.format == .zip {
            guard archive_write_set_format_zip(writer) == 0,
                archive_write_set_options(writer, "zip:compression-level=\(min(9,max(1,r.level))),zip:hdrcharset=UTF-8") == 0
            else { throw ArchiveIssue.output }
        } else {
            let status = r.format.singleStream ? archive_write_set_format_raw(writer)
                : archive_write_set_format_pax_restricted(writer)
            guard status == 0, archive_write_set_bytes_per_block(writer, 0) == 0 else { throw ArchiveIssue.output }
            let filter: Int32 = switch r.format {
            case .gzip, .tarGzip: archive_write_add_filter_gzip(writer)
            case .bzip, .tarBzip: archive_write_add_filter_bzip2(writer)
            case .xz, .tarXZ: archive_write_add_filter_xz(writer)
            default: 0
            }
            guard filter == 0 else { throw ArchiveIssue.unsupported }
            if r.format != .tar {
                let maxLevel = r.format == .xz || r.format == .tarXZ ? 6 : 9
                guard archive_write_set_options(writer, "compression-level=\(min(maxLevel, max(1,r.level)))") == 0
                else { throw ArchiveIssue.output }
            }
        }
        if let password = r.password {
            guard archive_write_set_options(writer, "zip:encryption=\(r.zipEncryption.rawValue)") == 0,
                  archive_write_set_passphrase(writer, password) == 0 else { throw ArchiveIssue.unsupported }
        }
        if let split {
            try meter.update(0, tr("正在分卷 ", "Splitting ") + r.destination.lastPathComponent, force: true)
            try split.openStream(writer)
        } else if archive_write_open_fd(writer, outputFD) != 0 { throw ArchiveIssue.output }
        needsClose = true
        try walk { url, path, folder, size, date in
            let stamp = try inputs.validate(url, as: path)
            guard let e = archive_entry_new() else { throw ArchiveIssue.output }
            defer { archive_entry_free(e) }
            archive_entry_set_pathname_utf8(e, path)
            archive_entry_set_filetype(e, folder ? 0o040000 : 0o100000)
            archive_entry_set_size(e, size)
            archive_entry_set_perm(e, folder ? 0o755 : 0o644)
            if let date { archive_entry_set_mtime(e, Int(date.timeIntervalSince1970), 0) }
            split?.beginHeader()
            guard archive_write_header(writer, e) == 0 else { throw split?.failure ?? ArchiveIssue.output }
            try split?.endHeader()
            if !folder {
                try streamInput(url, path, size, stamp) { chunk in
                    guard archive_write_data(writer, chunk.baseAddress, chunk.count) == chunk.count
                    else { throw split?.failure ?? ArchiveIssue.output }
                }
            }
            guard archive_write_finish_entry(writer) == 0 else { throw split?.failure ?? ArchiveIssue.output }
            written += 1
        }
        guard written == count, meter.value == total else { throw ArchiveIssue.changed }
        needsClose = false
        split?.beginDirectory()
        guard archive_write_close(writer) == 0 else { throw split?.failure ?? ArchiveIssue.output }
        if let split {
            let last = try split.finishStream()
            if try ArchiveSnapshot.archive(last).isMultipart { return try publish(last, zipWriter: split) }
            try FileManager.default.moveItem(at: last, to: tmp)
        } else {
            descriptorOpen = false
            guard close(outputFD) == 0 else { throw ArchiveIssue.output }
        }
        try meter.update(0, tr("正在校验…", "Verifying…"), force: true)
        // Never publish plaintext or downgrade the algorithm, even for directory-only verification.
        if r.password != nil {
            // Keep central directory and local header reads in separate sequential caches.
            let directory = try ZIPDirectory(tmp, .automatic)
            let localHeaders = try ZIPDirectory(tmp, .automatic)
            var protectedBytes: Int64 = 0
            while let record = try directory.next() {
                try Task.checkCancellation()
                guard record.entry.type == .file, let size = record.entry.size, size > 0 else { continue }
                guard record.encryption == r.zipEncryption, size <= total - protectedBytes
                else { throw ArchiveIssue.damaged }
                try localHeaders.validateLocalHeader(record)
                protectedBytes += size
            }
            guard protectedBytes == total else { throw ArchiveIssue.damaged }
        }
        let verify = try Reader(.init(tmp), password: r.password)
        var checked = 0
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let e = try verify.next() else { return false }
            checked += 1
            if r.verify && e.type == .file { try verify.consume(e, buffer: &buffer) { _ in } }
            return true
        }) {}
        guard checked == count else { throw ArchiveIssue.damaged }
        return try publish(tmp)
    }
}
