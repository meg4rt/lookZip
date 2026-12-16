import ArchiveCore
import Darwin
import Foundation

@main struct Benchmark {
    static func main() async {
        do { try await run() } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
    static func run() async throws {
        let args = CommandLine.arguments.dropFirst()
        let engine = LibArchiveEngine()
        print(LibArchiveEngine.version)
        for arg in args where !arg.hasPrefix("--") {
            let url = URL(fileURLWithPath: arg)
            let preview = !args.contains("--full")
            let start = ProcessInfo.processInfo.systemUptime
            var first: Double?
            var count = 0
            let index = ArchiveIndex()
            for try await event in engine.scan(request: .init(url, preview: preview)) {
                switch event {
                case .batch(let batch):
                    if first == nil { first = ProcessInfo.processInfo.systemUptime - start }
                    count += batch.count
                    if args.contains("--index") { try await index.insert(batch) }
                case .finished(let summary):
                    var usage = rusage()
                    getrusage(RUSAGE_SELF, &usage)
                    print(
                        url.lastPathComponent, summary.format, count, "partial", summary.partial, "sqlite",
                        await index.onDisk,
                        String(
                            format: "first %.2f ms total %.2f ms RSS %.2f MiB", (first ?? 0) * 1000,
                            (ProcessInfo.processInfo.systemUptime - start) * 1000,
                            Double(usage.ru_maxrss) / 1_048_576))
                }
            }
            if args.contains("--search") {
                let page = try await index.page(parent: "", query: "item-")
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("first page", page.entries.count, "more", page.hasNext,
                      "peak MiB", Double(usage.ru_maxrss) / 1_048_576)
            }
            if args.contains("--last-entry") {
                guard !preview, count > 0 else { throw ArchiveIssue.invalidSelection }
                let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: root) }
                _ = try await engine.extract(request: .init(.init(url), to: root, ids: [UInt64(count)]))
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("last entry extraction peak MiB", Double(usage.ru_maxrss) / 1_048_576)
            }
            if args.contains("--roundtrip") {
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmp) }
                let t = Date()
                let result = try await engine.extract(
                    request: .init(.init(url), to: tmp, allowLarge: args.contains("--allow-large")))
                let u = Date()
                var usage = rusage()
                getrusage(RUSAGE_SELF, &usage)
                print("extract RSS MiB", Double(usage.ru_maxrss) / 1_048_576)
                _ = try await engine.create(
                    request: .init([result.url], to: tmp.appendingPathComponent("out.zip")))
                getrusage(RUSAGE_SELF, &usage)
                print("roundtrip RSS MiB", Double(usage.ru_maxrss) / 1_048_576)
                print("extract (s)", u.timeIntervalSince(t), "create+verify (s)", Date().timeIntervalSince(u))
            }
        }
    }
}
