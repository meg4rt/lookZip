import Darwin
import Foundation
import SQLite3

/// One observation, without the caching performed by URL.resourceValues.
public struct ArchiveSnapshot: Equatable, Sendable, Codable {
    private let device: dev_t
    private let inode: ino_t
    private let mode: mode_t
    let size: Int64
    private var volumes: [String: ArchiveSnapshot]?
    private let modified, modifiedNS, changed, changedNS: Int

    private init(_ info: stat) {
        device = info.st_dev
        inode = info.st_ino
        mode = info.st_mode
        size = info.st_size
        modified = info.st_mtimespec.tv_sec
        modifiedNS = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec
        changedNS = info.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL, follow: Bool = true) throws -> Self {
        var info = stat()
        let status = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return follow ? stat(path, &info) : lstat(path, &info)
        }
        guard status == 0 else { throw ArchiveIssue.changed }
        return Self(info)
    }

    private(set) var zipVolumeFormat: ProtectedFormat?
    var isMultipart: Bool { volumes != nil }
    public var volumeNames: [String] { volumes.map { Array($0.keys).sorted() } ?? [] }

    var packedBytes: Int64 {
        get throws {
            guard let volumes else { return size }
            return try volumes.values.reduce(0) { sum, item in
                guard item.size >= 0, item.size <= Int64.max - sum else { throw ArchiveIssue.capacity }
                return sum + item.size
            }
        }
    }

    public static func archive(_ url: URL) throws -> Self {
        var result = try read(url)
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let zipPart = isZIPPart(url)
        if lower.hasSuffix(".zip") || (zipPart && url.pathExtension.lowercased().hasPrefix("z")) {
            if zipPart && url.pathExtension.lowercased() != "z01" { throw ArchiveIssue.openFirstVolume }
            result.volumes = try diskZIP(url)
            if result.isMultipart { result.zipVolumeFormat = .zip }
            return result
        }
        guard zipPart || lower.contains(".7z.") || lower.hasSuffix(".rar") else { return result }
        let pattern = #"(?i)^(.+\.(?:7z|zip)\.)([0-9]{3,6})$|^(.+\.part)([0-9]{1,6})\.rar$"#
        let regex = try NSRegularExpression(pattern: pattern)
        func parts(_ value: String) -> (String, String)? {
            let string = value as NSString
            guard let m = regex.firstMatch(in: value, range: NSRange(location: 0, length: string.length))
            else { return nil }
            let start = m.range(at: 1).location == NSNotFound ? 3 : 1
            return (string.substring(with: m.range(at: start)), string.substring(with: m.range(at: start + 1)))
        }
        guard let (prefix, number) = parts(name) else { return result }
        // A single archive can legitimately be named "photos.part1.rar".
        let rar = lower.hasSuffix(".rar")
        let hasVolumeFlag = rar ? try VolumeHeader.rarFlag(url) : nil
        if hasVolumeFlag == false { return result }
        let first = Int(number) == 1
        if !first && (!rar || hasVolumeFlag == true) { throw ArchiveIssue.openFirstVolume }
        let parent = url.deletingLastPathComponent()
        var members = [String: ArchiveSnapshot]()
        var indices = Set<Int>()
        for filename in try FileManager.default.contentsOfDirectory(atPath: parent.path) {
            try Task.checkCancellation()
            guard let (stem, digits) = parts(filename), stem == prefix, let n = Int(digits) else { continue }
            guard n > 0, digits == String(format: "%0*d", Int32(number.count), Int32(n)),
                  indices.insert(n).inserted else { throw ArchiveIssue.missingVolume }
            let item = try read(parent.appendingPathComponent(filename), follow: false)
            guard item.mode & 0o170000 == 0o100000 else { throw ArchiveIssue.unsafe }
            if zipPart {
                guard item.size > 0 else { throw ArchiveIssue.missingVolume }
                guard indices.count <= 256 else { throw ArchiveIssue.volumeLimit }
            }
            members[filename] = item
        }
        // RAR5 can conceal its main header. Let the reader inspect a lone
        // encrypted file before reporting a missing sibling.
        if rar && hasVolumeFlag == nil && indices.count == 1 { return result }
        guard first else { throw ArchiveIssue.openFirstVolume }
        guard indices.count >= 2, indices.max() == indices.count else { throw ArchiveIssue.missingVolume }
        result.volumes = members
        if zipPart {
            var tail = Data()
            for n in (1...indices.count).reversed() where tail.count < ZIPFooter.window {
                let part = prefix + String(format: "%0*d", Int32(number.count), Int32(n))
                let data = try ZIPFooter.tail(parent.appendingPathComponent(part), bytes: ZIPFooter.window - tail.count)
                tail.insert(contentsOf: data, at: 0)
            }
            guard try ZIPFooter.disks(in: tail) == 1 else { throw ArchiveIssue.missingVolume }
            result.zipVolumeFormat = .splitZIP
        } else if !rar { try VolumeHeader.checkSplitLength(url, available: result.packedBytes) }
        return result
    }

    func validate(_ url: URL, follow: Bool = true) throws {
        let observed = try isMultipart ? Self.archive(url) : Self.read(url, follow: follow)
        guard observed == self else { throw ArchiveIssue.changed }
    }

    func validate(fileDescriptor fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, Self(info) == self else { throw ArchiveIssue.changed }
    }
}

