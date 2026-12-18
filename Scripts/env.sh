#!/bin/bash
cd "$(dirname "${BASH_SOURCE[0]}")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/swift-cache"
export MACOSX_DEPLOYMENT_TARGET=13.0
engine=system
if [[ -f Vendor/libarchive/liblookarchive.a ]]; then
  engine="pinned-$(shasum -a 256 Vendor/libarchive/liblookarchive.a | cut -c1-16)"
fi
# Keep SwiftPM intermediates on a local, user-private filesystem for removable workspaces.
export LOOKZIP_BUILD=${LOOKZIP_BUILD:-"${TMPDIR:-/private/tmp}/lookzip-$(id -u)-$(printf %s "$PWD" | cksum | cut -d' ' -f1)-$engine"}
mkdir -p -m 700 "$LOOKZIP_BUILD"
[[ -O "$LOOKZIP_BUILD" && ! -L "$LOOKZIP_BUILD" ]] || exit 1
mkdir -p .build/{clang-cache,swift-cache,cache,config,security}
spm() {
  local verb="$1"; shift
  swift "$verb" --scratch-path "$LOOKZIP_BUILD" --build-system native --disable-sandbox --cache-path "$PWD/.build/cache" --config-path "$PWD/.build/config" --security-path "$PWD/.build/security" "$@"
}
