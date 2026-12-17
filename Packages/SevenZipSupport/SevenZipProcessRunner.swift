import ArchiveCore
import Darwin
import Foundation

/// App-only adapter. No PATH lookup, shell, helper-managed output paths, or command-line passwords.
public struct SevenZipProcessRunner: Deflate64Decoder, ProtectedArchiveDecoder, SevenZipWriter {
    private let executable: URL
    private let timeout: TimeInterval

    public static func bundled() -> Self? {
        guard Bundle.main.object(forInfoDictionaryKey: "LookZipExperimental7zz") as? Bool == true
        else { return nil }
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/7zz")
        guard FileManager.default.isExecutableFile(atPath: binary.path),
              (try? binary.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
        else { return nil }
        return Self(executable: binary)
    }

    init(executable: URL, timeout: TimeInterval = 300) {
        self.executable = executable
        self.timeout = timeout
    }

    public var canWriteSevenZip: Bool {
        let writer = executable.deletingLastPathComponent().appendingPathComponent("LookZip7z")
        return FileManager.default.isExecutableFile(atPath: writer.path)
            && (try? writer.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }

    public func decodeBatch(archive: URL, password: String?, size: Int64,
                            write: (UnsafeRawBufferPointer) throws -> Void) throws {
        // Only ArchiveCore's selected records, in the same order as their local headers.
        try run(["x", "-tzip", "-so", "-bd", "-mmt=1", "--", archive.path],
                password: password, maximum: size, write: write)
    }

    func stream(archive: URL, member: String, format: String, password: String?, maximum: Int64,
                write: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !member.isEmpty, !member.utf8.contains(0), maximum >= 0
        else { throw ArchiveIssue.unsupported }
        try run(["x", "-t" + format, "-so", "-bd", "-spd", "-ssc", "-mmt=1", "--", archive.path, member],
                password: password, maximum: maximum, write: write)
    }

    public func readDirectory(_ url: URL, format: ProtectedFormat, password: String?,
                              receive: (UnsafeRawBufferPointer) throws -> Void) throws {
        var prefix = Data()
        let prompt = Data("\nEnter password:".utf8)
        do {
            try run(["l", "-t" + format.rawValue, "-slt", "-ba", "-bd", "-sccUTF-8", "--", url.path],
                    password: password, maximum: Int64(ProtectedCatalogLimits.listingBytes(for: format))) { bytes in
                if password == nil && prefix.count < prompt.count {
                    prefix.append(contentsOf: bytes.prefix(prompt.count - prefix.count))
                }
                try receive(bytes)
            }
        } catch ArchiveIssue.helperFailure where password == nil && prefix == prompt {
            throw ArchiveIssue.password
        } catch ArchiveIssue.damaged where format == .rar || format == .rar5 {
            if try reportsMissingVolume(url, format: format.rawValue, password: password) {
                throw ArchiveIssue.missingVolume
            }
            throw ArchiveIssue.damaged
        }
    }

    public func extractMembers(_ names: [String], from url: URL, format: ProtectedFormat,
                              password: String?, size: Int64,
                              write: (UnsafeRawBufferPointer) throws -> Void) throws {
        guard !names.isEmpty, names.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(0) }) else {
            throw ArchiveIssue.ambiguousMember
        }
        try run(["x", "-t" + format.rawValue, "-so", "-bd", "-spd", "-ssc", "-mmt=1", "--", url.path] + names,
                password: password, maximum: size, write: write)
    }

    func listing(archive: URL, format: String, password: String?) throws -> Data {
        guard let kind = ProtectedFormat(rawValue: format) else { throw ArchiveIssue.unsupported }
        var bytes = Data()
        try readDirectory(archive, format: kind, password: password) { bytes.append(contentsOf: $0) }
        return bytes
    }

    private func reportsMissingVolume(_ url: URL, format: String, password: String?) throws -> Bool {
        var header = Data()
        do {
            try run(["l", "-t" + format, "-slt", "-bd", "-bso2", "-sccUTF-8", "--", url.path],
                    password: password, maximum: 64 << 10) { header.append(contentsOf: $0) }
        } catch is CancellationError { throw CancellationError() }
        catch ArchiveIssue.missingVolume { return true }
        catch ArchiveIssue.damaged {}
        catch ArchiveIssue.helperLimit {}
        catch { return false }
        let text = String(decoding: header, as: UTF8.self)
        return text.components(separatedBy: "\n----------\n")[0].split(separator: "\n")
            .contains { $0.hasPrefix("ERROR = Missing volume : ") }
    }

    public func createArchive(_ manifest: SevenZipManifest, to output: URL, level: Int, password: String?,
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
        try run([output.path], password: nil, maximum: 128 << 10, request: [header, manifest.records]) { chunk in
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
        let binary = request == nil ? executable : executable.deletingLastPathComponent().appendingPathComponent("LookZip7z")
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
        let budget = request == nil ? timeout : max(timeout, 3600)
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
        var errorText = Data()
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
                if i == 1 {
                    errorText.append(contentsOf: buffer.prefix(min(n, 16384 - errorText.count)))
                } else {
                    guard n <= maximum - delivered else { throw ArchiveIssue.helperLimit }
                    delivered += Int64(n)
                    try buffer.withUnsafeBytes { try write(UnsafeRawBufferPointer(rebasing: $0[..<n])) }
                }
            }
        }
        try Task.checkCancellation()
        guard child.terminationReason == .exit else { throw ArchiveIssue.helperFailure }
        guard child.terminationStatus != 0 else { return }
        let reason = String(decoding: errorText, as: UTF8.self).lowercased()
        if reason.contains("wrong password") || reason.contains("password is incorrect") {
            throw ArchiveIssue.password
        }
        if reason.contains("missing volume") || reason.contains("cannot find volume") {
            throw ArchiveIssue.missingVolume
        }
        if reason.contains("unsupported method") { throw ArchiveIssue.unsupported }
        if reason.contains("no space left on device") { throw ArchiveIssue.capacity }
        if request != nil {
            switch child.terminationStatus {
            case 11: throw ArchiveIssue.changed
            case 12: throw ArchiveIssue.capacity
            case 13: throw ArchiveIssue.output
            case 14: throw ArchiveIssue.damaged
            case 15: throw ArchiveIssue.helperLimit
            default: throw ArchiveIssue.helperFailure
            }
        }
        if child.terminationStatus == 2 { throw ArchiveIssue.damaged }
        throw ArchiveIssue.helperFailure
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
