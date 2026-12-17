#!/bin/bash
# Private validation build. The ordinary build and release scripts never embed this helper.
set -euo pipefail
source "$(dirname "$0")/env.sh"
source Scripts/signing.sh
[[ $# == 2 ]] || { echo 'Usage: Scripts/try-sevenzip.sh ARM64.tar.xz X64.tar.xz' >&2; exit 2; }
stage=$(mktemp -d "$PWD/.build/sevenzip.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
python3 Scripts/probe-sevenzip.py "$1" "$2" --stage "$stage" --identity "$identity"
Scripts/build-native-sevenzip.sh "$stage"
# Keep AppKit save panels out of the long-running test process. SwiftPM can
# exit successfully before Swift Testing finishes when a panel is torn down.
run_experiment_tests() {
  LOOKZIP_TEST_7ZZ="$stage/7zz" Scripts/test.sh -c release "$@" 2>&1 | tee "$stage/test.log"
  grep -Eq 'Test run with [1-9][0-9]* tests? .*passed' "$stage/test.log" || {
    echo "Swift Testing did not report a completed run." >&2
    return 1
  }
}
panel_tests='createSevenZipPanel|creationAccessoryLayout'
run_experiment_tests --skip "$panel_tests"
run_experiment_tests --filter "$panel_tests"
LOOKZIP_HELPER_RESOURCES=1 run_experiment_tests --filter isolatedHelperResourceAudit
Scripts/build.sh
app="$stage/LookZip.app"
ditto .build/LookZip.app "$app"
for info in "$app/Contents/Info.plist" "$app/Contents/PlugIns/LookZipPreview.appex/Contents/Info.plist"; do
  plutil -replace CFBundleVersion -string 19 "$info"
done
codesign "${sign[@]}" --entitlements LookZipPreview/LookZipPreview.entitlements "$app/Contents/PlugIns/LookZipPreview.appex"
plutil -insert LookZipExperimental7zz -bool YES "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'LookZip (7zz Test)' "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Helpers"
cp "$stage/7zz" "$stage/LookZip7z" "$app/Contents/Helpers/"
cp "$stage/7-Zip-readme.txt" "$app/Contents/Resources/"
printf '\n\n7-Zip 26.06 · Local test build\nhttps://github.com/ip7z/7zip/releases/tag/26.06\n' >> "$app/Contents/Resources/Licenses.txt"
cat "$stage/7-Zip.txt" >> "$app/Contents/Resources/Licenses.txt"
printf '\n\nLookZip7z · 7-Zip 26.06 Format7zF · https://github.com/ip7z/7zip/releases/tag/26.06\n' >> "$app/Contents/Resources/Licenses.txt"
cat "$stage/Native-Licenses.txt" >> "$app/Contents/Resources/Licenses.txt"
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict "$app"
lipo -archs "$app/Contents/Helpers/7zz"
result=$(mktemp -d "$PWD/.build/experiment.XXXXXXXX")
mv "$app" "$result/LookZip.app"
echo "$result/LookZip.app"
