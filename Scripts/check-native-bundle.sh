#!/bin/bash
set -euo pipefail
app=${1:-.build/LookZip.app}
helper="$app/Contents/Helpers/LookZip7z"
preview="$app/Contents/PlugIns/LookZipPreview.appex"
printf '%s  %s\n' 73af2700392aa92bc9342ae63844dfeed157d8d68bd356326a9bddb5e9e312d7 "$app/Contents/Resources/7z.sfx" | shasum -a 256 -c -
[[ -x "$helper" && ! -L "$helper" && ! -e "$preview/Contents/Helpers" ]]
[[ $(plutil -extract LookZipNative7Zip raw "$app/Contents/Info.plist") == true ]]
[[ $(find "$app/Contents/Helpers" -mindepth 1 -maxdepth 1 -print) == "$helper" ]]
[[ -z $(find "$app" -iname '7zz*' -print) ]]
codesign --verify --deep --strict --all-architectures "$app"
for component in "$helper" "$preview"; do
  codesign --verify --strict --all-architectures "$component"
done
arches=" $(lipo -archs "$helper") "
[[ "$arches" == *" arm64 "* && "$arches" == *" x86_64 "* ]]
deps=$(otool -arch all -L "$helper")
if grep -Eq '/opt/homebrew/|/usr/local/|@rpath/' <<<"$deps"; then exit 1; fi
for notice in '7-Zip Copyright' 'GNU LESSER GENERAL PUBLIC LICENSE' 'unRAR license restriction' 'BSD 3-clause'; do
  grep -Fqi "$notice" "$app/Contents/Resources/Licenses.txt"
done
echo 'Verified LookZip7z, preview isolation, signatures and notices.'
