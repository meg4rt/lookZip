#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${LOOKZIP_NATIVE_7ZIP:?Set the absolute path to the test helper}"
: "${LOOKZIP_RAR_FIXTURES:?Set the absolute path to the sample folder}"
LOOKZIP_ARCHIVE_LIFECYCLE=1 Scripts/test.sh -c release --filter archiveLifecycleRegression
