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

@Test(arguments: [0, 100])
func explicitFolderAfterPaging(threshold: Int) async throws {
    let index = ArchiveIndex(threshold: threshold)
    let child = ArchiveEntry(id: 1, path: "D/F", rawPath: Data("D/F".utf8), type: .file,
                             size: 1, compressedSize: nil, modifiedDate: nil, isEncrypted: false)
    try await index.insert([child])
    let implied = try await index.page(parent: "")
    #expect(implied.entries.map(\.path) == ["D"])
    for id: UInt64 in [2, 3] {
        try await index.insert([.directory("D", id: id)])
        let root = try await index.page(parent: "")
        let children = try await index.page(parent: "D")
        #expect(root.entries.map(\.id) == [id])
        #expect(children.entries == [child])
    }
}

@Test(arguments: [0, 3, 100])
func directoryPagesKeepCanonicalParentsAndDuplicates(threshold: Int) async throws {
    let index = ArchiveIndex(threshold: threshold)
    let names = ["café/dir10/file", "cafe\u{301}/dir2/sub/file", "café/dir2/sub/file",
                 "café/__MACOSX/cache", "Café/sibling"]
    for (i, name) in names.enumerated() {
        try await index.insert([.init(id: UInt64(i + 1), path: name, rawPath: Data(name.utf8),
                                      type: .file, size: 1, compressedSize: nil, modifiedDate: nil,
                                      isEncrypted: false)])
    }
    let first = try await index.directoryPage(parent: "café", limit: 1)
    #expect(first.entries.map(\.name) == ["dir2"])
    #expect(first.hasNext && first.expandable == ["café/dir2"])
    try await index.insert([.directory("café/dir2", id: 6)])
    let next = try await index.directoryPage(parent: "cafe\u{301}", offset: 1, limit: 1)
    #expect(next.entries.map(\.name) == ["dir10"])
    #expect(!next.hasNext && next.expandable.isEmpty)
    let visible = try await index.directoryPage(parent: "café", showJunk: true)
    #expect(visible.entries.count == 3)
    #expect(visible.entries.contains { $0.id == 6 })
    let root = try await index.directoryPage(parent: "")
    #expect(Set(root.entries.map(\.path)) == ["café", "Café"])
    let duplicates = try await index.page(parent: "café/dir2/sub")
    #expect(duplicates.entries.map(\.id) == [2, 3])
    let search = try await index.page(parent: "", query: "DIR2")
    #expect(search.entries.count == 4)
    #expect(await index.onDisk == (threshold < 100))
}
