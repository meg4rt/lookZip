# libarchive

Target 3.8.11. `Scripts/vendor.sh` verifies the release archive and builds `liblookarchive.a`. Generated libraries and source tarballs stay out of version control. Development builds fall back to the macOS library. The release script rejects that fallback.

Starting with LookZip 1.0.10, the build applies [zip-cleanup.patch](zip-cleanup.patch) to the verified source before building either architecture. It releases CommonCrypto AES contexts and ends active Deflate streams on failed writes. Rebuild with `Scripts/vendor.sh` even if an older 3.8.11 archive is present. Run `Scripts/check-zip-leaks.sh` for regression coverage. Recheck the patch against upstream fixes before changing versions.
