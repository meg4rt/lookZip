# LookZip

[English](README.md) · **简体中文** · [版本说明](Release/ReleaseNotes.md)

LookZip 是一款原生 macOS 压缩文件管理工具。在 Finder 中选中压缩包，按**空格键**即可通过快速查看（Quick Look）浏览目录。用 LookZip 打开后，可以搜索文件、只提取需要的文件夹、完整解压，或将多个文件和目录打包成 ZIP 或 7z 并校验。

**1.1.7 原生引擎开发候选版** · macOS 13 及以上 · Apple Silicon 与 Intel · 简体中文和英文界面

- **1.1.7** 欢迎页显示版本号，按 **⌘,** 可在设置中查看并复制构建信息。悬停在工具栏图标上可查看功能和快捷键。创建加密 ZIP 时，输入非 ASCII 密码会显示兼容性提示。

- **1.1.6** 单选普通文件夹时可分别压缩第一层的文件和子文件夹。默认仍打包整个文件夹。

- **1.1.5** 主应用新建压缩包或拖入多个项目时，可勾选「分别压缩」。默认合并压缩。

- **1.1.4** 修复 APK 等格式的 Finder 类型匹配。ZIP 保存面板直接显示「不分卷」「普通分卷」「智能分卷」。

- **1.1.3** 批量任务与资源回归，强化多选接收和智能解压提交检查。分卷 RAR 快速查看提示改用主应用。

- **1.1.2** 选择 7z 后可创建单个 Windows 自解压 EXE。支持密码和文件名加密，不支持分卷，生成的 EXE 未签名。

- **1.1.1** 支持创建 TAR、TAR.GZ、TAR.BZ2、TAR.XZ 及单文件 GZIP、BZIP2、XZ。

- **1.1.0** 增加 ZST、LZ4、LZMA、TAR.ZST、TAR.LZ4、JAR、WAR、APK、CAB、CPIO、XAR 和 LHA 的目录读取与解压。

- **1.0.21** ZIP 选择分卷大小后可开启智能分卷。先试压计量，再创建独立 ZIP，单文件超限时停止。

- **1.0.20** 快速预览支持分卷 ZIP 末卷目录。跨卷和数字分卷读取取决于 Finder 的访问授权及类型识别。

- **1.0.19** ZIP 与 7z 改为流式分卷写入，取消完整中间归档。

- **1.0.18** 新增 Finder 服务、智能解压、批量压缩和分卷读写。

> 原生辅助程序已通过 ZIP、7z、RAR4/RAR5 和分卷样本测试。双架构构建与 Rosetta 回归通过。本版 Intel 真机、Finder 集成、发行许可复核和公证尚待完成。

## 项目亮点

- **解压前先看目录。** LookZip 直接读取 ZIP 中央目录。快速查看会显示文件名、大小和修改时间，预览时不会将包内文件写入磁盘。压缩过的 TAR 可能需要顺序解码。
- **只提取需要的内容。** 在整个压缩包内搜索路径，按名称、类型、日期或大小排序，再选择文件或文件夹提取。大目录使用临时 SQLite 索引，列表每页最多 500 项，翻页会清除当前选择。
- **处理旧压缩包的乱码。** 支持自动识别，也可手动选择 UTF-8、GB18030、Big5、Shift-JIS、CP437 或 Windows-1252。切换编码会重新读取目录，原压缩包保持不变。
- **保留已有文件。** 解压时先写入独立暂存目录，检查路径，跳过链接和特殊文件，遇到重名自动追加序号。程序会检查源文件是否发生变化，任务成功后才提交结果。
- **在本机创建 ZIP 和 7z。** 可选快速、标准和最高三档压缩，默认忽略 macOS 冗余文件，并在完成后重新读取整个 ZIP 进行校验。压缩包的处理均在本机完成。

## 原生引擎构建的格式支持

| 格式 | 浏览与解压 | 创建 |
|---|---|---|
| ZIP、ZIP64 | 支持 | 支持 |
| ZipCrypto、AES 加密 ZIP | 在主应用中输入密码 | AES-256 或 ZipCrypto |
| RAR、RAR5、7z | 原生读取，含加密归档和部分分卷 | 创建 7z |
| TAR、TAR.GZ / TGZ、TAR.BZ2、TAR.XZ | 支持 | 支持 |
| GZ、BZ2、XZ | 支持单文件压缩流 | 支持 |

按 **⌘N** 选择文件，在 ZIP 保存面板中勾选“使用密码加密”，输入两次密码。默认使用 AES-256。ZipCrypto 安全性较低，仅用于兼容旧软件。两种方式都会显示文件名和目录。输入中至少要有一个非空文件。

如果收件人使用 Keka，建议为 AES ZIP 设置由英文字母、数字和半角符号组成的长随机密码。实测 Keka 1.6.8 可能无法解开密码含中文、Emoji 或重音字母的 ZIP。详见[互操作测试](Docs/LookZip与Keka互操作测试.md)。

