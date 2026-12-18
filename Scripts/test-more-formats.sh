#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/env.sh"
work=$(mktemp -d "$LOOKZIP_BUILD/formats.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
printf hello > "$work/data.txt"
COPYFILE_DISABLE=1 tar -C "$work" -cf "$work/data.txt.tar" data.txt
for file in data.txt data.txt.tar; do
    zstd -q "$work/$file" -o "$work/$file.zst"
    lz4 -q "$work/$file" "$work/$file.lz4"
done
xz --format=lzma -k "$work/data.txt"
for i in cab_1.cab lha_header1.lzh; do
    tar -xOf Vendor/libarchive/libarchive-3.8.11.tar.xz "libarchive-3.8.11/libarchive/test/test_read_format_$i.uu" |
        uudecode -o "$work/data.txt.${i##*.}"
done
LOOKZIP_FORMAT_SAMPLES="$work" Scripts/test.sh -c release --filter 'additionalSamples|additionalContainers'
