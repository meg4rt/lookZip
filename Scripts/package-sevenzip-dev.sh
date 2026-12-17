#!/bin/bash
# Build a development-only disk image from the signed 7zz experiment.
set -euo pipefail
source "$(dirname "$0")/env.sh"
LOOKZIP_SIGNING=development
source Scripts/signing.sh
app=${1:?Pass the LookZip.app path printed by Scripts/try-sevenzip.sh}
[[ $(plutil -extract LookZipExperimental7zz raw "$app/Contents/Info.plist") == true ]]
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mkdir -p Release
tmp=$(mktemp -d "${TMPDIR:-/private/tmp}/lookzip-7zz-dmg.XXXXXXXX")
mounted=0
cleanup_lookzip_image() {
  if [[ $mounted == 1 ]]; then hdiutil detach "$tmp/volume" || return 1; fi
  rm -rf "$tmp"
}
trap cleanup_lookzip_image EXIT
stage="$tmp/stage"
mkdir "$stage"
ditto --norsrc --noextattr "$app" "$stage/LookZip.app"
ln -s /Applications "$stage/Applications"
for component in "$stage/LookZip.app" "$stage/LookZip.app/Contents/PlugIns/LookZipPreview.appex" "$stage/LookZip.app/Contents/Helpers/7zz" "$stage/LookZip.app/Contents/Helpers/LookZip7z"; do
  codesign --verify --strict --all-architectures -R="certificate leaf = H\"$identity\"" "$component"
done
codesign --verify --strict --deep "$stage/LookZip.app"
dmg="LookZip-$version-7zz-dev-universal.dmg"
hdiutil create -fs HFS+ -format UDZO -volname LookZip -srcfolder "$stage" "$tmp/$dmg"
codesign --force --sign "$identity" --identifier app.lookzip.mac.7zz.dev.dmg "$tmp/$dmg"
codesign --verify --strict -R="certificate leaf = H\"$identity\"" "$tmp/$dmg"
hdiutil verify "$tmp/$dmg"
mkdir "$tmp/volume"
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/volume" "$tmp/$dmg"
mounted=1
bundle="$tmp/volume/LookZip.app"
extension="$bundle/Contents/PlugIns/LookZipPreview.appex"
for component in "$bundle" "$extension" "$bundle/Contents/Helpers/7zz" "$bundle/Contents/Helpers/LookZip7z"; do
  codesign --verify --strict --all-architectures -R="certificate leaf = H\"$identity\"" "$component"
done
codesign --verify --strict --deep "$bundle"
codesign -d --entitlements :- "$extension" > "$tmp/entitlements.plist" 2>/dev/null
for key in com.apple.security.app-sandbox com.apple.security.files.user-selected.read-only; do
  [[ $(/usr/libexec/PlistBuddy -c "Print :$key" "$tmp/entitlements.plist") == true ]]
done
hdiutil detach "$tmp/volume"
mounted=0
mv "$tmp/$dmg" "Release/$dmg"
(cd Release && shasum -a 256 "$dmg")
