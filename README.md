# LookZip

**English** · [简体中文](README_ZH.md) · [Release notes](Release/ReleaseNotes.md)

LookZip is a native macOS archive manager. Select an archive in Finder and press **Space** to inspect its directory tree with Quick Look. Open it in LookZip to search for a file, extract one folder, or unpack the entire archive. You can also create and verify ZIP and 7z archives.

**1.1.7 native-engine development candidate** · macOS 13+ · Apple Silicon and Intel · English and Simplified Chinese

- **1.1.7** Check the version on the welcome screen or press **⌘,** to copy the version and build number from Settings. Hover over toolbar icons for shortcuts. The ZIP save panel warns when a password contains non-ASCII characters.

- **1.1.6** Choose Separate archives for a single folder to archive each top-level item. By default the folder stays together.

- **1.1.5** Choose Separate archives after selecting or dropping multiple items in the app. The default remains one combined archive.

- **1.1.4** Match Finder file types for APK and other archives. The ZIP save panel now shows Off, Standard and Smart ZIP up front.

- **1.1.3** Batch and resource checks, safer smart extraction and multi-selection handling. Open multipart RAR files in the main app.

- **1.1.2** Choose 7z for a single unsigned Windows self-extracting EXE. Password and filename encryption are available. Splitting is disabled.

- **1.1.1** Create TAR, TAR.GZ, TAR.BZ2, TAR.XZ and single-file GZIP, BZIP2 and XZ streams.

- **1.1.0** Read and extract ZST, LZ4, LZMA, TAR.ZST, TAR.LZ4, JAR, WAR, APK, CAB, CPIO, XAR and LHA.

- **1.0.21** Choose a volume size and enable Independent ZIPs. Each ZIP opens separately. Oversized entries stop the batch.

- **1.0.20** Preview split ZIP directories from the final disk. Cross-volume reads require access to sibling files.

- **1.0.19** Stream split ZIP and 7z output directly into volumes.

- **1.0.18** Added Finder services, smart extraction, batch creation and split archives.

> The native archive helper has passed development-sample tests for ZIP, 7z, RAR4/RAR5 and split archives. The Universal 2 build passed local and Rosetta checks. Physical Intel testing of this version, Finder integration, distribution license review and notarization remain pending.

## Highlights

- **Preview before extracting.** LookZip reads the ZIP central directory directly. Quick Look shows names, sizes, and modification dates without writing archive contents to disk. Compressed TAR files may require sequential decoding.
- **Find just what you need.** Search paths across the archive, sort by name, type, date, or size, and extract selected files or folders. Large catalogs use a temporary SQLite index. Each page holds up to 500 items. Changing pages clears the selection.
- **Recover legacy filenames.** Try automatic detection or choose UTF-8, GB18030, Big5, Shift-JIS, CP437, or Windows-1252. Changing the encoding reloads the listing and leaves the original archive untouched.
- **Keep existing files.** Extraction uses a private staging folder. LookZip checks paths, skips links and special files, and adds a number to conflicting names. It checks for source changes and commits the output only after the task succeeds.
- **Create ZIP and 7z archives locally.** Choose Fast, Normal, or Best compression. Filtering macOS metadata and reading back the entire ZIP for verification are enabled by default. All archive processing runs on your Mac.

## Format support in the native-engine build

| Format | Browse and extract | Create |
|---|---|---|
| ZIP and ZIP64 | Yes | Yes |
| ZipCrypto and AES ZIP | Enter the password in the app | AES-256 or ZipCrypto |
| RAR, RAR5, 7z | Native reader, including encrypted and selected split archives, including mixed-case RAR volume extensions | 7z |
| TAR, TAR.GZ / TGZ, TAR.BZ2, TAR.XZ | Yes | Yes |
| GZ, BZ2, XZ | Single compressed file | Yes |

To protect a ZIP, press **⌘N**, select the files, then turn on **Encrypt with password** in the save panel. AES-256 is the default. Use ZipCrypto only for older apps because it offers weak protection. Both modes leave file and folder names visible. Include at least one nonempty file.

When sharing AES ZIP archives with Keka users, choose a long random ASCII password. In our [interoperability tests](Docs/LookZip与Keka互操作测试.md), Keka 1.6.8 repeatedly prompted for ZIP passwords containing Chinese characters, emoji or accented letters.

Encrypted 7z and common encrypted RAR4/RAR5 samples, selected split archives, including mixed-case RAR volume extensions, and Deflate64 ZIP extraction use the bundled native 7-Zip helper. RAR creation is not supported. Support for individual compression methods varies. LookZip skips links and does not preserve all macOS permissions, ACLs, or extended attributes. Use it for documents and data rather than full system backups.

### Split archives in the current source build

Press **⌘N**, select files or folders, choose **ZIP** or **7z**, choose **Standard** or **Smart ZIP** under **Split mode**, then set **Volume size** (default 100 MB). Smart ZIP creates independently readable ZIP files. Password protection works with both formats. Splitting is off by default. If the compressed archive fits in one volume, LookZip saves a single file. Otherwise it saves all volumes in a new folder named after the archive and adds a number if that name is taken.

Keep all parts in the same directory. Press **⌘O** or drag one of the files below into LookZip to browse the archive, extract selected items, or extract everything. Quick Look can read a split ZIP directory from its final .zip if metadata is accessible. If Finder restricts sibling volumes, open the set in LookZip.

| Format | File to open | Created by LookZip |
|---|---|---|
| Standard split ZIP | `Files.zip` or `Files.z01` | Yes, as `.z01`, `.z02`, …, `.zip` |
| Byte-split ZIP | `Files.zip.001` | No |
| Split 7z | `Files.7z.001` | Yes, as `.7z.001`, `.7z.002`, … |

A set can contain up to 256 volumes and 100,000 entries. The minimum volume size is 65,536 bytes. The panel uses decimal units, so enter at least 66 when using KB. ZIP volumes are limited to 4 GB each. ZIP and 7z write directly to staged volumes, which are published together after verification.

### Native 7-Zip helper

LookZip uses one bundled C++ helper for 7z creation and verification, encrypted archive reading, split archives, and Deflate64 ZIP extraction. The app does not bundle the 7zz command-line program. Quick Look remains on its lightweight ZIP and libarchive readers. Quick Look prompts you to open unsupported solid RAR archives in LookZip.

To create an encrypted 7z, press **⌘N**, select inputs, choose **7z**, enable password protection, and enter the password twice. Filename encryption is on by default. ZIP remains the default. The helper reads source files directly, reports compression and verification progress, and limits encrypted listings by size and entry count.

The native helper includes 7-Zip 26.06 under LGPL terms with an unRAR restriction, plus BSD components. LookZip does not create RAR archives. The release workflow prepares a matching source offer. See [third-party notices](Docs/第三方许可说明.md).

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

The first script build downloads and verifies the 7-Zip 26.06 sources. A fresh checkout uses the system libarchive. This is the shortest path to trying LookZip on the current Mac.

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

See the [third-party notices](Docs/第三方许可说明.md) and [libarchive license](Vendor/Licenses/libarchive.txt). The [7-Zip comparison](Docs/7-Zip与libarchive实测评估.md) documents an independent evaluation. The packaged application includes one native LookZip7z helper.

### Finder services

Launch LookZip once after installation. Use Finder’s Services menu to compress selected items together or separately. Smart Extract wraps multiple top-level items in a folder and preserves a single root item directly. Mixed selections skip nonarchives for extraction. Each volume set is extracted once. Jobs run sequentially and quick actions keep both items on name collisions.
