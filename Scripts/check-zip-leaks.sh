#!/bin/bash
# Run against the pinned macOS library. Only the disposable child changes RLIMIT_FSIZE.
set -euo pipefail
source "$(dirname "$0")/env.sh"
[[ -f Vendor/libarchive/liblookarchive.a ]] || { echo 'Run Scripts/vendor.sh first.' >&2; exit 2; }
work=$(mktemp -d "$LOOKZIP_BUILD/zip-audit.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
spm build -c release --target ArchiveCore
bin=$(spm build -c release --show-bin-path)
cat > "$work/Probe.swift" <<'SWIFT'
import ArchiveCore
import Darwin
import Foundation

@main struct ZIPAudit {
    static func run(_ scenario: String, root: URL) async throws {
        let engine = LibArchiveEngine()
        let fm = FileManager.default
        let src = root.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: src, withIntermediateDirectories: false)
        let output = root.appendingPathComponent("sample.zip")
        if scenario.hasPrefix("write-error") || scenario == "cancel-aes" {
            var data = Data(count: 512 << 10)
            data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try data.write(to: src.appendingPathComponent("input.bin"))
            let request = CompressionRequest([src], to: output,
                password: scenario == "write-error" ? nil : UUID().uuidString,
                zipEncryption: scenario == "write-error-legacy" ? .zipCrypto : .aes256)
            let cancel = scenario == "cancel-aes"
            if !cancel {
                signal(SIGXFSZ, SIG_IGN)
                var limits = rlimit()
                guard getrlimit(RLIMIT_FSIZE, &limits) == 0 else { throw ArchiveIssue.output }
                limits.rlim_cur = 32768
                guard setrlimit(RLIMIT_FSIZE, &limits) == 0 else { throw ArchiveIssue.output }
            }
            for _ in 0..<100 {
                let task = Task {
                    try await engine.create(request: request) { p in
                        if cancel && p.bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
                    }
                }
                do {
                    _ = try await task.value
                    throw ArchiveIssue.changed
                } catch ArchiveIssue.output where !cancel {
                } catch is CancellationError where cancel {}
                guard try fm.contentsOfDirectory(atPath: root.path) == ["files"] else { throw ArchiveIssue.changed }
            }
            return
        }
        let bytes = Data(repeating: 11, count: 128)
        for i in 0..<1000 { try bytes.write(to: src.appendingPathComponent("item-\(i).bin")) }
        let key = scenario == "plain" ? nil : UUID().uuidString
        let result = try await engine.create(request: .init(
            [src], to: output, verify: scenario != "create", password: key))
        if scenario == "roundtrip" {
            let folder = try await engine.extract(request: .init(.init(result.url), to: root, password: key)).url
            let files = try fm.contentsOfDirectory(atPath: folder.appendingPathComponent("files").path)
            guard files.count == 1000 else { throw ArchiveIssue.damaged }
        }
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        try await run(CommandLine.arguments[1], root: root)
        try await Task.sleep(for: .milliseconds(250))
        try Data().write(to: root.appendingPathComponent("ready"))
        for _ in 0..<600 {
            if FileManager.default.fileExists(atPath: root.appendingPathComponent("done").path) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw ArchiveIssue.helperTimeout
    }
}
SWIFT
swiftc -O -g -swift-version 6 -parse-as-library -target "$(uname -m)-apple-macosx${MACOSX_DEPLOYMENT_TARGET}" \
  -I "$bin/Modules" -I "$bin/CArchive.build" -I Packages/CArchive/include \
  "$work/Probe.swift" "$bin/ArchiveCore.build/"*.swift.o "$bin/CArchive.build/"*.c.o \
  Vendor/libarchive/liblookarchive.a -lz -lbz2 -llzma -lexpat -liconv -lsqlite3 -framework Security \
  -o "$work/Probe"
failed=0
for scenario in plain create verify roundtrip write-error write-error-aes write-error-legacy cancel-aes; do
  dir="$work/$scenario"
  mkdir "$dir"
  "$work/Probe" "$scenario" "$dir" &
  pid=$!
  deadline=$((SECONDS + 180))
  while [[ ! -f "$dir/ready" ]]; do
    if (( SECONDS >= deadline )); then
      kill "$pid" 2>/dev/null || true
      wait "$pid" || true
      echo "Timed out waiting for $scenario" >&2
      exit 2
    fi
    if ! kill -0 "$pid" 2>/dev/null; then wait "$pid"; exit 2; fi
    sleep 0.1
  done
  echo "$scenario"
  result=0
  leaks -quiet -readonlyContent "$pid" > "$dir/report" 2>&1 || result=$?
  touch "$dir/done"
  wait "$pid"
  head -n 3 "$dir/report"
  if [[ $result != 0 ]] || ! grep -q ' 0 leaks for 0 total leaked bytes' "$dir/report"; then failed=1; fi
done
exit "$failed"
