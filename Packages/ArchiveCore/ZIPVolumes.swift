import Darwin
import Foundation

enum ZIPFooter {
    // Include the ZIP64 locator, longest comment, and tolerated zero padding.
    static let window = 20 + 22 + 65535 + 4096

    static func offset(in tail: Data) throws -> Int? {
        guard tail.count >= 22 else { return nil }
        return try stride(from: tail.count - 22, through: 0, by: -1).first { i in
            guard tail[i] == 80, try tail.long(i) == 0x0605_4b50 else { return false }
            let end = try i + 22 + tail.word(i + 20)
            guard end <= tail.count, tail.count - end <= 4096 else { return false }
            return tail[end...].allSatisfy { $0 == 0 }
        }
    }

    static func disks(in tail: Data) throws -> Int? {
        guard let i = try offset(in: tail) else { return nil }
        let disk = try tail.word(i + 4)
        if i >= 20, try tail.long(i - 20) == 0x0706_4b50 {
            let disks = try tail.long(i - 4)
            guard disks > 0, disk == 65535 || disk + 1 == disks else { throw ArchiveIssue.damaged }
            return disks
        }
        return disk + 1
    }

    static func tail(_ url: URL, bytes: Int = window, follow: Bool = false) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (follow ? 0 : O_NOFOLLOW))
        guard fd >= 0 else { throw ArchiveIssue.changed }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ArchiveIssue.unsafe }
        try file.seek(toOffset: UInt64(max(0, info.st_size - Int64(bytes))))
        return try file.read(upToCount: bytes) ?? Data()
    }
}

extension ArchiveSnapshot {
    public static func isZIPPart(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.first == "z" && (3...4).contains(ext.utf8.count) && ext.dropFirst().utf8.allSatisfy({ (48...57).contains($0) }) {
            return true
        }
        return (3...6).contains(ext.utf8.count) && ext.utf8.allSatisfy { (48...57).contains($0) }
            && url.deletingPathExtension().pathExtension.lowercased() == "zip"
    }

    // Only the suffix is case insensitive. A regular ZIP must ignore unrelated .z01 files.
    static func diskZIP(_ url: URL) throws -> [String: ArchiveSnapshot]? {
        let parent = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let lastSelected = url.pathExtension.lowercased() == "zip"
        var expected: Int?
        if lastSelected {
            guard let disks = try ZIPFooter.disks(in: ZIPFooter.tail(url, follow: true)), disks > 1 else { return nil }
            guard disks <= 256 else { throw ArchiveIssue.volumeLimit }
            expected = disks
        }
        var names = [Int: String]()
        for name in try FileManager.default.contentsOfDirectory(atPath: parent.path) {
            try Task.checkCancellation()
            guard name.hasPrefix(stem + "."), let dot = name.lastIndex(of: "."),
                  String(name[..<dot]) == stem else { continue }
            let ext = name[name.index(after: dot)...].lowercased()
            let index: Int
            if ext == "zip" { index = 0 }
            else if ext.hasPrefix("z"), let n = Int(ext.dropFirst()), n > 0,
                    ext == String(format: "z%02d", n) { index = n }
            else { continue }
            guard index < 256 else { throw ArchiveIssue.volumeLimit }
            guard names.updateValue(name, forKey: index) == nil else { throw ArchiveIssue.missingVolume }
        }
        guard let last = names[0] else { throw ArchiveIssue.missingVolume }
        var volumes = [String: ArchiveSnapshot]()
        for name in names.values {
            let item = try read(parent.appendingPathComponent(name), follow: false)
            guard item.isRegular else { throw ArchiveIssue.unsafe }
            guard item.size > 0 else { throw ArchiveIssue.missingVolume }
            volumes[name] = item
        }
        if expected == nil {
            expected = try ZIPFooter.disks(in: ZIPFooter.tail(parent.appendingPathComponent(last)))
        }
        guard let count = expected, count >= 2, count == names.count, names.keys.max() == count - 1
        else { throw ArchiveIssue.missingVolume }
        return volumes
    }
}