原生 7-Zip 辅助程序支持加密 7z、常见加密 RAR4/RAR5、部分分卷归档和 Deflate64 ZIP 解压。RAR 创建不支持。各格式的压缩算法覆盖范围不同。LookZip 会跳过链接，也不会完整保留 macOS 权限、访问控制列表和扩展属性，适合处理普通文档与数据，不适合做完整系统备份。

### 分卷压缩与解压（当前源码构建）

按 **⌘N** 选择文件或文件夹，选择 **ZIP** 或 **7z**，在“分卷方式”选普通分卷或智能分卷，再选择预设大小或自定义整数大小。智能分卷仅用于 ZIP，每个 ZIP 可独立解压，默认每卷 100 MB。可以同时开启密码加密。默认不分卷。压缩后的大小未超过上限时，LookZip 会保存一个普通压缩包。超过上限时，所有分卷会放入同名的新文件夹，遇到重名会自动编号。

请将所有分卷保存在同一个目录中。按 **⌘O** 或拖入下表所列的一个文件，即可在主应用中浏览、选择提取或全部解压。分卷 ZIP 可尝试选中末卷 .zip 快速查看目录。其他卷的访问权限受限时请使用主应用。

| 格式 | 打开的文件 | LookZip 可创建 |
|---|---|---|
| 标准 ZIP 分卷 | `资料.zip` 或 `资料.z01` | 是，按 `.z01`、`.z02`、…、`.zip` 命名 |
| 按字节切分的 ZIP | `资料.zip.001` | 否 |
| 7z 分卷 | `资料.7z.001` | 是，按 `.7z.001`、`.7z.002` 等命名 |

每组最多 256 卷、100,000 个条目。最小分卷为 65,536 字节，界面使用十进制单位，选择 KB 时请至少输入 66。ZIP 每卷最多 4 GB。ZIP 和 7z 直接写入暂存分卷，完成校验后统一提交。

### 原生 7-Zip 辅助程序

