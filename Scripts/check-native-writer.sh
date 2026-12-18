#!/bin/bash
# Reuse the exact Format7zF objects from build-native-sevenzip.sh.
set -euo pipefail
source "$(dirname "$0")/env.sh"
src=${1:?Supply the extracted SDK root with compiled Format7zF objects}
arch=$(uname -m)
target=arm64
if [[ $arch == x86_64 ]]; then target=x64; fi
work=$(mktemp -d "$LOOKZIP_BUILD/native-audit.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
for test in Harness fdtest; do
    flags=(-g)
    # The fault injector supplies its own allocator and stays uninstrumented.
    if [[ $test == Harness && ${LOOKZIP_NATIVE_ASAN:-0} == 1 ]]; then
        flags+=(-fsanitize=address -fno-omit-frame-pointer)
    fi
    xcrun clang++ -arch "$arch" -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -std=c++17 -O2 "${flags[@]}" -DZ7_EXTERNAL_CODECS \
        -I"$src/CPP" -I"$PWD" "Scripts/NativeTests/$test.cpp" \
        "$src/CPP/7zip/Bundles/Format7zF/b/m_$target/"*.o -o "$work/$test"
done
python3 Scripts/NativeTests/audit.py "$work"
