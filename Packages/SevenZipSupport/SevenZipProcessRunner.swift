import ArchiveCore
import CryptoKit
import Darwin
import Foundation

/// App-only adapter. No PATH lookup, shell, helper-managed output paths, or command-line passwords.
public struct SevenZipProcessRunner: Deflate64Decoder, ProtectedArchiveDecoder, SevenZipWriter {
    private let executable: URL
    private let timeout: TimeInterval
    private let moduleURL: URL?

    public static func bundled() -> Self? {
        guard Bundle.main.object(forInfoDictionaryKey: "LookZipNative7Zip") as? Bool == true
        else { return nil }
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/LookZip7z")
        guard FileManager.default.isExecutableFile(atPath: binary.path),
              (try? binary.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        else { return nil }
        return Self(executable: binary)
    }

    init(executable: URL, timeout: TimeInterval = 300, moduleURL: URL? = nil) {
        self.moduleURL = moduleURL ?? Bundle.main.url(forResource: "7z", withExtension: "sfx")
        self.executable = executable
        self.timeout = timeout
    }

    public var canWriteSevenZip: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    public func decodeBatch(archive: URL, password: String?, size: Int64,
                            write: (UnsafeRawBufferPointer) throws -> Void) throws {
        // The synthetic ZIP contains exactly the already selected records.
        try read(archive, format: .zip, password: password, ids: [], size: size, receive: write)
    }

    public func readDirectory(_ url: URL, format: ProtectedFormat, password: String?,
                              receive: (UnsafeRawBufferPointer) throws -> Void) throws {
        try read(url, format: format, password: password, ids: nil, size: nil, receive: receive)
    }

    public func extractMembers(_ ids: [UInt64], from url: URL, format: ProtectedFormat,
                               password: String?, size: Int64,
                               write: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !ids.isEmpty else { throw ArchiveIssue.invalidSelection }
        try read(url, format: format, password: password, ids: ids, size: size, receive: write)
    }

    // LZR1. An absent selection lists metadata. Only the generated ZIP batch can request all.
    private func read(_ url: URL, format: ProtectedFormat, password: String?, ids: [UInt64]?,
                      size: Int64?, receive: (UnsafeRawBufferPointer) throws -> Void) throws {
        if let password { try CompressionRequest.validatePassword(password) }
        let volumes = try ArchiveSnapshot.archive(url).volumeNames
        guard volumes.count <= 256 else { throw ArchiveIssue.helperLimit }
        let code: UInt32 = switch format {
        case .zip: 1
        case .rar: 3
        case .sevenZip: 7
        case .rar5: 0xcc
        case .splitSevenZip: 0xea
        case .splitZIP: 0xeb
        }
        var request = Data()
        defer { request.resetBytes(in: 0..<request.count) }
        func put(_ n: UInt32) {
            withUnsafeBytes(of: n.littleEndian) { request.append(contentsOf: $0) }
        }
        func field(_ value: String, limit: Int) throws {
            guard value.utf8.count <= limit else { throw ArchiveIssue.helperLimit }
            put(UInt32(value.utf8.count))
            request.append(contentsOf: value.utf8)
        }
        put(0x31525a4c)
        put(code)
        try field(url.path, limit: 65535)
        try field(password ?? "", limit: 511)
        put(UInt32(volumes.count))
        for name in volumes { try field(name, limit: 1023) }
        if let ids {
            guard ids.count <= ProtectedCatalogLimits.entries, (size ?? -1) >= 0 else {
                throw ArchiveIssue.invalidSelection
            }
            put(ids.isEmpty ? .max : UInt32(ids.count))
            var previous: UInt64 = 0
            for id in ids {
                guard id > previous, id <= UInt64(ProtectedCatalogLimits.entries) else {
                    throw ArchiveIssue.invalidSelection
                }
                put(UInt32(id - 1))
                previous = id
            }
        } else { put(0) }
        var delivered: Int64 = 0
        let maximum = size ?? Int64(ProtectedCatalogLimits.listingBytes(for: format))
        try run([ids == nil ? "read-list" : "read-extract"], password: nil, maximum: maximum,
                request: [request]) { chunk in
            delivered += Int64(chunk.count)
            try receive(chunk)
        }
        if let size, delivered != size { throw ArchiveIssue.damaged }
    }

    public func createArchive(_ manifest: SevenZipManifest, to output: URL, volumeSize: Int64?, windowsSFX: Bool, level: Int, password: String?,
                              encryptFilenames: Bool, verify: Bool,
                              progress: (SevenZipPhase, Int64) throws -> Void) throws {
        let info = ProcessInfo.processInfo
        let profile = WriterProfile(level: level, bytes: manifest.bytes, memory: info.physicalMemory,
                                    cpus: info.activeProcessorCount, lowPower: info.isLowPowerModeEnabled)
        var header = Data()
        for value: UInt32 in [0x31575a4c, profile.level, profile.dictionaryMiB, profile.threads] {
            withUnsafeBytes(of: value.littleEndian) { header.append(contentsOf: $0) }
        }
        header.append(encryptFilenames ? 1 : 0)
        header.append(verify ? 1 : 0)
        let key = password ?? ""
        if password != nil { try CompressionRequest.validatePassword(key) }
        withUnsafeBytes(of: UInt32(key.utf8.count).littleEndian) { header.append(contentsOf: $0) }
        header.append(contentsOf: key.utf8)
        withUnsafeBytes(of: manifest.count.littleEndian) { header.append(contentsOf: $0) }
        defer { header.resetBytes(in: 0..<header.count) }

        var pending = Data()
        var phase: SevenZipPhase?
        var last: Int64 = -1
        if let volumeSize {
            withUnsafeBytes(of: volumeSize.littleEndian) { header.insert(contentsOf: $0, at: 0) }
        }
        if windowsSFX {
            guard volumeSize == nil, let moduleURL,
                  let prefix = try? Data(contentsOf: moduleURL),
                  SHA256.hash(data: prefix).map({ String(format: "%02x", $0) }).joined() ==
                  "73af2700392aa92bc9342ae63844dfeed157d8d68bd356326a9bddb5e9e312d7"
            else { throw ArchiveIssue.helperUnavailable }
            header.insert(contentsOf: prefix, at: 0)
            withUnsafeBytes(of: UInt32(prefix.count).littleEndian) { header.insert(contentsOf: $0, at: 0) }
        }
        try run([windowsSFX ? "sfx" : volumeSize == nil ? "write" : "volumes", output.path], password: nil, maximum: 128 << 10,
                request: [header, manifest.records]) { chunk in
            for byte in chunk {
                guard byte == 10 else {
                    guard pending.count < 20 else { throw ArchiveIssue.helperFailure }
                    pending.append(byte)
                    continue
                }
                let next: SevenZipPhase
                switch pending.first {
                case 87 where phase != .verifying: next = .writing
                case 86 where phase != nil: next = .verifying
                default: throw ArchiveIssue.helperFailure
                }
                guard let value = Int64(String(decoding: pending.dropFirst(), as: UTF8.self)),
                      value >= 0 && value <= manifest.bytes else { throw ArchiveIssue.helperFailure }
                pending.removeAll(keepingCapacity: true)
                if phase != next {
                    if phase == .writing && last < manifest.bytes { try progress(.writing, manifest.bytes) }
                    last = -1
                    phase = next
                }
                if value > last {
                    try progress(next, value)
                    last = value
                }
            }
        }
        guard phase == .verifying, pending.isEmpty, !verify || last == manifest.bytes
        else { throw ArchiveIssue.helperFailure }
    }

    // Called on the archive worker. Drain both pipes on the same thread so writes
    // preserve ordering and backpressure, including errors thrown by the destination.
    func run(_ arguments: [String], password: String?, maximum: Int64,
             request: [Data]? = nil,
             write: (UnsafeRawBufferPointer) throws -> Void) throws {
        try Task.checkCancellation()
        let binary = executable
        guard FileManager.default.isExecutableFile(atPath: binary.path),
              request == nil || (try? binary.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else {
            throw ArchiveIssue.helperUnavailable
        }
        let child = Process()
        let input = Pipe(), output = Pipe(), diagnostics = Pipe()
        defer {
            for pipe in [input, output, diagnostics] {
                try? pipe.fileHandleForReading.close()
                try? pipe.fileHandleForWriting.close()
            }
        }
        child.executableURL = binary
        child.arguments = arguments
        child.environment = ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
        child.currentDirectoryURL = URL(fileURLWithPath: "/")
        let socket = try request.map { _ in try WriterSocket() }
        if let socket { child.standardInput = socket.childEnd } else { child.standardInput = input }
        child.standardOutput = output
        child.standardError = diagnostics
        // Queue a short password line before launch, avoiding EPIPE on early exit.
        if let password {
            try CompressionRequest.validatePassword(password)
            var line = Data(password.utf8)
            line.append(10)
            defer { line.resetBytes(in: 0..<line.count) }
            try input.fileHandleForWriting.write(contentsOf: line)
        }
        try input.fileHandleForWriting.close()
        var streams = [output, diagnostics].map {
            pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        }
        for stream in streams {
            let flags = fcntl(stream.fd, F_GETFL)
            guard flags >= 0, fcntl(stream.fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw ArchiveIssue.helperFailure
            }
        }
        let budget = arguments.first == "write" ? max(timeout, 3600) : timeout
        let deadline = ProcessInfo.processInfo.systemUptime + budget
        do { try child.run() } catch { throw ArchiveIssue.helperUnavailable }
        defer {
            if child.isRunning {
                child.terminate()
                for _ in 0..<10 {
                    if !child.isRunning { break }
                    usleep(10_000)
                }
                if child.isRunning { _ = kill(child.processIdentifier, SIGKILL) }
            }
            child.waitUntilExit()
        }
        if let socket, let request { try socket.transmit(request, deadline: deadline) }
        var delivered: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while streams.contains(where: { $0.fd >= 0 }) || child.isRunning {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw ArchiveIssue.helperTimeout }
            let count = poll(&streams, 2, 20)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw ArchiveIssue.helperFailure }
            for i in streams.indices where streams[i].fd >= 0 && streams[i].revents != 0 {
                let n = buffer.withUnsafeMutableBytes { Darwin.read(streams[i].fd, $0.baseAddress, $0.count) }
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n >= 0 else { throw ArchiveIssue.helperFailure }
                if n == 0 { streams[i].fd = -1; continue }
                if i == 0 {
                    guard n <= maximum - delivered else { throw ArchiveIssue.helperLimit }
                    delivered += Int64(n)
                    try buffer.withUnsafeBytes { try write(UnsafeRawBufferPointer(rebasing: $0[..<n])) }
                }
            }
        }
        try Task.checkCancellation()
        guard child.terminationReason == .exit else { throw ArchiveIssue.helperFailure }
        guard child.terminationStatus != 0 else { return }
        switch child.terminationStatus {
        case 10: throw ArchiveIssue.invalidSelection
        case 11: throw ArchiveIssue.changed
        case 12: throw ArchiveIssue.capacity
        case 13: throw ArchiveIssue.output
        case 14: throw ArchiveIssue.damaged
        case 15: throw ArchiveIssue.helperLimit
        case 16: throw ArchiveIssue.password
        case 17: throw ArchiveIssue.missingVolume
        case 18: throw ArchiveIssue.unsupported
        case 19: throw ArchiveIssue.passwordOrDamaged
        case 20: throw ArchiveIssue.fileLimit
        case 21: throw ArchiveIssue.volumeLimit
        default: throw ArchiveIssue.helperFailure
        }
    }
}

