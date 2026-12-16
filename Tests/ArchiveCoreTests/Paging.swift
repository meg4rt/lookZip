@testable import ArchiveCore
import Foundation
import Testing

@Test func pagesMatchAcrossStorageModes() async throws {
    let memory = ArchiveIndex()
    let disk = ArchiveIndex(threshold: 2)
    var batch = [ArchiveEntry]()
    for i in 1...31 {
        let path = i == 31 ? ".DS_Store" : "dir/物品\(i % 7).\(i % 2 == 0 ? "png" : "txt")"
        batch.append(.init(id: UInt64(i), path: path, rawPath: Data(path.utf8), type: .file,
                           size: Int64(i % 5), compressedSize: nil, modifiedDate: Date(timeIntervalSince1970: Double(i)),
                           isEncrypted: false))
    }
    try await memory.insert(batch)
    try await disk.insert(batch)
    for order in [ListingSort.name, .date, .size, .type] {
        for asc in [true, false] {
            for query in ["", "DIR", "物品1"] {
                let expected = try await memory.rows(parent: "dir", query: query, order: order, ascending: asc)
                var ids = [UInt64]()
                while true {
                    let page = try await disk.page(parent: "dir", query: query, order: order,
                                                   ascending: asc, offset: ids.count, limit: 5)
                    #expect(page.entries.count <= 5)
                    ids += page.entries.map(\.id)
                    if !page.hasNext || ids.count > 32 { break }
                }
                #expect(ids == expected.map(\.id))
            }
        }
    }
    #expect(try await disk.page(parent: "").entries.count == 1)
    #expect(try await disk.page(parent: "", showJunk: true).entries.count == 2)
}
