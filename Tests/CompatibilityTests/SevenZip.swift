import ArchiveCore
import Darwin
import Foundation
import Testing
@testable import SevenZipSupport

private func runner(_ path: String, seconds: Double = 5) -> SevenZipProcessRunner {
    SevenZipProcessRunner(executable: URL(fileURLWithPath: path), timeout: seconds)
}

@Test func sevenZipStopsOnTimeoutAndLimit() throws {
    #expect(throws: ArchiveIssue.helperTimeout) {
        try runner("/bin/sleep", seconds: 0.05).run(["5"], password: nil, maximum: 10) { _ in }
    }
    #expect(throws: ArchiveIssue.helperLimit) {
        try runner("/usr/bin/yes").run([], password: nil, maximum: 8192) { _ in }
    }
    #expect(throws: ArchiveIssue.invalidPassphrase) {
        try runner("/bin/cat").run([], password: "a\nb", maximum: 64) { _ in }
    }
    #expect(throws: ArchiveIssue.helperUnavailable) {
        try runner("/nonexistent/LookZipHelper").run([], password: nil, maximum: 1) { _ in }
    }
}

@Test func sevenZipCancellationReapsProcess() async throws {
    let task = Task.detached {
        try runner("/usr/bin/yes").run([], password: nil, maximum: .max) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    do {
        _ = try await task.value
        Issue.record("Expected cancellation")
    } catch is CancellationError {}
}

@Test func sevenZipDrainsBothPipes() throws {
    var data = Data()
    let password = UUID().uuidString
    let program = """
        import os,sys
        password = sys.stdin.readline().strip()
        assert password and all(password not in arg for arg in sys.argv)
        assert password not in os.environ.values()
        sys.stderr.write("e" * 262144)
        sys.stdout.buffer.write(b"z" * 524288)
        """
    try runner("/usr/bin/python3").run(["-c", program], password: password, maximum: 524288) {
        data.append(contentsOf: $0)
    }
    #expect(data == Data(repeating: 122, count: 524288))
}

private let native = ProcessInfo.processInfo.environment["LOOKZIP_NATIVE_7ZIP"]
private let externalCLI = ProcessInfo.processInfo.environment["LOOKZIP_EXTERNAL_7ZIP_CLI"]

@Test(.enabled(if: externalCLI != nil && native != nil)) func sevenZipDeflate64Selection() async throws {
    let f = try Fixture()
    let exe = try #require(externalCLI)
    let name = "中文 [v1] *.txt"
    let input = try f.make(name, String(repeating: "abc123456", count: 65536))
    try f.make("中文 [v1] other.txt", "do not include")
    try f.run(exe, ["a", "-bd", "-bso0", "-spd", "-tzip", "-mm=Deflate64", "--",
                    "selected.zip", name, "中文 [v1] other.txt"])
    let zip = f.url("selected.zip")
    try f.make("normal.txt", "local")
    try f.run("/usr/bin/zip", ["-q", "selected.zip", "normal.txt"])
    let regular = try #require(try await f.entries(zip).first { $0.name == "normal.txt" })
    let normal = try await f.engine.extract(request: .init(.init(zip), to: f.root, ids: [regular.id]))
    #expect(try String(contentsOf: normal.url.appendingPathComponent("normal.txt"), encoding: .utf8) == "local")
    let bytes = try Data(contentsOf: zip)
    let offset = try #require(bytes.range(of: Data([80,75,1,2]))).lowerBound
    try #require(bytes[offset + 10] == 9)
    let selected = try #require(try await f.entries(zip).first { $0.name == name })
    let request = ExtractionRequest(.init(zip), to: f.root, ids: [selected.id])
    await #expect(throws: ArchiveIssue.helperUnavailable) { _ = try await f.engine.extract(request: request) }
    let engine = LibArchiveEngine(deflate64: runner(try #require(native)))
    let cancelled = Task {
        try await engine.extract(request: request) { p in
            if p.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
        }
    }
    do {
        _ = try await cancelled.value
        Issue.record("Partial output was committed")
    } catch is CancellationError {}
    #expect(!FileManager.default.fileExists(atPath: f.url("selected 2").path))
    let result = try await engine.extract(request: request)
    #expect(try FileManager.default.contentsOfDirectory(atPath: result.url.path) == [name])
    let expected = try Data(contentsOf: input)
    #expect(try Data(contentsOf: result.url.appendingPathComponent(name)) == expected)
    var broken = bytes
    broken[offset + 16] ^= 1
    try broken.write(to: zip)
    await #expect(throws: ArchiveIssue.damaged) {
        _ = try await engine.extract(request: .init(.init(zip), to: f.root))
    }
    #expect(!FileManager.default.fileExists(atPath: f.url("selected 3").path))
    #expect(try Data(contentsOf: result.url.appendingPathComponent(name)) == expected)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).allSatisfy { !$0.hasPrefix(".lookzip-") })
}

@Test(.enabled(if: externalCLI != nil && native != nil)) func sevenZipEncryptedHeaders() async throws {
    let f = try Fixture()
    let exe = try #require(externalCLI)
    let helper = runner(try #require(native))
    let password = UUID().uuidString
    let source = try f.make("a.txt", "中文 UTF-8")
    let zip = f.url("locked.7z")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exe)
    proc.arguments = ["a","-t7z","-mhe=on","-p","-bd","-bso0","--",zip.path,source.lastPathComponent]
    proc.currentDirectoryURL = f.root
    let pipe = Pipe()
    proc.standardInput = pipe
    try pipe.fileHandleForWriting.write(contentsOf: Data((password + "\n" + password + "\n").utf8))
    try pipe.fileHandleForWriting.close()
    try proc.run()
    proc.waitUntilExit()
    try #require(proc.terminationStatus == 0)
    #expect(throws: ArchiveIssue.password) {
        try helper.readDirectory(zip, format: .sevenZip, password: "wrong") { _ in }
    }
    let engine = LibArchiveEngine(protectedDecoder: helper)
    var entries = [ArchiveEntry]()
    for try await event in engine.scan(request: .init(zip, directoryPassword: password)) {
        if case .batch(let batch) = event { entries += batch }
    }
    let entry = try #require(entries.first)
    let result = try await engine.extract(request: .init(.init(zip), to: f.root, ids: [entry.id], password: password))
    #expect(try Data(contentsOf: result.url.appendingPathComponent("a.txt")) == Data(contentsOf: source))
}

@Test func sevenZipErrorCleanupAndChildExit() throws {
    let tool = runner("/usr/bin/yes")
    for _ in 0..<8 {
        #expect(throws: ArchiveIssue.capacity) {
            try tool.run([], password: nil, maximum: .max) { _ in throw ArchiveIssue.capacity }
        }
    }
    #expect(throws: ArchiveIssue.helperFailure) {
        try runner("/usr/bin/false").run([], password: nil, maximum: 0) { _ in }
    }
    #expect(throws: ArchiveIssue.invalidPassphrase) {
        try runner("/bin/cat").run([], password: String(repeating: "x", count: 512), maximum: 10) { _ in }
    }
}

