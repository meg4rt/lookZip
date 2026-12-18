import Darwin
import Foundation
import Testing

@testable import ArchiveCore
@testable import SevenZipSupport

private func measure(_ scenario: String, _ iteration: Int) throws -> ResourceSample {
    var state: Int32 = 0
    let pid = waitpid(-1, &state, WNOHANG)
    let code = errno
    guard pid == -1, code == ECHILD else { throw ArchiveIssue.helperFailure }
    let sample = ResourceSample()
    print("MEASURE", scenario, iteration, sample.liveBytes, sample.rss, sample.descriptors)
    return sample
}
@Test(.enabled(if: ProcessInfo.processInfo.environment["LOOKZIP_ARCHIVE_LIFECYCLE"] == "1"))
func archiveLifecycleRegression() async throws {
    let f = try Fixture()
    let env = ProcessInfo.processInfo.environment
    let exe = URL(fileURLWithPath: try #require(env["LOOKZIP_NATIVE_7ZIP"]))
    let root = URL(fileURLWithPath: try #require(env["LOOKZIP_RAR_FIXTURES"]))
    let engine = LibArchiveEngine(protectedDecoder: SevenZipProcessRunner(executable: exe, timeout: 10))
    let rar = root.appendingPathComponent("rar5_solid_encrypted_filenames.rar")
    let hidden = root.appendingPathComponent("hidden.7z")
    let multi = root.appendingPathComponent("split.7z.001")
    let input = try Data(contentsOf: root.appendingPathComponent("data.txt"))
    let missing = f.url("bad.7z.001")
    try FileManager.default.copyItem(at: multi, to: missing)
    var weakLeaks = 0
    let rounds = 100
    func exercise(_ name: String) async throws {
        switch name {
        case "browse", "early", "bad", "missing", "preview":
            let url = name == "missing" ? missing : (name == "early" ? rar : hidden)
            let pw = name == "bad" ? "bad" : (name == "early" ? "password" : "DemoOnly")
            let req = ArchiveScanRequest(url, preview: name == "preview", directoryPassword: pw)
            weak var ref: ArchiveIndex?
            do {
                let index = ArchiveIndex(threshold: 0)
                ref = index
                for try await e in engine.scan(request: req) {
                    if case .batch(let entries) = e {
                        try await index.insert(entries)
                        if name == "early" { break }
                    }
                }
                if ["bad", "missing", "preview"].contains(name) { throw ArchiveIssue.changed }
            } catch ArchiveIssue.password where name == "bad" {} catch ArchiveIssue.missingVolume
                where name == "missing"
            {} catch ArchiveIssue.encryptedDirectory where name == "preview" {}
            if ref != nil { weakLeaks += 1 }
        case "cancel":
            let req = ExtractionRequest(.init(hidden), to: f.root, password: "DemoOnly")
            let t = Task {
                try await engine.extract(request: req) { p in
                    if p.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            do {
                _ = try await t.value
                throw ArchiveIssue.changed
            } catch is CancellationError {}
        case "rar", "volumes":
            let req = ExtractionRequest(
                .init(name == "rar" ? rar : multi), to: f.root, ids: name == "rar" ? [2] : nil,
                password: name == "rar" ? "password" : nil)
            let output = try await engine.extract(request: req).url
            let bytes = try Data(
                contentsOf: output.appendingPathComponent(name == "rar" ? "b.txt" : "fixtures/data.txt"))
            guard bytes == (name == "rar" ? Data("This is from b.txt".utf8) : input) else {
                throw ArchiveIssue.damaged
            }
            try FileManager.default.removeItem(at: output)
        default: break
        }
    }
    for kind in ["browse", "early", "bad", "missing", "preview", "cancel", "rar", "volumes"] {
        var baseline: ResourceSample?
        for i in 1...rounds {
            try await exercise(kind)
            if [10, 50, 100].contains(i) {
                try await Task.sleep(for: .milliseconds(50))
                let sample = try measure(kind, i)
                if let baseline {
                    #expect(sample.descriptors <= baseline.descriptors)
                    #expect(sample.liveBytes <= baseline.liveBytes + 2 * 1024 * 1024)
                } else {
                    baseline = sample
                }
            }
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: f.root.path)
        guard files == ["bad.7z.001"] else { throw ArchiveIssue.output }
    }
    #expect(weakLeaks == 0)
    try await Task.sleep(for: .milliseconds(500))
    _ = try measure("rest", 800)
}
