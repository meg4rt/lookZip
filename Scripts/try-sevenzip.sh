#!/bin/bash
# Legacy entry point. External CLI packages are no longer needed.
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build.sh
LOOKZIP_NATIVE_7ZIP="$PWD/.build/LookZip.app/Contents/Helpers/LookZip7z" Scripts/test-native-sevenzip.sh
echo "$PWD/.build/LookZip.app"
