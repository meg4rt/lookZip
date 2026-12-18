#!/bin/bash
# Rebuild from source instead of accepting an older experimental bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
exec Scripts/package.sh --local
