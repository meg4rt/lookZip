import Darwin
import Foundation
import SQLite3

/// One observation, without the caching performed by URL.resourceValues.
public struct ArchiveSnapshot: Equatable, Sendable, Codable {
    private let device: dev_t
    private let inode: ino_t
    private let mode: mode_t
    let size: Int64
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

    func validate(_ url: URL, follow: Bool = true) throws {
        guard try Self.read(url, follow: follow) == self else { throw ArchiveIssue.changed }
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

    private func write(_ path: String, _ item: Item) throws {
        let data = try encoder.encode(item)
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        guard sqlite3_bind_text(insert, 1, path, -1, copy) == SQLITE_OK,
              data.withUnsafeBytes({ sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32($0.count), copy) }) == SQLITE_OK,
              sqlite3_step(insert) == SQLITE_DONE else { throw ArchiveIssue.index }
    }

    func record(_ url: URL, as path: String, stamp: ArchiveSnapshot) throws {
        if db == nil && items.count >= threshold { try spill() }
        let item = Item(url: url, stamp: stamp)
        if db != nil { try write(path.precomposedStringWithCanonicalMapping, item) }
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
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(lookup, 1, path.precomposedStringWithCanonicalMapping, -1, copy) == SQLITE_OK,
                  sqlite3_step(lookup) == SQLITE_ROW else { throw ArchiveIssue.changed }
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
