import CArchive
import Foundation

public func tr(_ zh: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}
public enum ArchiveIssue: Error, LocalizedError, Equatable {
    case damaged, password, unsupported, unsafe, capacity, excessive, changed, encoding, index, empty, output,
        invalidSelection, helperUnavailable, helperTimeout, helperFailure, helperLimit, invalidPassphrase, encryptedDirectory, ambiguousMember, missingVolume, openFirstVolume
    public var errorDescription: String? {
        switch self {
        case .damaged: tr("压缩包损坏、不完整或校验失败。", "The archive is incomplete or failed verification.")
        case .password: tr("请输入正确的压缩包密码。", "Enter the correct archive password.")
        case .encryptedDirectory: tr("目录已加密，请使用支持此格式的 LookZip 主应用打开。", "Encrypted directory. Open in LookZip with a compatible helper.")
        case .ambiguousMember: tr("此压缩包的条目无法按名称唯一识别。", "Archive members cannot be identified uniquely by name.")
        case .openFirstVolume: tr("请从第一个分卷打开压缩包。", "Open the first archive volume.")
        case .missingVolume: tr("分卷不完整或不可用，请检查所有分卷。", "Missing or unavailable archive volumes.")
        case .unsupported:
            tr(
                "当前引擎无法读取此压缩格式或加密方式。",
                "Unsupported archive format or encryption method.")
        case .unsafe: tr("条目路径无效，已停止解压。", "Extraction stopped due to an invalid path.")
        case .capacity: tr("可用磁盘空间不足。", "Not enough free disk space.")
        case .excessive: tr("预计解压大小或压缩比过高，是否继续？", "Large output or high compression ratio. Continue?")
        case .changed: tr("源文件已更改，请重新打开。", "The source changed. Please reopen it.")
        case .encoding: tr("无法解码文件名，请切换编码。", "Unable to decode names. Choose another encoding.")
        case .index: tr("目录索引读写失败。", "Unable to access the directory index.")
        case .empty: tr("没有可压缩的文件。", "No files to compress.")
        case .output: tr("写入失败，请检查目录权限和磁盘空间。", "Write failed. Check permissions and free space.")
        case .helperUnavailable: tr("此压缩方法需要 7-Zip 辅助程序。", "This method requires the 7-Zip helper.")
        case .helperTimeout: tr("解压超时，已取消操作。", "Extraction timed out.")
        case .helperFailure: tr("辅助程序异常退出，已停止解压。", "The archive helper exited unexpectedly.")
        case .helperLimit: tr("辅助程序输出超过允许大小。", "Archive helper output exceeded the limit.")
        case .invalidPassphrase: tr("此密码含换行符或过长，无法传给辅助程序。", "The password is too long or contains a line break.")
        case .invalidSelection: tr("选择的文件不存在，请重新打开压缩包。", "Selection unavailable. Reopen the archive.")
        }
    }
}
public enum FilenameEncoding: String, Sendable, CaseIterable, Codable {
    case automatic = "Auto"
    case utf8 = "UTF-8"
    case gb = "GB18030"
    case big5 = "Big5"
    case sjis = "Shift-JIS"
    case dos = "CP437"
    case western = "Windows-1252"
    public var label: String { self == .automatic ? tr("自动", "Automatic") : rawValue }
    private var encoding: String.Encoding {
        switch self {
        case .automatic, .utf8: return .utf8
        case .sjis: return .shiftJIS
        case .western: return .windowsCP1252
        default:
            let code: CFStringEncodings = self == .gb ? .GB_18030_2000 : self == .big5 ? .big5 : .dosLatinUS
            return .init(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(code.rawValue)))
        }
    }
    public func decode(_ data: Data, unicode: Bool = false) throws -> String {
        if unicode || self == .utf8 {
            guard let name = String(data: data, encoding: .utf8) else { throw ArchiveIssue.encoding }
            return name
        }
        if self != .automatic {
            guard let name = String(data: data, encoding: encoding) else { throw ArchiveIssue.encoding }
            return name
        }
        if let text = String(data: data, encoding: .utf8) { return text }
        let locale = Locale.preferredLanguages.first ?? ""
        let order: [FilenameEncoding] =
            locale.hasPrefix("ja")
            ? [.sjis, .gb, .big5, .dos, .western]
            : locale.hasPrefix("zh-Hant")
                ? [.big5, .gb, .sjis, .dos, .western] : [.gb, .big5, .sjis, .dos, .western]
        for option in order {
            if let s = String(data: data, encoding: option.encoding), s.data(using: option.encoding) == data {
                return s
            }
        }
        throw ArchiveIssue.encoding
    }
}
public enum ArchiveEntryType: Int, Sendable, Codable { case file, folder, other }
public struct ArchiveEntry: Sendable, Identifiable, Codable, Hashable {
    public let id: UInt64
    public let path: String
    public let rawPath: Data
    public let type: ArchiveEntryType
    public let size: Int64?
    public let compressedSize: Int64?
    public let modifiedDate: Date?
    public let isEncrypted: Bool
    public var folder: Bool { type == .folder }
    public var name: String { (path as NSString).lastPathComponent }
    public var parent: String { (path as NSString).deletingLastPathComponent }
    public var junk: Bool { Self.junk(path) }
    public static func junk(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == "__MACOSX" || $0 == ".DS_Store" || $0.hasPrefix("._") }
    }
    public static func directory(_ path: String, id: UInt64) -> Self {
        .init(
            id: id, path: path, rawPath: Data(), type: .folder, size: nil, compressedSize: nil,
            modifiedDate: nil, isEncrypted: false)
    }
}
public struct ArchiveScanRequest: Sendable {
    public let snapshot: ArchiveSnapshot?
    let directoryPassword: String?
    public let url: URL, encoding: FilenameEncoding, preview: Bool, limit: Int, seconds: Double
    public init(
        _ url: URL, encoding: FilenameEncoding = .automatic, preview: Bool = false, limit: Int = 10000,
        seconds: Double = 3, snapshot: ArchiveSnapshot? = nil, directoryPassword: String? = nil
    ) {
        self.directoryPassword = preview ? nil : directoryPassword
        self.snapshot = snapshot
        self.url = url
        self.encoding = encoding
        self.preview = preview
        self.limit = limit
        self.seconds = seconds
    }
}
public struct ArchiveSummary: Sendable {
    public internal(set) var snapshot: ArchiveSnapshot?
    public internal(set) var format = "", files = 0, folders = 0, bytes: Int64 = 0, unknown = false,
        encrypted = false, partial = false, packed: Int64 = 0
    public init() {}
    mutating func add(_ e: ArchiveEntry) throws {
        if e.folder { folders += 1 } else { files += 1 }
        encrypted = encrypted || e.isEncrypted
        if let s = e.size {
            guard s >= 0, s <= Int64.max - bytes else { throw ArchiveIssue.damaged }
            bytes += s
        } else if e.type == .file {
            unknown = true
        }
    }
}
public enum ArchiveScanEvent: Sendable {
    case batch([ArchiveEntry])
    case finished(ArchiveSummary)
}
public struct ExtractionRequest: Sendable {
    public let source: ArchiveScanRequest, destination: URL, ids: Set<UInt64>?, folders: Set<String>,
        password: String?, allowLarge: Bool
    public init(
        _ source: ArchiveScanRequest, to: URL, ids: Set<UInt64>? = nil, folders: Set<String> = [],
        password: String? = nil, allowLarge: Bool = false
    ) {
        self.source = source
        destination = to
        self.ids = ids
        self.folders = folders
        self.password = password
        self.allowLarge = allowLarge
    }
    func includes(_ e: ArchiveEntry) -> Bool {
        ids == nil || ids!.contains(e.id) || folders.contains { e.path == $0 || e.path.hasPrefix($0 + "/") }
    }
}
public struct CompressionRequest: Sendable {
    public let files: [URL], destination: URL, level: Int, filter: Bool, verify: Bool
    public init(_ files: [URL], to: URL, level: Int = 6, filter: Bool = true, verify: Bool = true) {
        self.files = files
        destination = to
        self.level = level
        self.filter = filter
        self.verify = verify
    }
}
public struct ArchiveProgress: Sendable { public let name: String, bytes: Int64, total: Int64?, rate: Double }
public struct ArchiveResult: Sendable { public let url: URL, skipped: Int, renamed: Int }
public typealias ExtractionResult = ArchiveResult
public typealias CompressionResult = ArchiveResult
public typealias ProgressHandler = @Sendable (ArchiveProgress) -> Void
public struct ArchiveCapabilities: Sendable { public let read: [String], write: [String] }
public protocol ArchiveEngine: Sendable {
    var capabilities: ArchiveCapabilities { get }
    func scan(request: ArchiveScanRequest) -> AsyncThrowingStream<ArchiveScanEvent, Error>
    func extract(request: ExtractionRequest, progress: @escaping ProgressHandler) async throws
        -> ExtractionResult
    func create(request: CompressionRequest, progress: @escaping ProgressHandler) async throws
        -> CompressionResult
}
/// Optional byte stream provided by the host application. The core owns output files.
public protocol Deflate64Decoder: Sendable {
    func decodeBatch(archive: URL, password: String?, size: Int64,
                     write: (UnsafeRawBufferPointer) throws -> Void) throws
}

public struct LibArchiveEngine: ArchiveEngine {
    let deflate64: (any Deflate64Decoder)?
    let protectedDecoder: (any ProtectedArchiveDecoder)?
    public init(deflate64: (any Deflate64Decoder)? = nil, protectedDecoder: (any ProtectedArchiveDecoder)? = nil) {
        self.deflate64 = deflate64
        self.protectedDecoder = protectedDecoder
    }
    public var capabilities: ArchiveCapabilities {
        .init(
            read: ["zip", "rar", "7z", "tar", "tgz", "gz", "bz2", "xz", "txz", "tbz", "tbz2"], write: ["zip"])
    }
    public static var version: String { String(cString: archive_version_string()) }
}
