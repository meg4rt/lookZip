#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Do not mix process-wide heap and descriptor counts with unrelated tests.
LOOKZIP_CHECK_RESOURCES=1 Scripts/test.sh -c release --filter cancelledZIPWriterReleasesResources
