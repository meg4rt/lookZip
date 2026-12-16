#!/bin/bash
# Private validation build. The ordinary build and release scripts never embed this helper.
set -euo pipefail
source "$(dirname "$0")/env.sh"
source Scripts/signing.sh
[[ $# == 2 ]] || { echo 'Usage: Scripts/try-sevenzip.sh ARM64.tar.xz X64.tar.xz' >&2; exit 2; }
stage=$(mktemp -d "$PWD/.build/sevenzip.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
python3 Scripts/probe-sevenzip.py "$1" "$2" --stage "$stage" --identity "$identity"
LOOKZIP_TEST_7ZZ="$stage/7zz" Scripts/test.sh -c release
LOOKZIP_TEST_7ZZ="$stage/7zz" LOOKZIP_HELPER_RESOURCES=1 Scripts/test.sh -c release --filter isolatedHelperResourceAudit
Scripts/build.sh
app="$stage/LookZip.app"
ditto .build/LookZip.app "$app"
for info in "$app/Contents/Info.plist" "$app/Contents/PlugIns/LookZipPreview.appex/Contents/Info.plist"; do
  plutil -replace CFBundleShortVersionString -string 1.0.6 "$info"
  plutil -replace CFBundleVersion -string 7 "$info"
done
codesign "${sign[@]}" --entitlements LookZipPreview/LookZipPreview.entitlements "$app/Contents/PlugIns/LookZipPreview.appex"
plutil -insert LookZipExperimental7zz -bool YES "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'LookZip (7zz Test)' "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Helpers"
cp "$stage/7zz" "$app/Contents/Helpers/7zz"
cp "$stage/7-Zip-readme.txt" "$app/Contents/Resources/"
printf '\n\n7-Zip 26.06 · Local test build\nhttps://github.com/ip7z/7zip/releases/tag/26.06\n' >> "$app/Contents/Resources/Licenses.txt"
cat "$stage/7-Zip.txt" >> "$app/Contents/Resources/Licenses.txt"
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
lipo -archs "$app/Contents/Helpers/7zz"
result=$(mktemp -d "$PWD/.build/experiment.XXXXXXXX")
mv "$app" "$result/LookZip.app"
echo "$result/LookZip.app"
