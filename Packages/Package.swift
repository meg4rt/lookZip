// swift-tools-version: 6.0
import Foundation
import PackageDescription

let pinned = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Vendor/libarchive/liblookarchive.a").path
let links: [LinkerSetting] =
    FileManager.default.fileExists(atPath: pinned)
    ? [
        .unsafeFlags([pinned]), .linkedLibrary("z"), .linkedLibrary("bz2"), .linkedLibrary("lzma"),
        .linkedLibrary("expat"), .linkedLibrary("iconv"), .linkedFramework("Security"),
    ] : [.linkedLibrary("archive")]
let package = Package(
    name: "LookZipKit", platforms: [.macOS(.v13)],
    products: [
        .library(name: "ArchiveCore", targets: ["ArchiveCore"]),
        .library(name: "SevenZipSupport", targets: ["SevenZipSupport"]),
        .library(name: "ArchiveUI", targets: ["ArchiveUI"]),
    ],
    targets: [
        .target(name: "CArchive", path: "CArchive", linkerSettings: links + [.linkedLibrary("z")]),
        .target(name: "ArchiveCore", dependencies: ["CArchive"], path: "ArchiveCore"),
        .target(name: "SevenZipSupport", dependencies: ["ArchiveCore"], path: "SevenZipSupport"),
        .target(name: "ArchiveUI", dependencies: ["ArchiveCore"], path: "ArchiveUI"),
    ])
