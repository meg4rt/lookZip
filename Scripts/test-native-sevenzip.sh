#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
: "${LOOKZIP_NATIVE_7ZIP:?Build the universal native helper first}"
[[ -x "$LOOKZIP_NATIVE_7ZIP" ]]
if [[ $# -gt 1 || ( $# == 1 && $1 != --fixtures ) ]]; then
  echo "Usage: $0 [--fixtures]" >&2
  exit 2
fi
work=$(mktemp -d "$LOOKZIP_BUILD/native-samples.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
if [[ ${1:-} == --fixtures ]]; then
  python3 Scripts/NativeTests/fixtures.py "$work/fixtures"
  export LOOKZIP_RAR_FIXTURES="$work/fixtures"
fi
LOOKZIP_NATIVE_7ZIP="$LOOKZIP_NATIVE_7ZIP" Scripts/test.sh -c release \
  --filter 'nativeWriterCreatesAndReopensSevenZip|createSevenZipRoundTrip|unicodeFolderSelectionEncrypted7z|volumeRead|volumeWrite'
LOOKZIP_NATIVE_RESOURCES=1 Scripts/test.sh -c release --filter nativeReaderWriterCancelsAndReleasesFiles
if [[ -n ${LOOKZIP_RAR_FIXTURES:-} ]]; then
  [[ -d "$LOOKZIP_RAR_FIXTURES" ]]
  log="$work/reader.log"
  Scripts/test.sh -c release --filter 'nativeReadListExtractRoundTrip|nativeReaderRejectsWrongPasswordAndMissingVolume|nativeReaderHandlesDeflate64ZipSelection|nativeReaderMixedRARVolumes|nativeReaderPayloadDamage|nativeReaderDescriptorLimit|protectedRAR|solidRARPreview' 2>&1 | tee "$log"
  # A filtered Swift test command can succeed even when it ran no cases.
  grep -Eq 'nativeReadListExtractRoundTrip.*12 test cases passed' "$log"
  grep -Eq 'nativeReaderPayloadDamage.*4 test cases passed' "$log"
  grep -Eq 'protectedRAR.*6 test cases passed' "$log"
  for test in nativeReaderRejectsWrongPasswordAndMissingVolume nativeReaderHandlesDeflate64ZipSelection \
      nativeReaderMixedRARVolumes nativeReaderDescriptorLimit solidRARPreviewDistinguishesDamage \
      solidRARPreviewShowsOpenInLookZip; do
    grep -Eq "Test $test\(.*passed" "$log"
  done
fi
