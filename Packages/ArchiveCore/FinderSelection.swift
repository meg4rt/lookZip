import Foundation

public struct FinderSelection: Sendable {
    public let files: [URL]
    public let skipped: Int

    public init(_ urls: [URL], extracting: Bool, merge: Bool = false) throws {
        let formats = Set(LibArchiveEngine().capabilities.read)
        var unique = Set<String>(), folders = Set<String>(), selected = [URL]()
        var ignored = 0
        for url in urls {
            try Task.checkCancellation()
            guard url.isFileURL else { throw ArchiveIssue.invalidSelection }
            let item = url.standardizedFileURL
            guard item.path != "/" else { throw ArchiveIssue.invalidSelection }
            let directory = (try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]))
            var target = item
            if extracting {
                let ext = item.pathExtension.lowercased()
                let seven = item.deletingPathExtension().pathExtension.lowercased() == "7z"
                    && (3...6).contains(ext.count) && ext.utf8.allSatisfy { (48...57).contains($0) }
                guard directory?.isDirectory != true, formats.contains(ext) || seven || ArchiveSnapshot.isZIPPart(item)
                else { ignored += 1; continue }
                target = Self.entry(item, ext: ext, seven: seven)
            } else if directory?.isDirectory == true && directory?.isSymbolicLink != true {
                folders.insert(item.path)
            }
            if unique.insert(target.path).inserted { selected.append(target) }
        }
        if merge && !extracting {
            selected.removeAll { url in
                var parent = url.deletingLastPathComponent()
                while parent.path != "/" && !parent.path.isEmpty {
                    if folders.contains(parent.path) { return true }
                    parent.deleteLastPathComponent()
                }
                return false
            }
        }
        files = selected
        skipped = ignored
    }

    private static func entry(_ url: URL, ext: String, seven: Bool) -> URL {
        let stem = url.deletingPathExtension()
        if seven || (ArchiveSnapshot.isZIPPart(url) && !ext.hasPrefix("z")) {
            return stem.appendingPathExtension(String(repeating: "0", count: ext.count - 1) + "1")
        }
        if ext == "rar", stem.pathExtension.lowercased().hasPrefix("part"),
           (try? VolumeHeader.rarFlag(url)) != false {
            let digits = stem.pathExtension.dropFirst(4)
            guard (1...6).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return url }
            let prefix = String(stem.pathExtension.prefix(4))
            let first = prefix + String(repeating: "0", count: digits.count - 1) + "1"
            let base = stem.deletingPathExtension().appendingPathExtension(first)
            return sibling(base, suffix: "rar") ?? base.appendingPathExtension("rar")
        }
        if ext == "zip" || ArchiveSnapshot.isZIPPart(url) {
            // A single ZIP alongside unrelated .zNN files must stay independent.
            if ext == "zip" { return url }
            if let last = sibling(stem, suffix: "zip"),
               let disks = try? ZIPFooter.disks(in: ZIPFooter.tail(last)), disks > 1 { return last }
            return sibling(stem, suffix: "z01") ?? stem.appendingPathExtension("z01")
        }
        return url
    }

    private static func sibling(_ base: URL, suffix: String) -> URL? {
        let dir = base.deletingLastPathComponent()
        let match = (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.first { name in
            let path = name as NSString
            return path.deletingPathExtension == base.lastPathComponent && path.pathExtension.lowercased() == suffix
        }
        return match.map { dir.appendingPathComponent($0) }
    }
}
