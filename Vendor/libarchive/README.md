# libarchive

Target 3.8.11. `Scripts/vendor.sh` verifies the release archive and builds `liblookarchive.a`. Generated libraries and source tarballs stay out of version control. Development builds fall back to the macOS library. The release script rejects that fallback.
