import Foundation
import SQLite3

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private func bindText(_ statement: OpaquePointer?, _ index: Int32, _ value: String) throws {
    guard sqlite3_bind_text(statement, index, value, -1, transient) == SQLITE_OK else { throw ArchiveIssue.index }
}

private func key(_ text: String) -> String {
    text.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: .current)
}

private final class Store {
    var db: OpaquePointer?, insert: OpaquePointer?
    private let encoder = JSONEncoder()
    init() throws {
        guard sqlite3_open("", &db) == SQLITE_OK else { throw ArchiveIssue.index }
        let schema = """
            PRAGMA cache_size=-4096;
            PRAGMA cache_spill=ON;
            PRAGMA journal_mode=OFF;
            PRAGMA temp_store=FILE;
            CREATE TABLE items(id INTEGER PRIMARY KEY, parent TEXT, path TEXT, name TEXT,
                kind TEXT, bytes INTEGER, modified REAL, folder INTEGER, junk INTEGER, data BLOB);
            CREATE INDEX parent_idx ON items(parent);
            BEGIN;
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK,
            sqlite3_prepare_v2(db, "INSERT INTO items VALUES(?,?,?,?,?,?,?,?,?,?)", -1, &insert, nil) == SQLITE_OK
        else { throw ArchiveIssue.index }
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        guard sqlite3_create_collation(db, "finder", SQLITE_UTF8, nil, { _, n, x, m, y in
            let a = String(decoding: UnsafeRawBufferPointer(start: x, count: Int(n)), as: UTF8.self)
            let b = String(decoding: UnsafeRawBufferPointer(start: y, count: Int(m)), as: UTF8.self)
            return Int32(a.localizedStandardCompare(b).rawValue)
        }) == SQLITE_OK else { throw ArchiveIssue.index }
    }

    deinit {
        sqlite3_finalize(insert)
        sqlite3_close(db)
    }

    func removeFolder(_ id: UInt64) throws {
        let sql = "DELETE FROM items WHERE folder=1 AND id=\\(Int64(bitPattern: id))"
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw ArchiveIssue.index }
    }

    func add(_ e: ArchiveEntry) throws {
        try Task.checkCancellation()
        let data = try encoder.encode(e)
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        let name = e.name
        try bindText(insert, 2, e.parent.precomposedStringWithCanonicalMapping)
        try bindText(insert, 3, key(e.path))
        try bindText(insert, 4, name)
        try bindText(insert, 5, (name as NSString).pathExtension.precomposedStringWithCanonicalMapping)
        guard sqlite3_bind_int64(insert, 1, Int64(bitPattern: e.id)) == SQLITE_OK,
            sqlite3_bind_int64(insert, 6, e.size ?? -1) == SQLITE_OK,
            sqlite3_bind_double(insert, 7, (e.modifiedDate ?? .distantPast).timeIntervalSince1970) == SQLITE_OK,
            sqlite3_bind_int(insert, 8, e.folder ? 1 : 0) == SQLITE_OK,
            sqlite3_bind_int(insert, 9, e.junk ? 1 : 0) == SQLITE_OK,
            data.withUnsafeBytes({ sqlite3_bind_blob(insert, 10, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK,
            sqlite3_step(insert) == SQLITE_DONE
        else { try Task.checkCancellation(); throw ArchiveIssue.index }
    }

    func rows(parent: String, query: String, showJunk: Bool, order: ListingSort,
              ascending: Bool, limit: Int, offset: Int) throws -> [ArchiveEntry] {
        let direction = ascending ? "ASC" : "DESC"
        let column: String
        switch order {
        case .name: column = ""
        case .date: column = "modified \(direction),"
        case .size: column = "bytes \(direction),"
        case .type: column = "kind \(direction),"
        }
        let condition = query.isEmpty ? "parent=?" : "instr(path, ?) > 0"
        // Sort identifiers only. Fetch JSON payloads after limiting the result.
        let sql = """
            SELECT (SELECT data FROM items WHERE id=page.id) FROM (
              SELECT id FROM items WHERE \(condition) \(showJunk ? "" : "AND junk=0")
              ORDER BY folder DESC, \(column) name COLLATE finder \(direction), id ASC LIMIT ? OFFSET ?
            ) AS page
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw ArchiveIssue.index }
        defer { sqlite3_finalize(stmt) }
        try bindText(stmt, 1, query.isEmpty ? parent.precomposedStringWithCanonicalMapping : key(query))
        guard sqlite3_bind_int64(stmt, 2, Int64(limit)) == SQLITE_OK,
            sqlite3_bind_int64(stmt, 3, Int64(offset)) == SQLITE_OK else { throw ArchiveIssue.index }
        let decoder = JSONDecoder()
        var result = [ArchiveEntry]()
        while true {
            let rc = sqlite3_step(stmt)
            try Task.checkCancellation()
            if rc == SQLITE_DONE { return result }
            guard rc == SQLITE_ROW, let p = sqlite3_column_blob(stmt, 0) else { throw ArchiveIssue.index }
            result.append(try decoder.decode(ArchiveEntry.self,
                from: Data(bytes: p, count: Int(sqlite3_column_bytes(stmt, 0)))))
        }
    }
}
public struct ListingPage: Sendable {
    public let entries: [ArchiveEntry]
    public let hasNext: Bool
}
public enum ListingSort: Sendable { case name, size, date, type }
public actor ArchiveIndex {
    private var folders = [String: ArchiveEntry](), entries = [String: [ArchiveEntry]](), store: Store?,
        count = 0
    private let threshold: Int
    private var indexedFolders = Set<String>()
    public init(threshold: Int = 50000) { self.threshold = threshold }
    public var onDisk: Bool { store != nil }
    public func insert(_ batch: [ArchiveEntry]) throws {
        try autoreleasepool {
            for e in batch {
                try Task.checkCancellation()
                var p = e.folder ? e.path : e.parent
                while !p.isEmpty && folders[p] == nil {
                    folders[p] = .directory(p, id: UInt64.max - UInt64(folders.count))
                    p = (p as NSString).deletingLastPathComponent
                }
                if e.folder {
                    if let old = folders[e.path], indexedFolders.remove(e.path) != nil {
                        try store?.removeFolder(old.id)
                    }
                    folders[e.path] = e
                } else { count += 1 }
                if store == nil && count + folders.count > threshold {
                    let new = try Store()
                    for group in entries.values {
                        for item in group { try autoreleasepool { try new.add(item) } }
                    }
                    entries = [:]
                    store = new
                }
                if e.folder { continue }
                if let store { try store.add(e) } else { entries[e.parent, default: []].append(e) }
            }
        }
    }
    public func directories() -> [ArchiveEntry] { Array(folders.values) }
    public func page(parent: String, query: String = "", showJunk: Bool = false,
                     order: ListingSort = .name, ascending: Bool = true,
                     offset: Int = 0, limit: Int = 500) throws -> ListingPage {
        guard (1...2000).contains(limit), offset >= 0 else { throw ArchiveIssue.index }
        let items = try rows(parent: parent, query: query, showJunk: showJunk, order: order,
                             ascending: ascending, limit: limit + 1, offset: offset)
        return ListingPage(entries: Array(items.prefix(limit)), hasNext: items.count > limit)
    }

    public func rows(
        parent: String, query: String = "", showJunk: Bool = false, order: ListingSort = .name,
        ascending: Bool = true, limit: Int = Int.max, offset: Int = 0
    ) throws -> [ArchiveEntry] {
        guard limit > 0, offset >= 0 else { throw ArchiveIssue.index }
        if let store {
            if indexedFolders.count != folders.count {
                for (path, folder) in folders where !indexedFolders.contains(path) {
                    try autoreleasepool { try store.add(folder) }
                    indexedFolders.insert(path)
                }
            }
            return try store.rows(parent: parent, query: query, showJunk: showJunk, order: order,
                                  ascending: ascending, limit: limit, offset: offset)
        }
        var result = [ArchiveEntry]()
        func consider(_ e: ArchiveEntry) {
            if (showJunk || !e.junk)
                && (query.isEmpty ? e.parent == parent : e.path.localizedCaseInsensitiveContains(query))
            {
                result.append(e)
            }
        }
        for e in folders.values { consider(e) }
        if query.isEmpty {
            for e in entries[parent] ?? [] { consider(e) }
        } else {
            for group in entries.values {
                try Task.checkCancellation()
                for e in group { consider(e) }
            }
        }
        try Task.checkCancellation()
        try result.sort { a, b in
            try Task.checkCancellation()
            if a.folder != b.folder { return a.folder }
            let (x, y) = ascending ? (a, b) : (b, a)
            switch order {
            case .size where x.size != y.size: return (x.size ?? -1) < (y.size ?? -1)
            case .date where x.modifiedDate != y.modifiedDate:
                return (x.modifiedDate ?? .distantPast) < (y.modifiedDate ?? .distantPast)
            case .type where (x.name as NSString).pathExtension != (y.name as NSString).pathExtension:
                return (x.name as NSString).pathExtension < (y.name as NSString).pathExtension
            default:
                let comparison = x.name.localizedStandardCompare(y.name)
                return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
            }
        }
        return Array(result.dropFirst(offset).prefix(limit))
    }
}