/// Pick a bounded budget for each job. A tiny archive cannot benefit from a large dictionary.
struct WriterProfile {
    let level, dictionaryMiB, threads: UInt32

    init(level: Int, bytes: Int64, memory: UInt64, cpus: Int, lowPower: Bool) {
        self.level = level <= 1 ? 1 : (level >= 9 ? 9 : 5)
        let constrained = memory <= (8 << 30) || lowPower
        let maxDictionary: UInt32 = self.level == 1 || constrained ? 2 : (self.level == 5 ? 4 : 8)
        dictionaryMiB = min(maxDictionary, bytes <= 1 << 20 ? 1 : (bytes <= 4 << 20 ? 2 : 8))
        threads = cpus > 2 && !lowPower && bytes > 1 << 20 ? 2 : 1
    }
}

/// The writer consumes the entire request before emitting progress. Never block
/// the cancellation loop or persist source paths/passwords in a request file.
private final class WriterSocket {
    let childEnd: FileHandle
    private let parentEnd: FileHandle

    init() throws {
        var pair = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ArchiveIssue.helperFailure }
        childEnd = FileHandle(fileDescriptor: pair[0], closeOnDealloc: true)
        parentEnd = FileHandle(fileDescriptor: pair[1], closeOnDealloc: true)
        var enabled: Int32 = 1
        guard setsockopt(pair[1], SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(pair[1], F_SETFL, O_NONBLOCK) == 0 else { throw ArchiveIssue.helperFailure }
    }

    func transmit(_ parts: [Data], deadline: TimeInterval) throws {
        try childEnd.close()
        let fd = parentEnd.fileDescriptor
        for part in parts {
            try part.withUnsafeBytes { (data: UnsafeRawBufferPointer) in
                var offset = 0
                while offset < data.count {
                    try Task.checkCancellation()
                    guard ProcessInfo.processInfo.systemUptime < deadline else { throw ArchiveIssue.helperTimeout }
                    let n = send(fd, data.baseAddress!.advanced(by: offset), min(data.count - offset, 65536), 0)
                    if n > 0 { offset += n; continue }
                    if n < 0 && errno == EINTR { continue }
                    guard n < 0 && errno == EAGAIN else { throw ArchiveIssue.helperFailure }
                    var stream = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if poll(&stream, 1, 20) < 0 && errno != EINTR { throw ArchiveIssue.helperFailure }
                }
            }
        }
        try parentEnd.close()
    }
}
