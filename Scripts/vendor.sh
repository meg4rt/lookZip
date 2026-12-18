#!/bin/bash
# Build an audited release tarball against the macOS SDK. No Homebrew dylibs at runtime.
set -euo pipefail
source "$(dirname "$0")/env.sh"
version=3.8.11
sha=a3dc0872b1b39da34dc18ef1b944f0f11ffd37425d70ae04be679279f1cf43d2
root="$PWD/Vendor/libarchive"
mkdir -p "$root" Vendor/Licenses .build
file="libarchive-$version.tar.xz"
if [[ ! -f "$root/$file" ]]; then
  curl --fail --location --proto '=https' --retry 2 "https://www.libarchive.org/downloads/$file" -o "$root/$file.part"
  printf '%s  %s\n' "$sha" "$root/$file.part" | shasum -a 256 -c -
  mv "$root/$file.part" "$root/$file"
fi
printf '%s  %s\n' "$sha" "$root/$file" | shasum -a 256 -c -
work=$(mktemp -d "$PWD/.build/vendor.XXXXXX")
trap 'rm -rf "$work"' EXIT
tar -xf "$root/$file" -C "$work"
fetch_codec() {
  local file="$root/$1.tar.gz" hash="$2"
  if [[ ! -f "$file" ]]; then
    curl -fLsS --proto '=https' --retry 2 --max-time 360 "$3" -o "$file.part"
    printf '%s  %s\n' "$hash" "$file.part" | shasum -a 256 -c -
    mv "$file.part" "$file"
  fi
  printf '%s  %s\n' "$hash" "$file" | shasum -a 256 -c -
  tar -xf "$file" -C "$work"
}
fetch_codec zstd-1.5.7 37d7284556b20954e56e1ca85b80226768902e2edabd3b649e9e72c0c9012ee3 https://codeload.github.com/facebook/zstd/tar.gz/refs/tags/v1.5.7
fetch_codec lz4-1.10.0 537512904744b35e232912055ccf8ec66d768639ff3abe5788d90d792ec5f48b https://codeload.github.com/lz4/lz4/tar.gz/refs/tags/v1.10.0
src="$work/libarchive-$version"
# Patch only the verified, freshly extracted source tree.
(cd "$src" && patch -f -F 0 -p1 < "$root/zip-cleanup.patch")
sdk=$(xcrun --sdk macosx --show-sdk-path)
xz=${XZ_INCLUDE:-/opt/homebrew/opt/xz/include}
[[ -f "$xz/lzma.h" ]] || { echo 'Set XZ_INCLUDE to the xz headers directory';exit 1; }
for arch in arm64 x86_64; do
  build="$work/$arch";mkdir "$build"
  (
    cd "$build"
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    export CC="$(xcrun -f clang)"
    export CFLAGS="-O2 -arch $arch -isysroot $sdk -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    zstd="$work/zstd-1.5.7/lib"
    lz4="$work/lz4-1.10.0/lib"
    mkdir codecs
    (
      cd codecs
      "$CC" $CFLAGS -O2 -DZSTD_DISABLE_ASM -DZSTD_LEGACY_SUPPORT=0 -c "$zstd"/{common,compress,decompress,dictBuilder}/*.c
      xcrun libtool -static -o ../libzstd.a ./*.o
      "$CC" $CFLAGS -O2 -c "$lz4"/{lz4,lz4hc,lz4frame,xxhash}.c
      xcrun libtool -static -o ../liblz4.a lz4.o lz4hc.o lz4frame.o xxhash.o
    )
    export CPPFLAGS="-I$xz -I$zstd -I$lz4 -isysroot $sdk -arch $arch"
    export LDFLAGS="-L$build -arch $arch -isysroot $sdk -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    # libtool's kern.argmax probe may return an empty value in restricted shells.
    export lt_cv_sys_max_cmd_len=32768
    # New SDKs advertise the optional multi-threaded XZ encoder, but Ventura's
    # liblzma lacks lzma_cputhreads. Keep XZ decoding and the single-thread encoder.
    export ac_cv_lzma_has_mt=no
    "$src/configure" \
      --disable-shared --enable-static \
      --disable-bsdtar --disable-bsdcpio --disable-bsdcat --disable-bsdunzip \
      --without-openssl --without-nettle --with-lz4 --with-zstd \
      --without-xml2 --with-expat --without-libb2 \
      --with-zlib --with-bz2lib --with-lzma
    grep -Eq '^#define HAVE_LZMA_H 1' config.h
    if grep -q '^#define HAVE_LZMA_STREAM_ENCODER_MT ' config.h; then
      echo "Unexpected multi-threaded liblzma requirement" >&2
      exit 1
    fi
    for lib in LZ4 ZSTD EXPAT; do grep -q "^#define HAVE_LIB${lib} 1" config.h; done
    make -j4 libarchive.la
    xcrun libtool -static -o complete.a .libs/libarchive.a liblz4.a libzstd.a
  )
done
lipo -create "$work/arm64/complete.a" "$work/x86_64/complete.a" -output "$work/liblookarchive.a"
slices=" $(lipo -archs "$work/liblookarchive.a") "
for arch in arm64 x86_64; do
  [[ "$slices" == *" $arch "* ]] || { echo "Missing $arch in libarchive" >&2; exit 1; }
done
{
  cat "$src/COPYING"
  printf '\nZstandard 1.5.7\n'
  cat "$work/zstd-1.5.7/LICENSE"
  printf '\nLZ4 1.10.0\n'
  cat "$work/lz4-1.10.0/lib/LICENSE"
} > Vendor/Licenses/libarchive.txt
mv "$work/liblookarchive.a" "$root/liblookarchive.a"
lipo -info "$root/liblookarchive.a"