private final class BatchCounter: Deflate64Decoder, @unchecked Sendable {
    private let lock = NSLock()
    private var launches = 0
    private let tool: SevenZipProcessRunner
    init(_ path: String) { tool = runner(path, seconds: 30) }
    var count: Int { lock.withLock { launches } }
    func decodeBatch(archive: URL, password: String?, size: Int64,
                     write: (UnsafeRawBufferPointer) throws -> Void) throws {
        lock.withLock { launches += 1 }
        try tool.decodeBatch(archive: archive, password: password, size: size, write: write)
    }
}

@Test(.enabled(if: externalCLI != nil && native != nil)) func sevenZipByOrdinalAndSpecialNames() async throws {
    let f = try Fixture()
    let exe = try #require(externalCLI)
    let counter = BatchCounter(try #require(native))
    let engine = LibArchiveEngine(deflate64: counter)
    let inputs = ["item0.txt", "item1.txt", "item2.txt"]
    let values = (0..<3).map { String(repeating: "unique-\($0)", count: 9000+$0) }
    for i in inputs.indices { try f.make(inputs[i], values[i]) }
    try f.run(exe, ["a","-bd","-bso0","-tzip","-mm=Deflate64","--","many.zip"] + inputs)
    let url = f.url("many.zip")
    var bytes = try Data(contentsOf: url)
    for (old, new) in [("item1.txt","item0.txt"),("item2.txt","@tem2.txt")] {
        var replacements = 0
        while let range = bytes.range(of: Data(old.utf8)) {
            bytes.replaceSubrange(range, with: Data(new.utf8))
            replacements += 1
        }
        try #require(replacements == 2)
    }
    try bytes.write(to: url)
    let entries = try await f.entries(url)
    try #require(entries.map(\.name) == ["item0.txt","item0.txt","@tem2.txt"])
    for i in inputs.indices {
        let result = try await engine.extract(request: .init(.init(url), to: f.root, ids: [entries[i].id]))
        let file = result.url.appendingPathComponent(entries[i].name)
        #expect(try Data(contentsOf: file) == Data(values[i].utf8))
    }
    let result = try await engine.extract(request: .init(.init(url), to: f.root))
    #expect(result.renamed == 1)
    #expect(counter.count == 4)
    for (i,name) in ["item0.txt","item0 2.txt","@tem2.txt"].enumerated() {
        #expect(try Data(contentsOf: result.url.appendingPathComponent(name)) == Data(values[i].utf8))
    }
}

@Test(.enabled(if: externalCLI != nil && native != nil)) func sevenZipBatchBoundaries() async throws {
    let f = try Fixture()
    let exe = try #require(externalCLI)
    let names = (0..<513).map { "batch-\($0).txt" }
    for (i,name) in names.enumerated() { try f.make(name, String(repeating: "number-\(i)",count: 40)) }
    try f.run(exe, ["a","-bd","-bso0","-tzip","-mm=Deflate64","-mmt=1","--","many.zip"] + names)
    let counter = BatchCounter(try #require(native))
    let engine = LibArchiveEngine(deflate64: counter)
    let output = try await engine.extract(request: .init(.init(f.url("many.zip")), to: f.root)).url
    #expect(counter.count == 2)
    for name in names {
        let actual = try Data(contentsOf: output.appendingPathComponent(name))
        #expect(try actual == Data(contentsOf: f.url(name)))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_HELPER_RESOURCES"] == "1"))
func isolatedHelperResourceAudit() async throws {
    let f = try Fixture()
    let exe = try #require(externalCLI)
    try f.make("a.txt", String(repeating: "repeatable-data-", count: 18000))
    try f.run(exe, ["a","-bd","-bso0","-tzip","-mm=Deflate64","--","sample.zip","a.txt"])
    let engine = LibArchiveEngine(deflate64: runner(try #require(native)))
    let request = ExtractionRequest(.init(f.url("sample.zip")), to: f.root)
    var start: ResourceSample?
    for i in 1...100 {
        let job = Task {
            try await engine.extract(request: request) { p in
                if p.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await job.value
            Issue.record("Committed cancelled output")
            return
        } catch is CancellationError {}
        let names = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
        try #require(Set(names) == ["a.txt","sample.zip"])
        var state: Int32 = 0
        let child = waitpid(-1, &state, WNOHANG)
        let code = errno
        try #require(child == -1 && code == ECHILD)
        if [10, 50, 100].contains(i) {
            let sample = ResourceSample()
            print("helper-cancel round=\(i) fd=\(sample.descriptors) live=\(sample.liveBytes) rss=\(sample.rss)")
            if let start {
                #expect(sample.descriptors <= start.descriptors)
                #expect(sample.liveBytes <= start.liveBytes + 2 * 1024 * 1024)
            } else { start = sample }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_BATCH_SAMPLE"] != nil))
func timedHelperCollection() async throws {
    let f = try Fixture()
    let path = try #require(ProcessInfo.processInfo.environment["LOOKZIP_BATCH_SAMPLE"])
    let url = URL(fileURLWithPath: path)
    let counter = BatchCounter(try #require(native))
    let engine = LibArchiveEngine(deflate64: counter)
    for i in 0...3 {
        let start = ProcessInfo.processInfo.systemUptime
        let dir = try await engine.extract(request: .init(.init(url), to: f.root)).url
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        try #require(names.count == 120)
        for name in names {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            #expect(try data == Data(contentsOf: url.deletingLastPathComponent().appendingPathComponent(name)))
        }
        #expect(counter.count == i+1)
        print("batch-120 round=\(i) seconds=\(elapsed) processes=\(counter.count) files=\(names.count)")
    }
}
