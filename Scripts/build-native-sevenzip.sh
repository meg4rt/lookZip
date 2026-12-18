#!/bin/bash
# Build the bundled native 7-Zip archive reader/writer for both app architectures.
set -euo pipefail
source "$(dirname "$0")/env.sh"
source Scripts/signing.sh
destination=${1:?Pass a private staging directory}
[[ -d "$destination" ]]
version=2606
checksum=a4e374c8f864f51df48c2cfd0e1413ec3b2ea030deae852d6a655402ebb61ac4
sourceFile=${LOOKZIP_7ZIP_SOURCE:-"$PWD/.build/7z${version}-src.tar.xz"}
work=$(mktemp -d "$LOOKZIP_BUILD/native7z.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ ! -f "$sourceFile" && -z ${LOOKZIP_7ZIP_SOURCE:-} && -f Vendor/7zip/7z2606-src.tar.xz ]]; then
    sourceFile="$PWD/Vendor/7zip/7z2606-src.tar.xz"
fi
if [[ ! -f "$sourceFile" ]]; then
    curl -fSL --retry 2 --max-time 300 --proto '=https' \
        "https://github.com/ip7z/7zip/releases/download/26.06/7z${version}-src.tar.xz" -o "$work/source.tar.xz"
    printf '%s  %s\n' "$checksum" "$work/source.tar.xz" | shasum -a 256 -c -
    cp "$work/source.tar.xz" "$sourceFile"
fi
printf '%s  %s\n' "$checksum" "$sourceFile" | shasum -a 256 -c -
tar -xf "$sourceFile" -C "$work"
bundle="$work/CPP/7zip/Bundles/Format7zF"
for arch in arm64 x86_64; do
    target=arm64
    if [[ $arch == x86_64 ]]; then target=x64; fi
    make -s -C "$bundle" -f "../../cmpl_mac_$target.mak" -j6 \
        MY_ARCH="-arch $arch -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    # Include the registration objects even if the linker sees no direct references.
    xcrun clang++ -arch "$arch" -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -std=c++17 -O2 -DZ7_EXTERNAL_CODECS \
        -I"$work/CPP" Native/SevenZipWriter.cpp "$bundle/b/m_$target/"*.o -o "$work/writer-$arch"
done
Scripts/check-native-writer.sh "$work"
lipo -create "$work/writer-arm64" "$work/writer-x86_64" -output "$destination/LookZip7z"
slices=" $(lipo -archs "$destination/LookZip7z") "
[[ "$slices" == *" arm64 "* && "$slices" == *" x86_64 "* ]]
for arch in arm64 x86_64; do
    minos=$(xcrun vtool -arch "$arch" -show-build "$destination/LookZip7z" | awk '$1 == "minos" {print $2}')
    [[ "$minos" == "$MACOSX_DEPLOYMENT_TARGET" ]] || {
        echo "Native helper minimum version $minos does not match $MACOSX_DEPLOYMENT_TARGET ($arch)" >&2
        exit 1
    }
done
codesign "${sign[@]}" --identifier app.lookzip.mac.sevenzip "$destination/LookZip7z"
codesign --verify --strict --all-architectures "$destination/LookZip7z"
{
    cat "$work/DOC/License.txt"
    printf '\n\n7-Zip README\n-------------\n'
    cat "$work/DOC/readme.txt"
    printf '\n\nLGPL\n----\n'
    cat "$work/DOC/copying.txt"
    printf '\n\nUnRAR restriction\n------------------\n'
    cat "$work/DOC/unRarLicense.txt"
} > "$destination/Native-Licenses.txt"
