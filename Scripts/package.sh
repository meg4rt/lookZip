#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
mode=${1:---local}
version=$(plutil -extract CFBundleShortVersionString raw LookZip/Info.plist)
if [[ $mode == --release ]];then
  : "${DEVELOPER_ID:?Set Developer ID Application identity}" "${NOTARY_PROFILE:?Set notarytool profile}"
  [[ -f Vendor/libarchive/liblookarchive.a && -s Vendor/Licenses/libarchive.txt ]] || { echo 'Build the pinned engine first';exit 1; }
  name=LookZip-${version}-universal
elif [[ $mode == --local ]];then name=LookZip-${version}-dev-universal
else exit 2;fi
Scripts/build.sh
if [[ $mode == --release ]];then
  for binary in .build/LookZip.app/Contents/MacOS/LookZip .build/LookZip.app/Contents/PlugIns/LookZipPreview.appex/Contents/MacOS/LookZipPreview;do
    if otool -L "$binary" | grep -Eq 'libarchive|/opt/homebrew|/usr/local';then echo 'Unexpected dynamic dependency';exit 1;fi
  done
fi
mkdir -p Release
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
ditto .build/LookZip.app "$stage/LookZip.app"
ln -s /Applications "$stage/Applications"
dmg="Release/$name.dmg"
hdiutil makehybrid -hfs -hfs-volume-name LookZip -o "$stage.dmg" "$stage"
hdiutil convert "$stage.dmg" -format UDZO -o "$dmg" -ov
if [[ $mode == --local ]];then
  ditto -c -k --keepParent --norsrc .build/LookZip.app "Release/$name.zip"
  unzip -tq "Release/$name.zip"
fi
if [[ $mode == --release ]];then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$dmg"
  xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$dmg"
  xcrun stapler validate "$dmg"
fi
hdiutil verify "$dmg"
(cd Release && shasum -a 256 "$name".* > SHA256SUMS)
