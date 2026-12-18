import Foundation
import Testing
@testable import ArchiveCore

@Test(arguments: [nil, ZIPEncryption.aes256, ZIPEncryption.zipCrypto])
func independentZIPs(method: ZIPEncryption?) async throws {
    let f = try Fixture()
    let key = method == nil ? nil : "中文🍎"
    var expected = [String: Data]()
    for n in 0..<8 {
        var block = Data(count: n.isMultiple(of: 2) ? 42000 : 22000)
        block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let path = "dir/item-\(n)"
        try block.write(to: f.make(path))
        expected[path] = block
    }
    let result = try await f.engine.create(request: .init([f.url("dir")], to: f.url("bundle.zip"),
        password: key, zipEncryption: method ?? .aes256, volumeSize: 65536, smartVolumes: true))
    let files = try FileManager.default.contentsOfDirectory(at: result.url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
    #expect(files.count == 4)
    for file in files {
        #expect(try ArchiveSnapshot.read(file).size <= 65536)
        let dest = try await f.engine.extract(request: .init(.init(file), to: f.root, password: key))
        for item in try await f.entries(file) where !item.folder {
            let data = try Data(contentsOf: dest.url.appendingPathComponent(item.path))
            #expect(expected.removeValue(forKey: item.path) == data)
        }
    }
    #expect(expected.isEmpty)
}

@Test func oversizedZIPItem() async throws {
    let f = try Fixture()
    var data = Data(count: 80000)
    data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
    let file = try f.make("large")
    try data.write(to: file)
    await #expect(throws: OversizedItem.self) {
        _ = try await f.engine.create(request: .init([file], to: f.url("data.zip"), volumeSize: 65536, smartVolumes: true))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path) == ["large"])
}
