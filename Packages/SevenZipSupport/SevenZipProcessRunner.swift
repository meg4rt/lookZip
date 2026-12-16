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
                    password: password, maximum: 8 << 20) { bytes in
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

    public func createArchive(from directory: URL, to output: URL, level: Int, password: String?,
                              encryptFilenames: Bool, verify: Bool, verifying: () throws -> Void) throws {
        let preset = level <= 1 ? 1 : (level >= 9 ? 9 : 5)
        let dictionary = preset == 1 ? 2 : 8
        var args = ["a", "-t7z", "-mx=\(preset)", "-m0=lzma2:d=\(dictionary)m", "-mmt=2",
                    "-ms=64m", "-bd", "-bso0", "-spd", "-sccUTF-8"]
        if password != nil { args += ["-p", encryptFilenames ? "-mhe=on" : "-mhe=off"] }
        // The private input directory contains only validated relative paths.
        args += ["--", output.path, "."]
        try run(args, password: password, maximum: 4096, directory: directory,
                confirm: password != nil, writing: true) { _ in }
        try verifying()
        if encryptFilenames {
            // Even empty archives must challenge a reader before revealing names.
            do {
                try readDirectory(output, format: .sevenZip, password: nil) { _ in }
                throw ArchiveIssue.output
            } catch ArchiveIssue.password {}
        }
        if verify {
            try run(["t", "-t7z", "-bd", "-bso0", "-mmt=1", "--", output.path],
                    password: password, maximum: 4096) { _ in }
        } else if password == nil {
            try run(["l", "-t7z", "-ba", "-bd", "-sccUTF-8", "--", output.path],
                    password: password, maximum: Int64.max) { _ in }
        }
    }

    // Called on the archive worker. Drain both pipes on the same thread so writes
    // preserve ordering and backpressure, including errors thrown by the destination.
    func run(_ arguments: [String], password: String?, maximum: Int64,
             directory: URL? = nil, confirm: Bool = false, writing: Bool = false,
             write: (UnsafeRawBufferPointer) throws -> Void) throws {
        try Task.checkCancellation()
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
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
        child.executableURL = executable
        child.arguments = arguments
        child.environment = ["LC_ALL": "en_US.UTF-8", "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
        child.currentDirectoryURL = directory ?? URL(fileURLWithPath: "/")
        child.standardInput = input
        child.standardOutput = output
        child.standardError = diagnostics
        // Queue up to two short lines before launch, avoiding EPIPE on early exit.
        if let password {
            try CompressionRequest.validatePassword(password)
            var line = Data(password.utf8)
            line.append(10)
            defer { line.resetBytes(in: 0..<line.count) }
            try input.fileHandleForWriting.write(contentsOf: line)
            if confirm { try input.fileHandleForWriting.write(contentsOf: line) }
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
        let budget = writing || arguments.first == "t" ? max(timeout, 3600) : timeout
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
        if writing { throw ArchiveIssue.output }
        if child.terminationStatus == 2 { throw ArchiveIssue.damaged }
        throw ArchiveIssue.helperFailure
    }
}
