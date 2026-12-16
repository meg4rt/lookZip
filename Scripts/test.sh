#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
spm test "$@"
