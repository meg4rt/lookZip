// swift-tools-version: 6.0
import PackageDescription

let core: Target.Dependency = .product(name: "ArchiveCore", package: "Packages")
let helper: Target.Dependency = .product(name: "SevenZipSupport", package: "Packages")
let ui: Target.Dependency = .product(name: "ArchiveUI", package: "Packages")
let package = Package(
    name: "LookZip", platforms: [.macOS(.v14)], dependencies: [.package(path: "Packages")],
    targets: [
        .executableTarget(
            name: "LookZip", dependencies: [core, ui, helper], path: "LookZip", exclude: ["Info.plist", "Resources"]),
        .executableTarget(
            name: "LookZipPreview", dependencies: [core, ui], path: "LookZipPreview",
            exclude: ["Info.plist", "LookZipPreview.entitlements"],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]),
        .executableTarget(
            name: "LookZipBench", dependencies: [core], path: "Benchmarks", sources: ["Bench.swift"]),
        .testTarget(name: "LookZipTests", dependencies: [core, ui, helper, "LookZip", "LookZipPreview"], path: "Tests"),
    ])
