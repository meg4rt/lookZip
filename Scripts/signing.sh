#!/bin/bash
# Source from the build scripts. Never select a different certificate implicitly.
lookzip_select_signer() {
  local mode="$1" hashes count
  case "$mode" in
    development)
      hashes=$(/usr/bin/security find-identity -v -p codesigning |
        awk '/"Apple Development: / {print $2}' | sort -u)
      if [[ -n ${LOOKZIP_DEVELOPMENT_ID:-} ]]; then
        identity=$(printf '%s' "$LOOKZIP_DEVELOPMENT_ID" | tr '[:lower:]' '[:upper:]')
        if ! grep -Fxq -- "$identity" <<<"$hashes"; then
          echo "LOOKZIP_DEVELOPMENT_ID must match a valid Apple Development certificate SHA-1." >&2
          return 1
        fi
      else
        count=$(awk 'NF {n++} END {print n+0}' <<<"$hashes")
        if [[ "$count" != 1 ]]; then
          echo "Found $count Apple Development identities. Set LOOKZIP_DEVELOPMENT_ID or explicitly select LOOKZIP_SIGNING=adhoc." >&2
          return 1
        fi
        identity="$hashes"
      fi
      ;;
    adhoc) identity=- ;;
    distribution)
      identity=${DEVELOPER_ID:?Set Developer ID Application identity}
      [[ "$identity" != '-' ]] || return 1
      ;;
    *) echo "Unknown signing mode: $mode" >&2; return 2 ;;
  esac
  sign=(--force --sign "$identity" --options runtime)
  if [[ "$mode" == distribution ]]; then sign+=(--timestamp); fi
}
lookzip_select_signer "${LOOKZIP_SIGNING:-development}"