/// Spill large input lists before verification. The database is deleted when closed.
final class InputManifest {
    private struct Item: Codable {
        let url: URL
        let stamp: ArchiveSnapshot
    }
    private var items = [String: Item]()
    private var db: OpaquePointer?
    private var insert: OpaquePointer?
    private var lookup: OpaquePointer?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private let threshold: Int

    init(threshold: Int = 4096) { self.threshold = threshold }

    deinit {
        sqlite3_finalize(insert)
        sqlite3_finalize(lookup)
        sqlite3_close(db)
    }

    private func spill() throws {
        guard sqlite3_open("", &db) == SQLITE_OK,
              sqlite3_exec(db, "PRAGMA cache_size=-2048; PRAGMA journal_mode=OFF; CREATE TABLE inputs (path TEXT PRIMARY KEY, item BLOB) WITHOUT ROWID; BEGIN;", nil, nil, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "INSERT INTO inputs VALUES(?,?)", -1, &insert, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, "SELECT item FROM inputs WHERE path=?", -1, &lookup, nil) == SQLITE_OK
        else { throw ArchiveIssue.index }
        for (key, item) in items {
            try Task.checkCancellation()
            try autoreleasepool { try write(key, item) }
        }
        items.removeAll()
    }

    // Match Swift String equality for migrated and new keys without changing the source URL.
    private func bindPath(_ path: String, to statement: OpaquePointer?) throws {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, path.precomposedStringWithCanonicalMapping, -1, copy) == SQLITE_OK
        else { throw ArchiveIssue.index }
    }

    private func write(_ path: String, _ item: Item) throws {
        let data = try encoder.encode(item)
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        try bindPath(path, to: insert)
        guard data.withUnsafeBytes({ sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32($0.count), copy) }) == SQLITE_OK,
              sqlite3_step(insert) == SQLITE_DONE else { throw ArchiveIssue.index }
    }

    func record(_ url: URL, as path: String, stamp: ArchiveSnapshot) throws {
        if db == nil && items.count >= threshold { try spill() }
        let item = Item(url: url, stamp: stamp)
        if db != nil { try write(path, item) }
        else {
            guard items[path] == nil else { throw ArchiveIssue.changed }
            items[path] = item
        }
    }

    private func read(_ stmt: OpaquePointer?) throws -> Item {
        guard let p = sqlite3_column_blob(stmt, 0) else { throw ArchiveIssue.index }
        return try decoder.decode(Item.self, from: Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, 0))))
    }

    func validate(_ url: URL, as path: String) throws -> ArchiveSnapshot {
        let item: Item
        if db != nil {
            defer { sqlite3_reset(lookup); sqlite3_clear_bindings(lookup) }
            try bindPath(path, to: lookup)
            guard sqlite3_step(lookup) == SQLITE_ROW else { throw ArchiveIssue.changed }
            item = try read(lookup)
        } else {
            guard let match = items[path] else { throw ArchiveIssue.changed }
            item = match
        }
        guard item.url.path == url.path else { throw ArchiveIssue.changed }
        try item.stamp.validate(url, follow: false)
        return item.stamp
    }

    func validateAll() throws {
        if let db {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT item FROM inputs", -1, &stmt, nil) == SQLITE_OK else {
                throw ArchiveIssue.index
            }
            defer { sqlite3_finalize(stmt) }
            while true {
                try Task.checkCancellation()
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_DONE { return }
                guard rc == SQLITE_ROW else { throw ArchiveIssue.index }
                try autoreleasepool {
                    let item = try read(stmt)
                    try item.stamp.validate(item.url, follow: false)
                }
            }
        }
        for item in items.values {
            try Task.checkCancellation()
            try item.stamp.validate(item.url, follow: false)
        }
    }
}

/// Length-prefixed LZW1 records for the private writer. No file contents or passwords.
public struct SevenZipManifest: Sendable {
    private var protectedBudget: ProtectedCatalogLimits.WriterBudget?
    init(encrypted: Bool) {
        protectedBudget = encrypted ? .init() : nil
    }

    public private(set) var records = Data()
    public private(set) var count: UInt32 = 0
    public private(set) var bytes: Int64 = 0

    mutating func append(_ url: URL, path: String, folder: Bool, size: Int64,
                         stamp: ArchiveSnapshot) throws {
        let source = url.path
        guard source.utf8.count <= 65535, path.utf8.count <= 65535,
              count < 1_000_000, records.count + source.utf8.count + path.utf8.count + 65 <= 64 << 20
        else { throw ArchiveIssue.manifestLimit }
        guard folder ? stamp.isDirectory : stamp.isRegular && stamp.size == size,
              size >= 0, size <= Int64.max - bytes else { throw ArchiveIssue.changed }
        try protectedBudget?.admit(path)
        for field in [source, path] {
            withUnsafeBytes(of: UInt32(field.utf8.count).littleEndian) { records.append(contentsOf: $0) }
            records.append(contentsOf: field.utf8)
        }
        records.append(folder ? 1 : 0)
        stamp.appendIdentity(to: &records, size: size)
        count += 1
        bytes += size
    }
}

extension ArchiveSnapshot {
    fileprivate var isDirectory: Bool { mode & 0o170000 == 0o040000 }
    var isRegular: Bool { mode & 0o170000 == 0o100000 }

    fileprivate func appendIdentity(to data: inout Data, size: Int64) {
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: UInt64(truncatingIfNeeded: value).littleEndian) { data.append(contentsOf: $0) }
        }
        put(device)
        put(inode)
        put(size)
        put(modified)
        put(modifiedNS)
        put(changed)
        put(changedNS)
    }
}
