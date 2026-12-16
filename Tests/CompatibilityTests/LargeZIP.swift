@testable import ArchiveCore
import Foundation
import Testing

@Test func largeZIPSelection() async throws {
    let f = try Fixture()
    try f.run("/usr/bin/python3", ["-c", """
        import zipfile
        with zipfile.ZipFile("large.zip","w",compression=zipfile.ZIP_DEFLATED) as z:
            for i in range(4200): z.writestr(f"item-{i}",str(i))
            z.filelist.reverse()
        """])
    let source = ArchiveScanRequest(f.url("large.zip"))
    let out = try await f.engine.extract(request: .init(source, to: f.root, ids: [1,4200]))
    let names = try FileManager.default.contentsOfDirectory(atPath: out.url.path)
    #expect(names.sorted() == ["item-0", "item-4199"])
    for name in names {
        let bytes = try Data(contentsOf: out.url.appendingPathComponent(name))
        #expect(bytes == Data(name.dropFirst(5).utf8))
    }
}

@Test(arguments: ["plain","aes","crypto"])
func streamZIPWithDescriptorAndEncryption(kind: String) async throws {
    let f = try Fixture()
    let file = try f.make("file.txt","abc")
    let zip = f.url("file.zip")
    switch kind {
    case "plain": _ = try await f.engine.create(request: .init([file], to: zip))
    case "aes": try f.run("/usr/bin/tar", ["--format=zip","--options=zip:encryption=aes256",
                                           "--passphrase","demo","-cf","file.zip","file.txt"])
    default: try f.run("/usr/bin/zip",["-q","-P","demo","file.zip","file.txt"])
    }
    let reader = try Reader(.init(zip), password: "demo", forceStreaming: true)
    let entry = try #require(try reader.next())
    var buffer = [UInt8](repeating: 0, count: 4096)
    var data = Data()
    try reader.consume(entry, buffer: &buffer) { data.append(contentsOf: $0) }
    #expect(data == Data("abc".utf8))
    #expect(try reader.next() == nil)
}
