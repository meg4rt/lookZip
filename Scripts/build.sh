#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
source Scripts/signing.sh
app="$PWD/.build/LookZip.app"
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
codesign "${sign[@]}" --entitlements LookZipPreview/LookZipPreview.entitlements "$ql"
codesign "${sign[@]}" "$app"
codesign --verify --deep --strict --verbose=2 "$app"
for item in "$app/Contents/MacOS/LookZip" "$ql/Contents/MacOS/LookZipPreview";do for slice in "${arches[@]}";do [[ " $(lipo -archs "$item") " == *" $slice "* ]];done; lipo -info "$item";done
