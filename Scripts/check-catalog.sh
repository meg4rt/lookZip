#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
LOOKZIP_CATALOG_RESOURCES=1 Scripts/test.sh -c release --filter catalogResourceRegression
LOOKZIP_CATALOG_RESOURCES=1 Scripts/test.sh -c release --filter directoryIndexResourceRegression
