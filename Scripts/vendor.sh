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
    export CPPFLAGS="-I$xz -isysroot $sdk -arch $arch"
    export LDFLAGS="-arch $arch -isysroot $sdk -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
    # libtool's kern.argmax probe may return an empty value in restricted shells.
    export lt_cv_sys_max_cmd_len=32768
    # New SDKs advertise the optional multi-threaded XZ encoder, but Ventura's
    # liblzma lacks lzma_cputhreads. Keep XZ decoding and the single-thread encoder.
    export ac_cv_lzma_has_mt=no
    "$src/configure" \
      --disable-shared --enable-static \
      --disable-bsdtar --disable-bsdcpio --disable-bsdcat --disable-bsdunzip \
      --without-openssl --without-nettle --without-lz4 --without-zstd \
      --without-xml2 --without-expat --without-libb2 \
      --with-zlib --with-bz2lib --with-lzma
    grep -Eq '^#define HAVE_LZMA_H 1' config.h
    if grep -q '^#define HAVE_LZMA_STREAM_ENCODER_MT ' config.h; then
      echo "Unexpected multi-threaded liblzma requirement" >&2
      exit 1
    fi
    make -j4 libarchive.la
  )
done
lipo -create "$work/arm64/.libs/libarchive.a" "$work/x86_64/.libs/libarchive.a" -output "$work/liblookarchive.a"
slices=" $(lipo -archs "$work/liblookarchive.a") "
for arch in arm64 x86_64; do
  [[ "$slices" == *" $arch "* ]] || { echo "Missing $arch in libarchive" >&2; exit 1; }
done
cp "$src/COPYING" Vendor/Licenses/libarchive.txt
mv "$work/liblookarchive.a" "$root/liblookarchive.a"
lipo -info "$root/liblookarchive.a"
