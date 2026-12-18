#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${LOOKZIP_NATIVE_7ZIP:?Set the absolute path to the test helper}"
[[ "$LOOKZIP_NATIVE_7ZIP" = /* && -x "$LOOKZIP_NATIVE_7ZIP" ]] || exit 2
echo "CREATE format round seconds output_bytes cpu_percent host_peak_bytes child_peak_bytes"
for mode in zip 7z encrypted; do
    LOOKZIP_CREATE_BENCH="$mode" Scripts/test.sh -c release --filter creationBenchmark
done