[原生 7-Zip 辅助程序](Docs/构建发布指南.md#lookzip-1015-原生引擎发行构建)统一负责 7z 创建与校验、加密归档读取、部分分卷处理（支持混合大小写 RAR 扩展名）及 Deflate64 ZIP 解压。正式应用不再包含 7zz 命令行程序。Quick Look 继续使用轻量 ZIP 目录读取和 libarchive。如果快速预览无法读取固实 RAR 目录，会提示使用 LookZip 主应用打开。

创建加密 7z 时按 **⌘N** 选择文件，保存面板选 **7z**，启用密码加密并输入两次密码。默认同时加密文件名。原生辅助程序直接读取源文件，并显示压缩和校验进度。

原生辅助程序包含 7-Zip 26.06 代码，适用 LGPL 与 unRAR 限制，并包含 BSD 组件。LookZip 不创建 RAR。正式发行流程会生成对应源码包，详见[第三方许可说明](Docs/第三方许可说明.md)。

## 安装方式

1. 前往 [GitHub Releases](https://github.com/meg4rt/lookZip/releases)。如果已有发布包，可下载 Universal 版 DMG 或 ZIP。如果页面还没有安装包，请按下方说明[从源码编译](#从源码编译)。
2. 打开 DMG，将 **LookZip.app** 拖入“应用程序”文件夹。使用 ZIP 时，先解压，再将应用移入同一文件夹。
3. 启动一次 LookZip。在 Finder 中选中一个 ZIP 文件并按**空格键**，查看是否出现可展开的目录树。也可以右键选择“打开方式 → LookZip”。

本地构建默认使用 Apple Development 签名。没有开发证书时，可在构建终端中执行 `export LOOKZIP_SIGNING=adhoc`，显式选择临时签名。开发包尚未经过 Apple 公证。若 macOS 拦截下载的应用，请采用下方的本地构建方式，并保留系统安全设置。

### 快速查看提示

若 Finder 显示其他预览界面，请在系统设置的“快速查看”扩展列表中确认已启用 **LookZip Preview**。同一格式可能由其他预览扩展接管。LookZip 不会修改压缩文件的默认打开方式。

扩展首批最多读取 200 项，后续每批最多 500 项。达到 10,000 项、约 3 秒的时间预算或目录内存预算时，会停止继续扫描。需要查看完整目录或输入 ZIP 密码时，请用主应用打开。

## 使用方法

| 操作 | 快捷键 |
|---|---|
| 打开压缩包，也可拖入窗口 | ⌘O |
| 在整个压缩包中搜索 | ⌘F |
| 提取选中项 | ⌘E |
| 全部解压 | ⇧⌘E |
| 选择文件和文件夹创建 ZIP | ⌘N |
| 查看压缩包信息 | ⌘I |
| 取消正在进行的任务 | Esc |

例如，只想取出 `Project.zip` 里的 `Sources` 文件夹，打开压缩包后选中 `Sources`，按 **⌘E**，再选择目标父目录。LookZip 会在其中创建 `Project/Sources`。若已有同名的 `Project`，则会将结果保存到 `Project 2` 中。

## 从源码编译

请在 Mac 上准备好 Xcode、Swift 6 工具链、macOS SDK 和 Git。运行测试及样本生成脚本还需要 Python 3.9 或更高版本。克隆仓库后，在项目根目录执行后续命令。

~~~sh
git clone https://github.com/meg4rt/lookZip.git
cd lookZip
~~~

### 快速构建本机版本

构建脚本首次运行会下载并校验 7-Zip 26.06 源码。首次克隆后可直接使用 macOS 自带的 libarchive，适合先在当前 Mac 上试用。

~~~sh
Scripts/build.sh --native
Scripts/check.sh
open .build/LookZip.app
~~~

构建脚本会组装主应用和内嵌的 Quick Look 扩展。需要编辑或调试时，用 Xcode 打开 `LookZip.xcodeproj` 即可。只有修改 `project.yml` 并重新生成工程时才需要 XcodeGen。

### 使用 libarchive 3.8.11 构建双架构版本

要复现开发包的构建配置，需要准备 XZ 头文件。使用 Homebrew 时可执行以下命令。已有头文件时，将 `XZ_INCLUDE` 指向包含 `lzma.h` 的目录即可。运行构建好的应用无需安装 Homebrew。

~~~sh
brew install xz
XZ_INCLUDE="$(brew --prefix xz)/include" Scripts/vendor.sh
LOOKZIP_EXPECT_ENGINE=pinned LC_ALL=C Scripts/test.sh -c release
Scripts/build.sh
Scripts/check.sh
~~~

`Scripts/vendor.sh` 会下载固定版本的源码并校验 SHA-256，应用 ZIP 资源释放补丁，分别编译 arm64 和 x86_64 静态库再合并。离线构建时，可提前将 `libarchive-3.8.11.tar.xz` 放到 `Vendor/libarchive/`。SwiftPM 检测到 `Vendor/libarchive/liblookarchive.a` 后会自动使用它。应用输出到 `.build/LookZip.app`。

### 测试与打包

~~~sh
Scripts/test.sh -c release
bash Scripts/check-cancellation.sh
Scripts/package.sh --local
(cd Release && shasum -a 256 -c SHA256SUMS)
~~~

取消压缩专项测试会在独立进程内连续中断 120 次 ZIP 创建，检查活跃堆内存和文件描述符数量。打包脚本会在 `Release/` 下生成 DMG、ZIP 和 `SHA256SUMS`。在已登录桌面的 Mac 上完成构建后，可执行 `Scripts/check.sh --finder` 检查扩展注册并打开示例预览。

## 项目结构与文档

| 路径 | 用途 |
|---|---|
| [LookZip](LookZip/) | SwiftUI 主应用、AppKit 面板和任务状态 |
| [LookZipPreview](LookZipPreview/) | 只读 Quick Look 预览扩展 |
| [ArchiveCore](Packages/ArchiveCore/) | 目录解析、索引、解压、ZIP 创建及文件一致性检查 |
| [ArchiveUI](Packages/ArchiveUI/) | 共享的 AppKit 目录树与文件列表 |
| [CArchive](Packages/CArchive/) | libarchive 和 macOS 系统接口的 C 封装 |
| [Tests](Tests/) · [Benchmarks](Benchmarks/) · [Scripts](Scripts/) | 回归测试、性能测量、构建与打包 |

- [开发计划](Docs/项目开发计划.md) · [技术架构](Docs/技术架构设计.md) · [压缩引擎设计](Docs/压缩引擎设计.md)
- [Quick Look 设计与验收](Docs/QuickLook设计.md) · [构建发布指南](Docs/构建发布指南.md)
- [性能测试报告](Docs/性能测试报告.md) · [系统兼容性报告](Docs/系统兼容性报告.md) · [内存泄漏排查与修复](Docs/1.0.3内存泄漏排查.md)

## 问题反馈与第三方许可

[提交问题](https://github.com/meg4rt/lookZip/issues)时，请附上 macOS 版本、芯片类型、LookZip 版本、压缩格式和复现步骤。遇到预览问题时，请说明主应用能否打开同一文件。请勿上传密码或包含隐私数据的压缩包。

依赖信息见[第三方许可说明](Docs/第三方许可说明.md)和 [libarchive 许可原文](Vendor/Licenses/libarchive.txt)。[7-Zip 与 libarchive 实测评估](Docs/7-Zip与libarchive实测评估.md)记录了独立测试结果。脚本构建只包含一个原生 LookZip7z 辅助程序。

### Finder 服务

安装后打开一次 LookZip，选中文件后从 Finder 的「服务」使用快捷操作。智能解压仅在存在多个有效顶层项目时创建同名文件夹。混选时只解压归档，压缩则处理所有选中项。选中同一归档的多个分卷只解压一次。批次按顺序运行，快捷操作遇到重名会自动编号。
