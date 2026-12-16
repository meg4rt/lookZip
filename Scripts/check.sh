#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
app=.build/LookZip.app
ql="$app/Contents/PlugIns/LookZipPreview.appex"
plutil -lint "$app/Contents/Info.plist" "$ql/Contents/Info.plist"
codesign --verify --deep --strict "$app"
for binary in "$app/Contents/MacOS/LookZip" "$ql/Contents/MacOS/LookZipPreview";do
  lipo -archs "$binary"
  xcrun vtool -show-build "$binary" | grep minos
  otool -L "$binary" | grep -E 'libarchive|libsqlite' || true
done
codesign -d --entitlements :- "$ql" 2>/dev/null | plutil -p -
if [[ ${1:-} == --finder ]];then
  open "$app"
  sleep 2
  pluginkit -m -v -i app.lookzip.mac.preview
  python3 Scripts/samples.py 1000
  qlmanage -p .build/catalog-1000.zip
fi
