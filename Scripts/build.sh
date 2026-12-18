#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
source Scripts/signing.sh
# Assemble in an empty directory so an older helper cannot enter a new bundle.
stage=$(mktemp -d "$PWD/.build/app.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/LookZip.app"
ql="$app/Contents/PlugIns/LookZipPreview.appex"
mkdir -p "$app/Contents/"{MacOS,Resources} "$ql/Contents/MacOS"
arches=(arm64 x86_64)
if [[ ${1:-} == --native ]];then arches=("$(uname -m)");fi
bins=(); extensions=()
for arch in "${arches[@]}";do
  args=(-c release --triple "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET}")
  spm build "${args[@]}"
  bin=$(spm build "${args[@]}" --show-bin-path)
  for executable in LookZip LookZipPreview LookZipBench; do
    minos=$(xcrun vtool -arch "$arch" -show-build "$bin/$executable" | awk '$1=="minos" {print $2}')
    if [[ "$minos" != "$MACOSX_DEPLOYMENT_TARGET" ]]; then
      echo "Unexpected minimum macOS $minos for $executable ($arch)" >&2
      exit 1
    fi
    imports=$(nm -arch "$arch" -u "$bin/$executable")
    if grep -Eq '_(lzma_cputhreads|lzma_stream_encoder_mt)$' <<<"$imports"; then
      echo "Incompatible liblzma dependency in $executable ($arch). Rebuild with Scripts/vendor.sh" >&2
      exit 1
    fi
    deps=$(otool -L "$bin/$executable")
    if grep -Eq '^[[:space:]]+(/opt/homebrew/|/usr/local/)' <<<"$deps"; then
      echo "Unexpected third-party dependency in $executable ($arch)" >&2
      exit 1
    fi
    if [[ $engine == pinned-* ]] && grep -Eq '/libarchive[^/]*\.dylib' <<<"$deps"; then
      echo "System libarchive linked in pinned build of $executable ($arch)" >&2
      exit 1
    fi
  done
  mkdir -p ".build/$arch"
  cp "$bin/LookZipBench" ".build/$arch/LookZipBench"
  bins+=("$bin/LookZip");extensions+=("$bin/LookZipPreview")
done
lipo -create "${bins[@]}" -output "$app/Contents/MacOS/LookZip"
lipo -create "${extensions[@]}" -output "$ql/Contents/MacOS/LookZipPreview"
cp LookZip/Info.plist "$app/Contents/"
cp LookZipPreview/Info.plist "$ql/Contents/"
cp LookZip/Resources/* "$app/Contents/Resources/"
if [[ $engine == pinned-* ]]; then
  [[ -s Vendor/Licenses/libarchive.txt ]]
  cp Vendor/Licenses/libarchive.txt "$app/Contents/Resources/Licenses.txt"
fi
Scripts/build-native-sevenzip.sh "$stage"
mkdir -p "$app/Contents/Helpers"
ditto --norsrc --noextattr "$stage/LookZip7z" "$app/Contents/Helpers/LookZip7z"
printf '\n\nLookZip7z · 7-Zip 26.06 · https://github.com/ip7z/7zip/releases/tag/26.06\n' >> "$app/Contents/Resources/Licenses.txt"
cat "$stage/Native-Licenses.txt" >> "$app/Contents/Resources/Licenses.txt"
codesign "${sign[@]}" --entitlements LookZipPreview/LookZipPreview.entitlements "$ql"
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
for item in "$app/Contents/MacOS/LookZip" "$ql/Contents/MacOS/LookZipPreview";do for slice in "${arches[@]}";do [[ " $(lipo -archs "$item") " == *" $slice "* ]];done; lipo -info "$item";done
Scripts/check-native-bundle.sh "$app"
# Publish only a verified build. Keep the old output until assembly succeeds.
previous="$stage/previous.app"
if [[ -e .build/LookZip.app ]]; then mv .build/LookZip.app "$previous"; fi
if ! mv "$app" .build/LookZip.app; then
  if [[ -d "$previous" ]]; then mv "$previous" .build/LookZip.app; fi
  exit 1
fi
