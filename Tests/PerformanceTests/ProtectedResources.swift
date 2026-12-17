import Darwin
import Foundation
import Testing

@testable import ArchiveCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_CATALOG_RESOURCES"] == "1"))
func catalogResourceRegression() throws {
    var baseline: ResourceSample?
    for (round, size) in [1000, 50000, 50000, 50000, 50000, ProtectedCatalogLimits.entries].enumerated() {
        try autoreleasepool {
            var text = ""
            let mixed = round == 4
            for i in 0..<size {
                let time = mixed ? String(format: "%02d:%02d:%02d", i / 3600, i / 60 % 60, i % 60) : "11:11:11"
                text +=
                    "Path = Folder/sample\(i).txt\nSize = 20\nEncrypted = +\nCRC = 00000000\nModified = 2024-01-01 \(time)\n\n"
            }
            let bytes = Data(text.utf8)
            let clock = ProcessInfo.processInfo.systemUptime
            let parser = ProtectedListingParser(format: .sevenZip)
            try bytes.withUnsafeBytes { raw in
                for i in stride(from: 0, to: raw.count, by: 65536) {
                    try parser.feed(UnsafeRawBufferPointer(rebasing: raw[i..<min(i + 65536, raw.count)]))
                }
            }
            let result = try parser.finish()
            try #require(result.items.count == size)
            let sample = ResourceSample()
            print(
                "catalog", size, bytes.count, ProcessInfo.processInfo.systemUptime - clock, sample.liveBytes,
                sample.rss)
            #expect(result.items.last?.entry.name == "sample\(size-1).txt")
        }
        let after = ResourceSample()
        print("drained", after.liveBytes, after.rss, after.descriptors)
        if let baseline {
            #expect(after.liveBytes <= baseline.liveBytes + 2 * 1024 * 1024)
            #expect(after.descriptors <= baseline.descriptors)
        } else {
            baseline = after
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_CATALOG_RESOURCES"] == "1"))
func directoryIndexResourceRegression() async throws {
    let baseline = ResourceSample()
    weak var released: ArchiveIndex?
    do {
        let index = ArchiveIndex()
        released = index
        for start in stride(from: 0, to: 60_000, by: 500) {
            let batch = (start..<(start + 500)).map {
                ArchiveEntry.directory("docs/subdirectory-\($0)", id: UInt64($0 + 1))
            }
            try await index.insert(batch)
        }
        #expect(await index.onDisk)
        let root = try await index.directoryPage(parent: "")
        #expect(root.expandable == ["docs"])
        let first = try await index.directoryPage(parent: "docs")
        #expect(first.entries.count == 200 && first.hasNext)
        let last = try await index.directoryPage(parent: "docs", offset: 59_800)
        #expect(last.entries.count == 200 && !last.hasNext)
        #expect(last.entries.last?.name == "subdirectory-59999")
        let live = ResourceSample()
        print("directory-index", live.liveBytes, live.rss, live.descriptors)
        #expect(live.liveBytes < baseline.liveBytes + (8 << 20))
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(released == nil)
    let drained = ResourceSample()
    #expect(drained.descriptors <= baseline.descriptors)
}
