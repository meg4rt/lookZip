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
    var db: OpaquePointer?, insert: OpaquePointer?, lookup: OpaquePointer?
    private let encoder = JSONEncoder()
    init() throws {
        guard sqlite3_open("", &db) == SQLITE_OK else { throw ArchiveIssue.index }
        let schema = """
            PRAGMA cache_size=-4096;
            PRAGMA cache_spill=ON;
            PRAGMA journal_mode=OFF;
            PRAGMA temp_store=FILE;
            CREATE TABLE items(id INTEGER PRIMARY KEY, parent TEXT, path TEXT, name TEXT,
                kind TEXT, bytes INTEGER, modified REAL, folder INTEGER, junk INTEGER, data BLOB,
                folderKey TEXT);
            CREATE UNIQUE INDEX directory_key ON items(folderKey) WHERE folderKey IS NOT NULL;
            CREATE INDEX parent_idx ON items(parent, folder, junk);
            BEGIN;
            """
        // Files use a NULL key to allow duplicate paths. Only an explicit directory
        // replaces an earlier directory at the same case-sensitive canonical path.
        let upsert = """
            INSERT INTO items VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(folderKey) WHERE folderKey IS NOT NULL DO UPDATE SET id=excluded.id, name=excluded.name,
                kind=excluded.kind, bytes=excluded.bytes, modified=excluded.modified,
                junk=excluded.junk, data=excluded.data
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK,
            sqlite3_prepare_v2(db, upsert, -1, &insert, nil) == SQLITE_OK,
            sqlite3_prepare_v2(db, "SELECT 1 FROM items WHERE folderKey=?", -1, &lookup, nil) == SQLITE_OK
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
        sqlite3_finalize(lookup)
        sqlite3_close(db)
    }

    func containsFolder(_ path: String) throws -> Bool {
        defer { sqlite3_reset(lookup); sqlite3_clear_bindings(lookup) }
        try bindText(lookup, 1, path.precomposedStringWithCanonicalMapping)
        switch sqlite3_step(lookup) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: try Task.checkCancellation(); throw ArchiveIssue.index
        }
    }

    func add(_ e: ArchiveEntry) throws {
        try Task.checkCancellation()
        let data = try encoder.encode(e)
        defer { sqlite3_reset(insert); sqlite3_clear_bindings(insert) }
        if e.folder { try bindText(insert, 11, e.path.precomposedStringWithCanonicalMapping) }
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

    func rows(parent: String?, query: String, showJunk: Bool, order: ListingSort,
              ascending: Bool, limit: Int, offset: Int, foldersOnly: Bool = false) throws -> [ArchiveEntry] {
        let direction = ascending ? "ASC" : "DESC"
        let column: String
        switch order {
        case .name: column = ""
        case .date: column = "modified \(direction),"
        case .size: column = "bytes \(direction),"
        case .type: column = "kind \(direction),"
        }
        let condition = parent == nil ? "1" : (query.isEmpty ? "parent=?1" : "instr(path, ?1) > 0")
        // Sort identifiers only. Fetch JSON payloads after limiting the result.
        let sql = """
            SELECT (SELECT data FROM items WHERE id=page.id) FROM (
              SELECT id FROM items WHERE \(condition) \(foldersOnly ? "AND folder=1" : "") \(showJunk ? "" : "AND junk=0")
              ORDER BY folder DESC, \(column) name COLLATE finder \(direction), id ASC LIMIT ?2 OFFSET ?3
            ) AS page
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw ArchiveIssue.index }
        defer { sqlite3_finalize(stmt) }
        if let parent { try bindText(stmt, 1, query.isEmpty ? parent.precomposedStringWithCanonicalMapping : key(query)) }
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

    func expandablePaths(_ page: [ArchiveEntry], showJunk: Bool) throws -> Set<String> {
        let sql = "SELECT 1 FROM items WHERE parent=? AND folder=1 " + (showJunk ? "" : "AND junk=0 ") + "LIMIT 1"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw ArchiveIssue.index }
        var paths = Set<String>()
        for item in page {
            try Task.checkCancellation()
            defer { sqlite3_reset(stmt) }
            try bindText(stmt, 1, item.path.precomposedStringWithCanonicalMapping)
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: paths.insert(item.path)
            case SQLITE_DONE: break
            default: try Task.checkCancellation(); throw ArchiveIssue.index
            }
        }
        return paths
    }
}
public struct ListingPage: Sendable {
    public let entries: [ArchiveEntry]
    public let hasNext: Bool
}
public enum ListingSort: Sendable { case name, size, date, type }
public struct DirectoryPage: Sendable {
    public let entries: [ArchiveEntry]
    public let expandable: Set<String>
    public let hasNext: Bool
}

public actor ArchiveIndex {
    private var folders = [String: ArchiveEntry](), entries = [String: [ArchiveEntry]](), store: Store?
    private var count = 0
    private var nextImplicitID = UInt64.max
    private let threshold: Int
    public init(threshold: Int = 50000) { self.threshold = threshold }
    public var onDisk: Bool { store != nil }

    private func spill() throws {
        let new = try Store()
        for folder in folders.values { try autoreleasepool { try new.add(folder) } }
        for group in entries.values {
            for item in group { try autoreleasepool { try new.add(item) } }
        }
        entries = [:]
        folders = [:]
        store = new
    }

    public func insert(_ batch: [ArchiveEntry]) throws {
        try autoreleasepool {
            for e in batch {
                try Task.checkCancellation()
                var parent = e.parent
                while !parent.isEmpty {
                    if let store {
                        if try store.containsFolder(parent) { break }
                    } else if folders[parent] != nil { break }
                    let implied = ArchiveEntry.directory(parent, id: nextImplicitID)
                    nextImplicitID -= 1
                    if let store { try store.add(implied) } else { folders[parent] = implied }
                    parent = implied.parent
                }
                if let store {
                    try store.add(e)
                } else {
                    if e.folder { folders[e.path] = e }
                    else {
                        entries[e.parent, default: []].append(e)
                        count += 1
                    }
                    if count + folders.count > threshold { try spill() }
                }
            }
        }
    }

    // The sidebar only requests direct children. Full enumeration is opt-in.
    public func directories() throws -> [ArchiveEntry] {
        guard let store else { return Array(folders.values) }
        return try store.rows(parent: nil, query: "", showJunk: true, order: .name,
                              ascending: true, limit: Int.max, offset: 0, foldersOnly: true)
    }

    public func directoryPage(parent: String, showJunk: Bool = false,
                              offset: Int = 0, limit: Int = 200) throws -> DirectoryPage {
        guard (1...2000).contains(limit), offset >= 0 else { throw ArchiveIssue.index }
        try Task.checkCancellation()
        if let store {
            var page = try store.rows(parent: parent, query: "", showJunk: showJunk, order: .name,
                                      ascending: true, limit: limit + 1, offset: offset, foldersOnly: true)
            let more = page.count > limit
            if more { page.removeLast() }
            return DirectoryPage(entries: page, expandable: try store.expandablePaths(page, showJunk: showJunk),
                                 hasNext: more)
        }
        var children = [ArchiveEntry]()
        var parents = Set<String>()
        for item in folders.values {
            try Task.checkCancellation()
            if !showJunk && item.junk { continue }
            let path = item.parent
            if path == parent { children.append(item) }
            else { parents.insert(path) }
        }
        try children.sort {
            try Task.checkCancellation()
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let page = Array(children.dropFirst(offset).prefix(limit))
        return DirectoryPage(entries: page, expandable: Set(page.map(\.path)).intersection(parents),
                             hasNext: children.count - offset > limit)
    }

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
