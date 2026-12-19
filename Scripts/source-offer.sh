#!/bin/bash
# Ship only build inputs and public project files. Never archive the workspace wholesale.
set -euo pipefail
source "$(dirname "$0")/env.sh"
output=${1:-Release/LookZip-$(plutil -extract CFBundleShortVersionString raw LookZip/Info.plist)-source.tar.gz}
sevenzip=${LOOKZIP_7ZIP_SOURCE:-"$PWD/.build/7z2606-src.tar.xz"}
if [[ ! -f "$sevenzip" && -z ${LOOKZIP_7ZIP_SOURCE:-} ]]; then sevenzip=Vendor/7zip/7z2606-src.tar.xz; fi
archive=Vendor/libarchive/libarchive-3.8.11.tar.xz
printf '%s  %s\n' a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4 "$sevenzip" | shasum -a 256 -c -
printf '%s  %s\n' a3dc0872b1b39da34dc18ef1b944f0f11ffd37425d70ae04be679279f1cf43d2 "$archive" | shasum -a 256 -c -
stage=$(mktemp -d "$LOOKZIP_BUILD/source-offer.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/LookZip/Vendor/7zip"
export COPYFILE_DISABLE=1
# Include new source files even in an uncommitted development build.
files=(Package.swift project.yml README.md README_ZH.md Release/ReleaseNotes.md
       LookZip/*.swift LookZip/Info.plist LookZip/Resources/{AppIcon.icns,Licenses.txt,7z.sfx}
       LookZipPreview/*.swift LookZipPreview/{Info.plist,LookZipPreview.entitlements}
       LookZip.xcodeproj/project.pbxproj LookZip.xcodeproj/xcshareddata/xcschemes/*.xcscheme
       Packages/Package.swift Packages/*/*.swift Packages/CArchive/{Bridge.c,module.modulemap,include/CArchive.h}
       Native/SevenZipWriter.cpp Native/SevenZipReader.inc Scripts/*.sh Scripts/*.py Scripts/icon.swift
       Scripts/NativeTests/*.cpp Scripts/NativeTests/*.py Scripts/NativeTests/Fixtures/{SHA256SUMS,*.7z,*.zip,split.7z.00[1-4]} Benchmarks/Bench.swift Tests/*/*.swift
       Vendor/Licenses/libarchive.txt Vendor/libarchive/zip-cleanup.patch Vendor/libarchive/{zstd-1.5.7,lz4-1.10.0}.tar.gz
       Docs/构建发布指南.md Docs/第三方许可说明.md Docs/LookZip与Keka互操作测试.md)
for file in "${files[@]}"; do [[ -f "$file" && ! -L "$file" ]]; done
tar -cf - "${files[@]}" | tar -xf - -C "$stage/LookZip"
cp "$sevenzip" "$stage/LookZip/Vendor/7zip/7z2606-src.tar.xz"
cp "$archive" "$stage/LookZip/Vendor/libarchive/libarchive-3.8.11.tar.xz"
mkdir -p "$(dirname "$output")"
tar -czf "$output" -C "$stage" LookZip
shasum -a 256 "$output"
