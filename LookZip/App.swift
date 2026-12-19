import AppKit
import ArchiveCore
import ArchiveUI
import SwiftUI

private enum AppVersion {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
}

@main struct LookZipApp: App {
    @NSApplicationDelegateAdaptor(FinderServiceProvider.self) private var services
    @StateObject private var model = Model()
    var body: some Scene {
        Window("LookZip", id: "main") {
            Content(model: model).frame(minWidth: 790, minHeight: 470).onOpenURL { model.open($0) }
                .onDisappear { model.close() }
        }.defaultSize(width: 960, height: 620).commands {
            CommandGroup(replacing: .newItem) {
                Button(tr("新建压缩包…", "New Archive…")) { model.chooseInputs() }.keyboardShortcut("n").disabled(
                    model.running)
                Button(tr("打开…", "Open…")) { model.choose() }.keyboardShortcut("o").disabled(model.running)
            }
            CommandMenu(tr("归档", "Archive")) {
                Button(tr("提取选中…", "Extract Selection…")) { model.extract(false) }.keyboardShortcut("e")
                    .disabled(model.selection.isEmpty || model.running)
                Button(tr("全部解压…", "Extract All…")) { model.extract(true) }.keyboardShortcut(
                    "e", modifiers: [.command, .shift]
                ).disabled(model.source == nil || model.loading || model.running)
                Button(tr("搜索", "Find")) { model.focusSearch.toggle() }.keyboardShortcut("f")
                Button(tr("显示信息", "Get Info")) { model.info() }.keyboardShortcut("i")
            }
        }
        Settings { SettingsView(model: model) }
    }
}
// A Finder drop can target an inactive window. Keep the sheet attached to that
// window even when another app or the Settings window is currently active.
private struct WindowAnchor: NSViewRepresentable {
    let view: NSView
    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct HostedList: NSViewRepresentable {
    let list: ListingView
    func makeNSView(context: Context) -> ListingView { list }
    func updateNSView(_ view: ListingView, context: Context) {}
}
struct Content: View {
    @ObservedObject var model: Model
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            if let url = model.source {
                HStack(spacing: 12) {
                    Button {
                        model.go((model.parent as NSString).deletingLastPathComponent)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .accessibilityLabel(Text(tr("返回上一级", "Go Up One Level")))
                    .help(tr("返回上一级目录", "Go to the parent folder"))
                    .disabled(model.parent.isEmpty)
                    Button {
                        model.go("")
                    } label: {
                        Label(url.lastPathComponent, systemImage: "archivebox")
                    }.buttonStyle(.plain).fontWeight(.medium)
                        .help(tr("返回压缩包根目录", "Go to the archive root"))
                    if !model.parent.isEmpty {
                        Text("/ " + model.parent).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Picker(tr("编码", "Encoding"), selection: $model.encoding) {
                        ForEach(FilenameEncoding.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.fixedSize().disabled(model.running || model.loading)
                    TextField(tr("搜索压缩包", "Search archive"), text: $model.query).textFieldStyle(
                        .roundedBorder
                    ).frame(width: 180).focused($focus)
                }.padding(12)
                Divider()
                if model.loading {
                    ProgressView(model.status).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !model.errorText.isEmpty {
                    if #available(macOS 14, *) {
                        ContentUnavailableView(model.errorText, systemImage: "exclamationmark.triangle")
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
                            Text(model.errorText).font(.headline).multilineTextAlignment(.center)
                        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    HSplitView {
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                model.go("")
                            } label: {
                                Label(tr("全部目录", "Archive Root"), systemImage: "tray.full")
                            }.buttonStyle(.plain).padding(12)
                            HostedList(list: model.sidebar)
                        }.frame(minWidth: 158, idealWidth: 215, maxWidth: 320).background(.regularMaterial)
                        HostedList(list: model.files).frame(minWidth: 500)
                    }
                }
                Divider()
                HStack {
                    Text(model.status.isEmpty ? describe(model.summary) : model.status).lineLimit(1)
                    Spacer()
                    if model.paging {
                        ProgressView().controlSize(.small)
                    } else if model.pageNumber > 0 || model.hasNext {
                        Button(tr("上一页", "Previous")) { model.loadPage(model.pageNumber - 1) }
                            .disabled(model.pageNumber == 0)
                        Text(tr("第 \(model.pageNumber + 1) 页", "Page \(model.pageNumber + 1)"))
                        Button(tr("下一页", "Next")) { model.loadPage(model.pageNumber + 1) }
                            .disabled(!model.hasNext)
                    }
                    if !model.selection.isEmpty {
                        Text(tr("已选 \(model.selection.count) 项", "\(model.selection.count) selected"))
                    }
                }.font(.callout).foregroundStyle(.secondary).padding(10)
            } else {
                welcome
            }
        }
        .navigationTitle(model.source?.lastPathComponent ?? "LookZip")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.choose()
                } label: {
                    Label(tr("打开", "Open"), systemImage: "folder")
                }
                .help(tr("打开压缩包 (⌘O)", "Open an archive (⌘O)"))
                .disabled(model.running)
                Button {
                    model.chooseInputs()
                } label: {
                    Label(tr("新建压缩包", "New Archive"), systemImage: "plus.square")
                }
                .help(tr("新建压缩包 (⌘N)", "Create a new archive (⌘N)"))
                .disabled(model.running)
                if model.source != nil {
                    Button {
                        model.extract(false)
                    } label: {
                        Label(tr("提取选中", "Extract Selection"), systemImage: "arrow.up.doc")
                    }
                    .help(tr("提取选中的文件和文件夹 (⌘E)", "Extract selected files and folders (⌘E)"))
                    .disabled(model.selection.isEmpty || model.running)
                    Button {
                        model.extract(true)
                    } label: {
                        Label(tr("全部解压", "Extract All"), systemImage: "tray.and.arrow.down")
                    }
                    .help(tr("解压全部内容 (⇧⌘E)", "Extract everything (⇧⌘E)"))
                    .disabled(model.loading || model.running || !model.errorText.isEmpty)
                    Button {
                        model.info()
                    } label: {
                        Label(tr("信息", "Info"), systemImage: "info.circle")
                    }
                    .help(tr("查看压缩包信息 (⌘I)", "Show archive information (⌘I)"))
                }
            }
        }
        .onChange(of: model.query) { _ in model.refresh() }
        .onChange(of: model.focusSearch) { _ in focus = true }
        .onChange(of: model.encoding) { _ in
            if let url = model.source, !model.loading { model.open(url, reload: true) }
        }
        .onChange(of: model.showJunk) { _ in if let url = model.source { model.open(url, reload: true) } }
        .background(WindowAnchor(view: model.windowAnchor).allowsHitTesting(false))
        .dropDestination(for: URL.self) { urls, _ in
            model.receive(urls)
        } isTargeted: {
            model.drop = $0
        }
        .overlay {
            if model.drop {
                RoundedRectangle(cornerRadius: 14).stroke(Color.accentColor, lineWidth: 3).padding(8)
                    .allowsHitTesting(false)
            }
        }
        .onExitCommand { model.cancel() }
        .sheet(isPresented: Binding(get: { model.presentsTransfer }, set: { _ in })) {
            Transfer(model: model).interactiveDismissDisabled()
        }
    }
    var welcome: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 96, height: 96)
            VStack(spacing: 4) {
                Text("LookZip").font(.system(size: 32, weight: .bold, design: .rounded))
                if let version = AppVersion.name {
                    Text(tr("版本 \(version)", "Version \(version)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Text(tr("在 Finder 中按空格，快速浏览压缩包", "Press Space in Finder to look inside an archive"))
                .foregroundStyle(.secondary)
            VStack(spacing: 9) {
                Image(systemName: "arrow.down.doc").font(.title2).foregroundStyle(Color.accentColor)
                Text(tr("拖入压缩包以打开，或拖入文件创建压缩包", "Drop an archive to open it, or files to create an archive"))
                Text("ZIP   ·   RAR   ·   7z   ·   TAR   ·   GZ   ·   XZ").font(.caption).foregroundStyle(
                    .secondary)
            }.frame(width: 425, height: 115).background(
                .quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 14)
            ).overlay(
                RoundedRectangle(cornerRadius: 14).stroke(
                    .secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.3, dash: [6, 4])))
            HStack(spacing: 14) {
                Button(tr("打开压缩包…", "Open Archive…")) { model.choose() }.buttonStyle(.borderedProminent)
                Button(tr("新建压缩包…", "New Archive…")) { model.chooseInputs() }
            }.controlSize(.large)
            if !model.status.isEmpty { Text(model.status).foregroundStyle(.secondary) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
struct Transfer: View {
    @ObservedObject var model: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.status).font(.headline)
            if let p = model.progress {
                if let total = p.total, total > 0 {
                    let fraction = min(1, Double(p.bytes) / Double(total))
                    HStack {
                        ProgressView(value: fraction)
                        Text("\(Int(fraction * 100))%").monospacedDigit().frame(minWidth: 40, alignment: .trailing)
                    }
                    Text(
                        bytes(p.bytes) + " / " + bytes(total) + "   ·   " + bytes(Int64(p.rate)) + "/s"
                            + (p.rate > 0
                                ? "   ·   \(Int(min(99_999_999,max(0,Double(total-p.bytes)/p.rate)))) s" : "")
                    )
                } else {
                    ProgressView().controlSize(.small)
                    Text(bytes(p.bytes))
                }
                Text(p.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            } else {
                ProgressView().controlSize(.small)
            }
            HStack {
                Spacer()
                Button(tr("取消", "Cancel")) { model.cancel() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 440)
    }
}
struct SettingsView: View {
    @ObservedObject var model: Model
    @AppStorage("noReveal") var noReveal = false
    var body: some View {
        Form {
            if let version = AppVersion.name {
                LabeledContent(tr("LookZip 版本", "LookZip version")) {
                    Text(verbatim: AppVersion.build.map { "\(version) (\($0))" } ?? version)
                        .textSelection(.enabled)
                }
            }
            Toggle(tr("显示系统冗余文件", "Show macOS metadata"), isOn: $model.showJunk).onChange(of: model.showJunk)
            { value in UserDefaults.standard.set(value, forKey: "showJunk") }
            Toggle(tr("完成后不打开 Finder", "Keep Finder closed after completion"), isOn: $noReveal)
            Text(LibArchiveEngine.version).foregroundStyle(.secondary)
            Button(tr("第三方许可", "Third-party licenses")) {
                if let u = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
                    NSWorkspace.shared.open(u)
                }
            }
        }.padding(24).frame(width: 420)
    }
}
