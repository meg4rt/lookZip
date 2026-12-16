import Darwin
import Foundation
import Testing

@testable import ArchiveCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_CATALOG_RESOURCES"] == "1"))
func catalogResourceRegression() throws {
    var baseline: ResourceSample?
    for (round, size) in [1000, 50000, 50000, 50000, 50000].enumerated() {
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
            let parser = ProtectedListingParser()
            try bytes.withUnsafeBytes { raw in
                for i in stride(from: 0, to: raw.count, by: 65536) {
                    try parser.feed(UnsafeRawBufferPointer(rebasing: raw[i..<min(i + 65536, raw.count)]))
                }
            }
            let result = try parser.finish(format: .sevenZip)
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
