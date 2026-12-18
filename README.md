# LookZip

**English** · [简体中文](README_ZH.md) · [Release notes](Release/ReleaseNotes.md)

LookZip is a native macOS archive manager. Select an archive in Finder and press **Space** to inspect its directory tree with Quick Look. Open it in LookZip to search for a file, extract one folder, or unpack the entire archive. You can also create and verify ZIP files.

**1.0.14 developer preview** · macOS 13+ · Apple Silicon and Intel · English and Simplified Chinese

> The signed development build launched on an Intel Mac running macOS 13.7.8. Archive round trips and a standalone preview controller passed on that Mac. Finder integration and other Ventura configurations still need verification. See the [compatibility report](Docs/系统兼容性报告.md).

## Highlights

- **Preview before extracting.** LookZip reads the ZIP central directory directly. Quick Look shows names, sizes, and modification dates without writing archive contents to disk. Compressed TAR files may require sequential decoding.
- **Find just what you need.** Search paths across the archive, sort by name, type, date, or size, and extract selected files or folders. Large catalogs use a temporary SQLite index. Each page holds up to 500 items. Changing pages clears the selection.
- **Recover legacy filenames.** Try automatic detection or choose UTF-8, GB18030, Big5, Shift-JIS, CP437, or Windows-1252. Changing the encoding reloads the listing and leaves the original archive untouched.
- **Keep existing files.** Extraction uses a private staging folder. LookZip checks paths, skips links and special files, and adds a number to conflicting names. It checks for source changes and commits the output only after the task succeeds.
- **Create a ZIP locally.** Choose Fast, Normal, or Best compression. Filtering macOS metadata and reading back the entire ZIP for verification are enabled by default. All archive processing runs on your Mac.

## Format support in the standard build

| Format | Browse and extract | Create |
|---|---|---|
| ZIP and ZIP64 | Yes | Yes |
| ZipCrypto and AES ZIP | Enter the password in the app | AES-256 or ZipCrypto |
| RAR, RAR5, 7z | Common unencrypted archives | No |
| TAR, TAR.GZ / TGZ, TAR.BZ2, TAR.XZ | Yes | No |
| GZ, BZ2, XZ | Single compressed file | No |

To protect a ZIP, press **⌘N**, select the files, then turn on **Encrypt with password** in the save panel. AES-256 is the default. Use ZipCrypto only for older apps because it offers weak protection. Both modes leave file and folder names visible. Include at least one nonempty file.

Encrypted RAR and 7z, split archives, and Deflate64 extraction are outside the standard build. Support for individual compression methods varies. LookZip skips links and does not preserve all macOS permissions, ACLs, or extended attributes. Use it for documents and data rather than full system backups.

### Local 1.0.14 experiment

