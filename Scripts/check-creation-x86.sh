#!/bin/bash
# Exercise the Intel core and helper even when SwiftPM only ships an arm64 test host.
set -euo pipefail
source "$(dirname "$0")/env.sh"
: "${LOOKZIP_NATIVE_7ZIP:?Set the absolute path to the Universal LookZip7z test helper}"
[[ -s Vendor/libarchive/liblookarchive.a ]] || { echo 'Build pinned libarchive first.' >&2; exit 1; }
scratch=$(mktemp -d "$LOOKZIP_BUILD/intel-creation.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
lipo "$LOOKZIP_NATIVE_7ZIP" -thin x86_64 -output "$scratch/LookZip7z"
codesign --verify --strict "$scratch/LookZip7z"
args=(-c release --triple "x86_64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}")
spm build "${args[@]}" --target ArchiveCore
bin=$(spm build "${args[@]}" --show-bin-path)
cat > "$scratch/RoundTrip.swift" <<'SWIFT'
import ArchiveCore
import Foundation

@main struct RoundTrip {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let helper = SevenZipProcessRunner(executable: root.appendingPathComponent("LookZip7z"))
        let engine = LibArchiveEngine(deflate64: helper, protectedDecoder: helper, sevenZipWriter: helper)
        let file = root.appendingPathComponent("样本🍎.txt")
        let bytes = Data(String(repeating: "LookZip 归档\n", count: 32_768).utf8)
        try bytes.write(to: file)
        for method in ZIPEncryption.allCases {
            let password = "示例🍎" + UUID().uuidString
            let target = root.appendingPathComponent("sample-\(method).zip")
            let created = try await engine.create(request: .init([file], to: target,
                password: password, zipEncryption: method))
            let output = try await engine.extract(request: .init(.init(created.url), to: root, password: password))
            guard try Data(contentsOf: output.url.appendingPathComponent(file.lastPathComponent)) == bytes
            else { throw ArchiveIssue.damaged }
            print("x86_64 ZIP passed", method)
        }
        var random = Data(count: 192 << 10)
        random.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        try random.write(to: file)
        for format in [CreationFormat.zip, .sevenZip] {
            let password = "示例🍎" + UUID().uuidString
            let target = root.appendingPathComponent("split." + format.rawValue)
            let entry = try await engine.create(request: .init([file], to: target,
                format: format, password: password, volumeSize: 65536)).url
            guard try ArchiveSnapshot.archive(entry).volumeNames.count >= 3 else { throw ArchiveIssue.damaged }
            let out = try await engine.extract(request: .init(.init(entry), to: root, password: password))
            guard try Data(contentsOf: out.url.appendingPathComponent(file.lastPathComponent)) == random
            else { throw ArchiveIssue.damaged }
            print("x86_64 encrypted volumes passed", format)
        }
        try bytes.write(to: file)
        for level in [1, 6, 9] {
            for encrypted in [false, true] {
                let password = encrypted ? "示例🍎" + UUID().uuidString : nil
                let target = root.appendingPathComponent("sample-\(level)-\(encrypted).7z")
                let created = try await engine.create(request: .init([file], to: target, level: level,
                    format: .sevenZip, password: password))
                if encrypted {
                    do {
                        for try await _ in engine.scan(request: .init(created.url)) {}
                        throw ArchiveIssue.damaged
                    } catch ArchiveIssue.password {}
                }
                let output = try await engine.extract(request: .init(.init(created.url), to: root, password: password))
                guard try Data(contentsOf: output.url.appendingPathComponent(file.lastPathComponent)) == bytes
                else { throw ArchiveIssue.damaged }
                print("x86_64 roundtrip passed", level, "encrypted", encrypted)
            }
        }
    }
}
SWIFT
swiftc -O -swift-version 6 -target "x86_64-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" -parse-as-library \
    -I "$bin/Modules" -I "$bin/CArchive.build" -I Packages/CArchive/include \
    "$scratch/RoundTrip.swift" Packages/SevenZipSupport/SevenZipProcessRunner.swift \
    "$bin/ArchiveCore.build/"*.swift.o "$bin/CArchive.build/"*.c.o \
    Vendor/libarchive/liblookarchive.a -lz -lbz2 -llzma -lexpat -liconv -lsqlite3 -framework Security \
    -o "$scratch/RoundTrip"
if [[ ${1:-} == --export ]]; then
    # Copy only the standalone probe and its helper, never test inputs or passwords.
    destination=${2:?Supply a new directory for the Intel probe}
    mkdir -m 700 "$destination"
    cp "$scratch/"{RoundTrip,LookZip7z} "$destination/"
else
    arch -x86_64 "$scratch/RoundTrip" "$scratch"
fi
