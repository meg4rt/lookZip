import CArchive
import Foundation

public func tr(_ zh: String, _ en: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
}
public enum ArchiveIssue: Error, LocalizedError, Equatable {
    case protectedWriteLimit, manifestLimit, nothingToEncrypt, damaged, password, unsupported, unsafe, capacity, excessive, changed, encoding, index, empty, output,
        invalidSelection, helperUnavailable, helperTimeout, helperFailure, helperLimit, invalidPassphrase, encryptedDirectory, ambiguousMember, missingVolume, openFirstVolume
    case rarVolumePreview, volumeAccess, noExtractableItems, conflict, passwordOrDamaged, fileLimit, unsupportedSolidRAR, splitZIP, volumeLimit, invalidVolumeSize
    public var errorDescription: String? {
        switch self {
        case .rarVolumePreview: tr("分卷 RAR 请使用 LookZip 主应用打开。", "Open multipart RAR archives in LookZip.")
        case .volumeAccess: tr("快速预览无法访问其他分卷，请使用 LookZip 打开。", "Quick Look cannot access the other volumes. Open in LookZip.")
        case .noExtractableItems: tr("没有可解压的项目。", "No items to extract.")
        case .conflict: tr("已跳过同名项目。", "Skipped an existing destination.")
        case .damaged: tr("压缩包损坏、不完整或校验失败。", "The archive is incomplete or failed verification.")
        case .password: tr("请输入正确的压缩包密码。", "Enter the correct archive password.")
        case .passwordOrDamaged:
            tr("加密内容校验失败。密码可能不正确，或压缩包已损坏。", "Encrypted content failed verification. The password may be incorrect or the archive may be damaged.")
        case .fileLimit:
            tr("同时打开的文件过多。请关闭其他任务后重试，或减少分卷数量。", "Too many files are open. Close other tasks and try again, or use an archive with fewer volumes.")
        case .encryptedDirectory: tr("目录已加密，请使用支持此格式的 LookZip 主应用打开。", "Encrypted directory. Open in LookZip with a compatible helper.")
        case .ambiguousMember: tr("此压缩包的条目无法按名称唯一识别。", "Archive members cannot be identified uniquely by name.")
        case .openFirstVolume: tr("请从第一个分卷打开压缩包。", "Open the first archive volume.")
        case .splitZIP: tr("请在 LookZip 主应用中打开分卷 ZIP。", "Open the split ZIP in the LookZip app.")
        case .invalidVolumeSize: tr("请输入有效的分卷大小，至少 65,536 字节，ZIP 每卷最多 4 GB。", "Use at least 65,536 bytes per volume. ZIP volumes are limited to 4 GB.")
        case .volumeLimit: tr("最多支持 256 个分卷，请增大分卷大小。", "Up to 256 volumes are supported. Choose a larger volume size.")
        case .missingVolume: tr("分卷不完整或不可用，请检查所有分卷。", "Missing or unavailable archive volumes.")
        case .unsupportedSolidRAR: tr("当前引擎无法读取固实 RAR。", "The current engine cannot read solid RAR archives.")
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
        case .nothingToEncrypt:
            tr("只有空文件或空目录，无法加密内容。请添加非空文件，或使用 7z 加密文件名。",
               "There is no file content to encrypt. Add a nonempty file or use 7z with encrypted filenames.")
        case .empty: tr("没有可压缩的文件。", "No files to compress.")
        case .output: tr("写入失败，请检查目录权限和磁盘空间。", "Write failed. Check permissions and free space.")
        case .helperUnavailable: tr("此压缩方法需要 7-Zip 辅助程序。", "This method requires the 7-Zip helper.")
        case .helperTimeout: tr("处理超时，已取消操作。", "Archive operation timed out.")
        case .helperFailure: tr("辅助程序异常退出，操作已停止。", "The archive helper exited unexpectedly.")
        case .protectedWriteLimit:
            tr("加密 7z 最多支持 10 万项，预计目录清单不能超过 64 MiB。请分批压缩或缩短路径。",
               "Encrypted 7z supports up to 100,000 entries and a 64 MiB estimated listing. Split the job or shorten the paths.")
        case .manifestLimit:
            tr("7z 输入清单超过 64 MiB 或 100 万项。请分批压缩或缩短路径。",
               "The 7z input manifest exceeds 64 MiB or 1,000,000 items. Split the job or shorten the paths.")
        case .helperLimit: tr("辅助程序输出超过允许大小。", "Archive helper output exceeded the limit.")
        case .invalidPassphrase: tr("密码需为 1 至 511 个 UTF-8 字节，不能含换行或空字符。", "Use 1–511 UTF-8 bytes without line breaks or null characters.")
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
    public internal(set) var directoryOnly = false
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
public enum ExtractionStrategy: Sendable { case namedFolder, smart }
public struct ExtractionRequest: Sendable {
    public let strategy: ExtractionStrategy
    public let filterJunk, skipExisting: Bool
    public let source: ArchiveScanRequest, destination: URL, ids: Set<UInt64>?, folders: Set<String>,
        password: String?, allowLarge: Bool
    public init(
        _ source: ArchiveScanRequest, to: URL, ids: Set<UInt64>? = nil, folders: Set<String> = [],
        password: String? = nil, allowLarge: Bool = false,
        strategy: ExtractionStrategy = .namedFolder, filterJunk: Bool? = nil, skipExisting: Bool = false
    ) {
        self.strategy = strategy
        self.filterJunk = filterJunk ?? (strategy == .smart)
        self.skipExisting = skipExisting
        self.source = source
        destination = to
        // Only a request without any selection represents the whole archive.
        self.ids = folders.isEmpty ? ids : (ids ?? [])
        self.folders = folders
        self.password = password
        self.allowLarge = allowLarge
    }
    func includes(_ e: ArchiveEntry) -> Bool {
        if filterJunk && e.junk { return false }
        guard let ids, !ids.contains(e.id) else { return true }
        guard !folders.isEmpty else { return false }
        // Archives can contain a file and a directory with the same normalized path.
        if e.folder && folders.contains(e.path) { return true }
        // A leading combining mark can join the preceding slash into one Character.
        // Split at actual separators, then use String equality for NFC/NFD equivalents.
        let bytes = e.path.utf8
        for i in bytes.indices where bytes[i] == 0x2f {
            if folders.contains(String(decoding: bytes[..<i], as: UTF8.self)) { return true }
        }
        return false
    }
}
public enum CreationFormat: String, Sendable, CaseIterable {
    case zip, sevenZip = "7z", tar, tarGzip = "tar.gz", tarBzip = "tar.bz2", tarXZ = "tar.xz"
    case gzip = "gz", bzip = "bz2", xz
    public var singleStream: Bool { self == .gzip || self == .bzip || self == .xz }
    public var supportsEncryption: Bool { self == .zip || self == .sevenZip }
    public var label: String {
        switch self {
        case .sevenZip: "7z"
        case .gzip: "GZIP"
        case .bzip: "BZIP2"
        default: rawValue.uppercased()
        }
    }
}

public enum ZIPEncryption: String, Sendable, CaseIterable {
    case aes256
    case zipCrypto = "zipcrypt"
}

public enum SevenZipPhase: Sendable { case writing, verifying }

public protocol SevenZipWriter: Sendable {
    func createArchive(_ manifest: SevenZipManifest, to output: URL, volumeSize: Int64?, windowsSFX: Bool, level: Int, password: String?,
                       encryptFilenames: Bool, verify: Bool,
                       progress: (SevenZipPhase, Int64) throws -> Void) throws
}

public struct CompressionRequest: Sendable {
    public let format: CreationFormat
    public let zipEncryption: ZIPEncryption
    public let encryptFilenames: Bool
    public let volumeSize: Int64?
    public let windowsSFX: Bool
    public let smartVolumes: Bool

    // Keep disk-relative offsets within the 32-bit fields of ordinary ZIP entries.
    public static func validateVolumeSize(_ bytes: Int64, format: CreationFormat) throws {
        guard bytes >= 65536, format != .zip || bytes <= 4_000_000_000 else {
            throw ArchiveIssue.invalidVolumeSize
        }
    }

    public static func validatePassword(_ value: String) throws {
        guard !value.isEmpty, value.utf8.count < 512,
              !value.utf8.contains(where: { $0 == 0 || $0 == 10 || $0 == 13 })
        else { throw ArchiveIssue.invalidPassphrase }
    }

    let password: String?
    public let files: [URL], destination: URL, level: Int, filter: Bool, verify: Bool
    public init(_ files: [URL], to: URL, level: Int = 6, filter: Bool = true, verify: Bool = true,
                format: CreationFormat = .zip, password: String? = nil,
                zipEncryption: ZIPEncryption = .aes256, encryptFilenames: Bool = true, volumeSize: Int64? = nil, smartVolumes: Bool = false, windowsSFX: Bool = false) {
        self.windowsSFX = windowsSFX
        self.smartVolumes = smartVolumes
        self.volumeSize = volumeSize
        self.zipEncryption = zipEncryption
        self.encryptFilenames = format == .sevenZip && password != nil && encryptFilenames
        self.format = format
        self.password = password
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
    let sevenZipWriter: (any SevenZipWriter)?
    public init(deflate64: (any Deflate64Decoder)? = nil, protectedDecoder: (any ProtectedArchiveDecoder)? = nil,
                sevenZipWriter: (any SevenZipWriter)? = nil) {
        self.sevenZipWriter = sevenZipWriter
        self.deflate64 = deflate64
        self.protectedDecoder = protectedDecoder
    }
    public var capabilities: ArchiveCapabilities {
        .init(
            read: ["zip", "rar", "7z", "tar", "tgz", "gz", "bz2", "xz", "txz", "tbz", "tbz2",
                   "zst", "tzst", "lz4", "lzma", "jar", "war", "apk", "cab", "cpio", "xar", "lha", "lzh"], write: CreationFormat.allCases.filter { $0 != .sevenZip || sevenZipWriter != nil }.map(\.rawValue))
    }
    public static var version: String { String(cString: archive_version_string()) }
}