The [7zz test build](Docs/构建发布指南.md#本地-7zz-试验版) adds Deflate64 extraction, encrypted RAR and 7z reading, and selected split archives in the app. Press **⌘N**, select the inputs, then choose **7z** in the save panel. Turn on **Encrypt with password**. **Encrypt filenames** is selected by default and can be turned off. ZIP remains the default. Quick Look runs without 7zz.

**7z creation reads the originals directly.** Keep the inputs in place until verification finishes. The local test build uses a separate native 7-Zip writer, shows progress for compression and full verification, and stores only the temporary archive and transaction metadata on the destination. Encrypted 7z creation checks the estimated directory size before writing. The helper accepts up to 100,000 entries and 64 MiB of listing text for single-volume 7z archives. RAR and split 7z listings retain the 32 MiB limit.

## Install

1. If a build is available on [GitHub Releases](https://github.com/meg4rt/lookZip/releases), download the Universal DMG or ZIP. If no build is listed, [build from source](#build-from-source).
2. Open the DMG and drag **LookZip.app** into **Applications**. For the ZIP, unpack it and move the app to the same folder.
3. Launch LookZip once. In Finder, select a ZIP and press **Space**. Look for the expandable directory tree. You can also use **Open With → LookZip**.

Local builds default to Apple Development signing. To build without a certificate, run `export LOOKZIP_SIGNING=adhoc` in the build shell. Developer packages are not notarized by Apple. If macOS blocks a downloaded build, use the local build instructions below and keep macOS security settings enabled.

### Quick Look tips

If Finder shows a different preview, check that **LookZip Preview** is enabled in the Quick Look extensions section of System Settings. Another extension may handle the same format. The app does not change your default archive handler.

The extension requests up to 200 entries initially, then up to 500 per batch. It stops at 10,000 entries, a time budget of about three seconds, or its directory memory budget. Open the archive in LookZip for the full listing or to enter a ZIP password.

## Everyday use

| Action | Shortcut |
|---|---|
| Open an archive or drop it onto the window | ⌘O |
| Find a file anywhere in the archive | ⌘F |
| Extract selected items | ⌘E |
| Extract everything | ⇧⌘E |
| Create a ZIP from files and folders | ⌘N |
| Show archive information | ⌘I |
| Cancel an active transfer | Esc |

For example, to recover only the `Sources` folder from `Project.zip`, open the archive, select `Sources`, press **⌘E**, and choose a parent folder. LookZip creates `Project/Sources` there. If `Project` already exists, the new output goes into `Project 2`.

## Build from source

Use a Mac with Xcode, a Swift 6 toolchain, the macOS SDK, Git, and Python 3.9 or later for the test and sample scripts. Run the commands from the repository root after cloning.

~~~sh
git clone https://github.com/meg4rt/lookZip.git
cd lookZip
~~~

### Quick local build

A fresh checkout uses the system libarchive. This is the shortest path to trying LookZip on the current Mac.

~~~sh
Scripts/build.sh --native
Scripts/check.sh
open .build/LookZip.app
~~~

The build script assembles the app and the embedded Quick Look extension. Open `LookZip.xcodeproj` in Xcode to edit or debug them. XcodeGen is only needed to regenerate the project after editing `project.yml`.

### Universal build with libarchive 3.8.11

To reproduce the development package, supply XZ headers at build time. With Homebrew, run the following commands. If you already have the headers, set `XZ_INCLUDE` to the directory containing `lzma.h` instead. Users of the built app do not need Homebrew.

~~~sh
brew install xz
XZ_INCLUDE="$(brew --prefix xz)/include" Scripts/vendor.sh
LOOKZIP_EXPECT_ENGINE=pinned LC_ALL=C Scripts/test.sh -c release
Scripts/build.sh
Scripts/check.sh
~~~

`Scripts/vendor.sh` downloads the pinned source, verifies its SHA-256, applies the ZIP cleanup patch, and builds a static library for arm64 and x86_64. For offline builds, place `libarchive-3.8.11.tar.xz` in `Vendor/libarchive/` first. SwiftPM picks up `Vendor/libarchive/liblookarchive.a` when present. The app is written to `.build/LookZip.app`.

### Test and package

~~~sh
Scripts/test.sh -c release
bash Scripts/check-cancellation.sh
Scripts/package.sh --local
(cd Release && shasum -a 256 -c SHA256SUMS)
~~~

The cancellation check runs 120 interrupted ZIP creations in an isolated test process and checks heap growth and open descriptors. Local packaging produces a DMG, a ZIP, and `SHA256SUMS` in `Release/`. To check extension discovery and open a sample preview in a logged-in desktop session, run `Scripts/check.sh --finder` after building.

## Project guide

| Location | Purpose |
|---|---|
| [LookZip](LookZip/) | SwiftUI app, AppKit panels, and task state |
| [LookZipPreview](LookZipPreview/) | Read-only Quick Look preview extension |
| [ArchiveCore](Packages/ArchiveCore/) | Archive scanning, indexing, extraction, ZIP creation, and file consistency checks |
| [ArchiveUI](Packages/ArchiveUI/) | Shared AppKit tree and file list |
| [CArchive](Packages/CArchive/) | C bridge to libarchive and macOS APIs |
| [Tests](Tests/) · [Benchmarks](Benchmarks/) · [Scripts](Scripts/) | Regression tests, measurements, builds, and packaging |

The detailed engineering notes are in Chinese. See the [roadmap](Docs/项目开发计划.md), [architecture](Docs/技术架构设计.md), [archive engine](Docs/压缩引擎设计.md), [Quick Look design](Docs/QuickLook设计.md), [build and distribution guide](Docs/构建发布指南.md), [performance results](Docs/性能测试报告.md), and [compatibility matrix](Docs/系统兼容性报告.md).

## Reporting issues and third-party notices

When [reporting a problem](https://github.com/meg4rt/lookZip/issues), include your macOS version, chip, LookZip version, archive format, and the steps to reproduce it. For a preview problem, mention whether the same file opens in the app. Share only non-sensitive samples and omit passwords.

See the [third-party notices](Docs/第三方许可说明.md) and [libarchive license](Vendor/Licenses/libarchive.txt). The [7-Zip comparison](Docs/7-Zip与libarchive实测评估.md) documents an independent evaluation. The standard build omits both 7-Zip helpers.
