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


/// Snapshot the save-panel settings before leaving the main actor. Enumerate
/// once before any outputs are written, even if saving inside the input folder.
public struct SeparateCompressionPlan: Sendable {
    private let template: CompressionRequest
    private let expandSingleFolder: Bool
    private let originalFolders: Bool

    public init(template: CompressionRequest, expandSingleFolder: Bool, originalFolders: Bool) {
        self.template = template
        self.expandSingleFolder = expandSingleFolder
        self.originalFolders = originalFolders
    }

    public func requests() async throws -> [CompressionRequest] {
        try Task.checkCancellation()
        let files: [URL]
        if expandSingleFolder {
            guard template.files.count == 1, let folder = template.files.first,
                  folder.isFileURL, folder.standardizedFileURL.path != "/",
                  try ArchiveSnapshot.read(folder, follow: false).isDirectory else { throw ArchiveIssue.invalidSelection }
            let children = try FileManager.default.contentsOfDirectory(at: folder,
                includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            files = try children.filter { item in
                try Task.checkCancellation()
                if template.filter && ArchiveEntry.junk(item.lastPathComponent) { return false }
                let info = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                return info.isSymbolicLink != true && (info.isRegularFile == true || info.isDirectory == true)
            }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else {
            files = template.files
        }
        guard !files.isEmpty else { throw ArchiveIssue.empty }
        let suffix = template.windowsSFX ? "exe" : template.format.rawValue
        return try files.map { item in
            try Task.checkCancellation()
            let parent: URL
            if !originalFolders {
                parent = template.destination.deletingLastPathComponent()
            } else if expandSingleFolder {
                parent = URL(fileURLWithPath: template.files[0].path, isDirectory: true)
            } else {
                parent = item.deletingLastPathComponent()
            }
            let name = item.hasDirectoryPath || template.format.singleStream
                ? item.lastPathComponent : item.deletingPathExtension().lastPathComponent
            return CompressionRequest([item], to: parent.appendingPathComponent(name + "." + suffix),
                level: template.level, filter: template.filter, verify: template.verify, format: template.format,
                password: template.password, zipEncryption: template.zipEncryption, encryptFilenames: template.encryptFilenames,
                volumeSize: template.volumeSize, smartVolumes: template.smartVolumes, windowsSFX: template.windowsSFX)
        }
    }
}
