import SwiftUI
import QuickLook
import AVKit
import MediaPlayer
import WebKit
import AVFoundation
import CoreMedia
import CoreVideo
import MobileVLCKit
import UniformTypeIdentifiers
import AVKit
import MediaPlayer

struct ContentView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var showQuark = false
    @State private var showFiles = false
    @State private var previewURL: URL?
    @State private var filter = 0

    var body: some View {
        NavigationStack {
            Group {
                if manager.items.isEmpty {
                    ContentUnavailableView {
                        Label("还没有下载任务", systemImage: "arrow.down.circle")
                    } description: {
                        Text("点右上角 + 粘贴直链或磁力链接，\n多连接加速下载。")
                    }
                } else {
                    List {
                        if let hint = manager.clipboardHint {
                            Section {
                                HStack {
                                    Image(systemName: "doc.on.clipboard")
                                        .foregroundStyle(.blue)
                                    Text(hint)
                                        .lineLimit(2)
                                        .font(.footnote)
                                    Spacer()
                                    Button("下载") {
                                        _ = manager.add(link: hint)
                                        manager.clipboardHint = nil
                                    }
                                    .buttonStyle(.borderedProminent)
                                    Button {
                                        manager.clipboardHint = nil
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } header: {
                                Text("剪贴板里的链接")
                            }
                        }
                        Section {
                            Picker("分类", selection: $filter) {
                                Text("全部").tag(0); Text("下载中").tag(1)
                                Text("等待").tag(2); Text("已完成").tag(3); Text("失败").tag(4)
                            }.pickerStyle(.segmented)
                            let totalSpeed = manager.items.filter{ $0.state == .downloading }.reduce(0.0){ $0 + $1.speed }
                            if totalSpeed > 0 { Text("总速度 \(DownloadStore.formatSpeed(totalSpeed))").font(.footnote).foregroundStyle(.secondary) }
                        }
                        Section("下载任务") {
                            ForEach(manager.items.filter { item in
                                switch filter {
                                case 1: return item.state == .downloading || item.state == .magnet || item.state == .probing
                                case 2: return item.state == .waiting || item.state == .paused
                                case 3: return item.state == .finished
                                case 4: return item.state == .failed
                                default: return true
                                }
                            }) { item in
                                DownloadRow(item: item, previewURL: $previewURL)
                            }
                        }
                    }
                }
            }
            .navigationTitle("极速下载")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showFiles = true } label: { Image(systemName: "folder") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showQuark = true } label: { Text("夸克") }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAdd = true } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showAdd) { AddDownloadView() }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showQuark) { QuarkView() }
            .sheet(isPresented: $showFiles) { DownloadedFilesView() }
            .fullScreenCover(item: $previewURL) { url in VLCPlayerView(url: url) }
            .onAppear { manager.checkClipboard() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { manager.checkClipboard() }
            }
        }
    }
}

struct ResolutionText: View {
    let url: URL?
    @State private var text = "--"
    var body: some View {
        Text("分辨率 \(text)").font(.caption).foregroundStyle(.blue)
            .task(id: url?.path ?? "") {
                for _ in 0..<12 {
                    text = await VideoResolution.text(for: url)
                    if text != "--" { break }
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if Task.isCancelled { break }
                }
            }
    }
}

struct DownloadRow: View {
    @EnvironmentObject var manager: DownloadManager
    @ObservedObject var item: DownloadItem
    @Binding var previewURL: URL?
    @State private var showDetail = false
    @State private var showDeleteConfirm = false
    @State private var cachedVideoURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                Text(item.fileName)
                    .font(.headline)
                    .lineLimit(2)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                Text(item.state.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let vurl = cachedVideoURL { ResolutionText(url: vurl) }
            if item.state == .downloading || item.state == .paused || item.state == .waiting {
                ProgressView(value: item.progress)
                HStack {
                    Text("\(DownloadStore.formatBytes(item.downloadedBytes)) / \(item.totalBytes > 0 ? DownloadStore.formatBytes(item.totalBytes) : "未知")")
                    Spacer()
                    if item.state == .downloading {
                        if item.peerCount > 0 { Text("\(item.peerCount) peer") }
                        Text(DownloadStore.formatSpeed(item.speed))
                        if !item.etaText.isEmpty { Text(item.etaText) }
                    }
                    Text("\(Int(min(max(item.progress.isFinite ? item.progress : 0, 0), 1) * 100))%")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if item.state == .finished {
                Text(DownloadStore.formatBytes(item.totalBytes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item.peerCount > 0 || item.state == .magnet || item.torrentHash != nil {
                Text("种子 \(item.seedCount)/已知\(item.knownSeedCount >= 0 ? "\(item.knownSeedCount)" : "--") · 连接 \(item.peerCount)（传数据 \(item.activePeerCount)）· ↓\(DownloadStore.formatSpeed(item.speed)) ↑\(DownloadStore.formatSpeed(item.uploadSpeed))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !item.message.isEmpty {
                Text(item.message)
                    .font(.caption)
                    .foregroundStyle(item.state == .failed ? .red : .secondary)
            }
            HStack(spacing: 16) {
                switch item.state {
                case .downloading, .probing:
                    Button { manager.pause(item) } label: { Label("暂停", systemImage: "pause.fill") }
                    Button {
                        let link = FileManager.default.temporaryDirectory.appendingPathComponent(item.fileName)
                        try? FileManager.default.removeItem(at: link)
                        let torrentDir = DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
                        let found = (FileManager.default.enumerator(at: torrentDir, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL])?
                            .filter { ["mkv","mp4","mov","avi","ts","m4v","webm"].contains($0.pathExtension.lowercased()) }
                            .max { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
                        try? FileManager.default.linkItem(at: found ?? (FileManager.default.fileExists(atPath: item.finalURL.path) ? item.finalURL : item.partURL), to: link)
                        previewURL = FileManager.default.fileExists(atPath: link.path) ? link : item.partURL
                    } label: { Label("边下边看", systemImage: "play.rectangle.fill") }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除", systemImage: "trash")
                    }
                case .paused, .failed, .waiting:
                    Button { manager.resume(item) } label: { Label("继续", systemImage: "play.fill") }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除", systemImage: "trash")
                    }
                case .finished:
                    Button { previewURL = item.finalURL } label: { Label("播放", systemImage: "play.rectangle.fill") }
                    ShareLink(item: item.finalURL) { Label("分享", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除", systemImage: "trash")
                    }
                case .magnet:
                    Button { manager.resumeMagnet(item) } label: { Label("开始下载", systemImage: "play.fill") }
                    Button(role: .destructive) { showDeleteConfirm = true } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
        .task(id: item.state) {
            // 只在状态变化时找一次视频文件；旧版每次刷新都枚举任务目录
            for _ in 0..<6 {
                if let u = videoURL { cachedVideoURL = u; break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { showDetail = true }
        .sheet(isPresented: $showDetail) { TaskDetailView(item: item) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { showDeleteConfirm = true } label: { Label("删除", systemImage: "trash") }
        }
        .confirmationDialog("删除这个下载任务？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除任务", role: .destructive) {
                if item.state == .finished { manager.deleteFinishedFile(item) } else { manager.cancelAndDelete(item) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(item.state == .finished ? "\(item.fileName)\n任务和已下载文件都会删除，不能恢复。" : "\(item.fileName)\n任务和未下载完的文件都会删除，不能恢复。")
        }
    }

    private var videoURL: URL? {
        let exts = ["mkv","mp4","mov","avi","ts","m4v","webm","flv","wmv","mpg","mpeg","3gp","m2ts"]
        if exts.contains(item.finalURL.pathExtension.lowercased()), FileManager.default.fileExists(atPath: item.finalURL.path) { return item.finalURL }
        let torrentDir = DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
        return (FileManager.default.enumerator(at: torrentDir, includingPropertiesForKeys: [.fileSizeKey])?.allObjects as? [URL])?
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .max { ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    private var iconName: String {
        switch item.state {
        case .finished: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .magnet: return "link.circle.fill"
        case .paused: return "pause.circle.fill"
        default: return "arrow.down.circle.fill"
        }
    }

    private var iconColor: Color {
        switch item.state {
        case .finished: return .green
        case .failed: return .red
        case .magnet: return .orange
        case .paused: return .gray
        default: return .blue
        }
    }
}

struct AddDownloadView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $link)
                        .frame(minHeight: 90)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button {
                        if let text = UIPasteboard.general.string { link = text }
                    } label: {
                        Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("下载链接")
                } footer: {
                    Text("支持 http/https 直链（多连接分片加速）、magnet 磁力（DHT+Tracker+PEX 加速）和 thunder 迅雷链接（自动解码）。一段文本里多个磁力链接会自动拆成多个任务。")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("新建下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始下载") {
                        if let message = manager.add(link: link) {
                            error = message
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if link.isEmpty, let text = UIPasteboard.general.string?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                   text.lowercased().contains("magnet:?") || text.lowercased().contains("thunder://") || text.lowercased().hasPrefix("http") {
                    link = text
                }
            }
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    @State private var threads: Int = 8
    @State private var maxTasks: Int = 2
    @State private var backgroundMode: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("下载线程数：\(threads)", value: $threads, in: 1...32)
                    Stepper("同时下载任务：\(maxTasks)", value: $maxTasks, in: 1...5)
                } header: {
                    Text("加速")
                } footer: {
                    Text("线程越多分片并行连接越多，一般 8 线程足够；服务器限速或不稳定时可调小。新任务生效。")
                }
                Section {
                    Toggle("后台下载（单连接）", isOn: $backgroundMode)
                } footer: {
                    Text("分片加速在前台下载最快，切后台会被系统暂停（回来自动可继续）。开启后台下载后改用系统后台单连接，锁屏也能下，但速度慢一些。服务器不支持分片时会自动用后台单连接。")
                }
                Section {
                    Text("磁力链接本身没有服务器文件，不能直接变直链。所谓「转直链/离线下载」是别人服务器先把文件下好缓存，再给你 HTTP 直链——需要对方服务器和会员，没有免费稳定的公开服务，本软件不接来路不明的缓存站（有丢文件/隐私风险）。")
                    Text("本软件的做法：磁力用 libtorrent 引擎加速找节点下载；如果种子自带 web seed 直链源（BEP19），会自动用 HTTP 直链拉数据，速度接近直链。")
                } header: {
                    Text("磁力转直链")
                }
                Section {
                    Text(PlayDiag.lastReport).font(.footnote).textSelection(.enabled)
                    Button("复制崩溃数据") { UIPasteboard.general.string = PlayDiag.lastReport }
                    ShareLink(item: PlayDiag.lastReport) { Text("分享崩溃数据") }
                    Button("清除崩溃记录", role: .destructive) { PlayDiag.clearReport() }
                } header: { Text("崩溃数据") } footer: { Text("闪退后重新打开软件，到这里截图或复制崩溃数据发给开发者。含上次崩溃、下载日志、内存和磁盘可用。") }
                Section {
                    LabeledContent("版本", value: "1.10.9")
                    Text("下载的文件保存在「文件」App 的「极速下载」文件夹里。磁力下载走 DHT+Tracker 找 peer，前台下载最快。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("关于")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                threads = manager.threads
                maxTasks = manager.maxTasks
                backgroundMode = manager.backgroundMode
            }
            .onChange(of: threads) { _, value in manager.threads = value }
            .onChange(of: maxTasks) { _, value in manager.maxTasks = value }
            .onChange(of: backgroundMode) { _, value in manager.backgroundMode = value }
        }
    }
}




extension URL: @retroactive Identifiable { public var id: String { absoluteString } }
struct VLCPlayerView: View {
    func startPiP() { pip.start(player: player) }
    func searchSubs() {
        let name = subQuery.isEmpty ? currentURL.deletingPathExtension().lastPathComponent : subQuery
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard let u = URL(string: "https://www.opensubtitles.org/en/search2/sublanguageid-chi/moviename-" + q) else { return }
        URLSession.shared.dataTask(with: u) { data, _, _ in
            guard let data, let html = String(data: data, encoding: .utf8) else { return }
            var results: [(String,String)] = []
            let pattern = "/en/subtitleserve/sub/([0-9]+)"
            if let re = try? NSRegularExpression(pattern: pattern) {
                for m in re.matches(in: html, range: NSRange(html.startIndex..., in: html)).prefix(10) {
                    if let r = Range(m.range(at: 1), in: html) { results.append(("字幕 \(html[r])", "https://www.opensubtitles.org/en/subtitleserve/sub/\(html[r])")) }
                }
            }
            DispatchQueue.main.async { onlineSubs = results.isEmpty ? [("未找到字幕","")] : results; showOnline = true }
        }.resume()
    }
    func currentVolume() -> Float {
        // 读系统输出音量；原代码每次新建未挂入界面的 MPVolumeView 读滑杆，读到的是默认值
        AVAudioSession.sharedInstance().outputVolume
    }
    func setVolume(_ v: Float) {
        // 必须用常驻在界面层级里的 MPVolumeView 滑杆设置系统音量，
        // 临时新建的 MPVolumeView 不在层级里，设置滑杆值不生效（右边上下滑没反应根因）
        volumeBridge.setVolume(v)
    }
    // 左右半屏上下滑：左亮度、右音量。主手势层和设置面板共用，
    // 设置面板用 simultaneousGesture 挂同一处理，不被面板滚动拦截。
    func handleSideDrag(_ v: DragGesture.Value, width: CGFloat) {
        guard !locked else { return }
        if abs(v.translation.width) > abs(v.translation.height) * 1.5 {
            hint(v.translation.width > 0 ? "快进" : "快退"); return
        }
        if dragBase == nil {
            dragLeft = v.startLocation.x < width / 2
            dragBase = (dragLeft ?? true) ? Double(UIScreen.main.brightness) : Double(currentVolume())
        }
        let delta = -v.translation.height / 300
        let target = min(max((dragBase ?? 0.5) + delta, 0), 1)
        if dragLeft ?? true {
            UIScreen.main.brightness = target
            hint("亮度 \(Int(target * 100))%")
        } else {
            setVolume(Float(target))
            hint("音量 \(Int(target * 100))%")
        }
    }
    func settingsRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button { showSettings = false; showSpeed = false; showControls = true; lastTap = Date(); action() } label: {
            Text(title).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 13).contentShape(Rectangle())
        }
    }
    func badge(_ text: String) -> some View {
        Text(text).font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.7), lineWidth: 1))
    }
    func timeText(_ ms: Int32) -> String { let s = max(0, Int(ms))/1000; return String(format: "%d:%02d:%02d", s/3600, (s%3600)/60, s%60) }
    let url: URL
    @State private var currentURL: URL
    @State private var showPlaylist = false
    @State private var showInfo = false
    @State private var aspectMode = 0
    @State private var abA: Double?
    @State private var abB: Double?
    @State private var gestureHint = ""
    @State private var dragBase: Double?
    @State private var dragLeft: Bool?
    @State private var volumeBridge = VolumeBridge()
    @State private var screenshotURL: URL?
    init(url: URL) { self.url = url; _currentURL = State(initialValue: url) }
    var playlist: [URL] {
        let dir = currentURL.deletingLastPathComponent()
        let exts: Set<String> = ["mp4","mkv","mov","avi","ts","m4v","webm","flv","wmv","mpg","mpeg","3gp","m2ts"]
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let vids = all.filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return vids.isEmpty ? [currentURL] : vids
    }
    func playItem(_ u: URL) { currentURL = u; position = 0; playing = true; abA = nil; abB = nil; showControls = true; lastTap = Date() }
    func stepItem(_ d: Int) {
        let list = playlist
        guard let i = list.firstIndex(where: { $0.path == currentURL.path }) else { return }
        let n = i + d
        if n >= 0, n < list.count { playItem(list[n]) } else { hint(d > 0 ? "没有下一集" : "没有上一集") }
    }
    func hint(_ t: String) {
        gestureHint = t
        showControls = true; lastTap = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { if gestureHint == t { gestureHint = "" } }
    }
    // UIKit 文档选择器：UTType.data 全文件可选 + asCopy 系统复制进沙盒。
    // 原 SwiftUI fileImporter 传动态 UTType(filenameExtension:) 类型，App 又未在
    // Info.plist 声明字幕类型，.srt 的系统类型归 nPlayer 等其它 App 导出、
    // 不与动态类型匹配，选择器里点选无反应、回调不触发。
    func presentSubtitlePicker() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.data], asCopy: true)
        picker.allowsMultipleSelection = false
        let delegate = SubtitlePickerDelegate { url in
            // 先等选择器完全消失再加载/弹窗，否则 alert 在消失动画中被吞掉
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if let url { loadSubtitleFile(url) }
            }
        }
        subPickerDelegate = delegate
        picker.delegate = delegate
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              var top = scene.keyWindow?.rootViewController else {
            subAlert = "无法打开文件选择器，请重试。"; return
        }
        while let presented = top.presentedViewController { top = presented }
        top.present(picker, animated: true)
    }
    func loadSubtitleFile(_ url: URL) {
        let exts: Set<String> = ["srt","ass","ssa","vtt","sub","sbv","ttml","dfxp","smi","sami","mpl","txt"]
        let ext = url.pathExtension.lowercased()
        guard exts.contains(ext) else { subAlert = "不支持的字幕格式：.\(ext.isEmpty ? "无后缀" : ext)\n请选择 srt / ass / vtt 等字幕文件。"; return }
        guard let player else { subAlert = "播放器还没准备好，请稍后再添加字幕。"; return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // iCloud 文件先协调下载，再复制到本地临时目录：VLC 异步读安全作用域 URL 会被沙盒拒绝
        var data: Data?
        var readError: Error?
        var coordError: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            do { data = try Data(contentsOf: u) } catch { readError = error }
        }
        if let coordError { subAlert = "读取字幕失败：\(coordError.localizedDescription)"; return }
        if let readError { subAlert = "读取字幕失败：\(readError.localizedDescription)"; return }
        guard var bytes = data, !bytes.isEmpty else { subAlert = "字幕文件是空的，无法添加。"; return }
        // 中文字幕常见 GBK/GB18030 编码，转 UTF-8 再给 VLC，避免乱码/不显示
        if String(data: bytes, encoding: .utf8) == nil {
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(0x0632)))
            if let text = String(data: bytes, encoding: gb), let utf8 = text.data(using: .utf8) { bytes = utf8 }
        }
        // 简单英文名，避免原文件名空格/括号/中文在 VLC URI 解析出问题
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("subtitle.\(ext)")
        do { try bytes.write(to: dest, options: .atomic) } catch { subAlert = "保存字幕失败：\(error.localizedDescription)"; return }
        // 先解析一份自绘兜底（srt/vtt）：VLC 真拒绝或字幕轨没出现时直接自绘显示
        let cues = Self.parseCues(bytes)
        let before = (player.videoSubTitlesNames as? [String])?.count ?? 0
        // libVLC 约定：addPlaybackSlave 返回 0=成功、-1=失败。
        // 1.10.4 写反了（ok != 0 当成功），成功时反而弹"播放器拒绝"，
        // 截图里弹窗后面字幕其实已经显示出来了，就是这个原因。
        let ok = player.addPlaybackSlave(dest, type: .subtitle, enforce: true)
        if ok != 0 {
            if !cues.isEmpty {
                subCues = cues; subOverlayOn = true
                hint("字幕已添加：\(url.lastPathComponent)")
            } else {
                subAlert = "字幕添加失败：播放器拒绝了该文件（\(url.lastPathComponent)），可能格式损坏。"
            }
            return
        }
        hint("字幕已添加：\(url.lastPathComponent)")
        // addPlaybackSlave 异步生效：等新字幕轨出现后显式选中；
        // 一直没出现就切自绘兜底，不再弹失败
        func selectNewTrack(attempt: Int) {
            let names = (player.videoSubTitlesNames as? [String]) ?? []
            let indexes = (player.videoSubTitlesIndexes as? [NSNumber]) ?? []
            if names.count > before, let last = indexes.last {
                player.currentVideoSubTitleIndex = last.int32Value
                subOverlayOn = false
                hint("字幕已添加：\(url.lastPathComponent)")
                return
            }
            if attempt < 4 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { selectNewTrack(attempt: attempt + 1) }
            } else if !cues.isEmpty {
                player.currentVideoSubTitleIndex = -1
                subCues = cues; subOverlayOn = true
                hint("字幕已添加：\(url.lastPathComponent)")
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { selectNewTrack(attempt: 0) }
    }
    static func parseCues(_ data: Data) -> [(Double, Double, String)] {
        guard var text = String(data: data, encoding: .utf8) else { return [] }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        func secs(_ t: String) -> Double? {
            let parts = t.replacingOccurrences(of: ",", with: ".").split(separator: ":").map { Double($0) }
            guard parts.count >= 2, parts.allSatisfy({ $0 != nil }) else { return nil }
            let v = parts.compactMap { $0 }
            return v.count == 3 ? v[0] * 3600 + v[1] * 60 + v[2] : v[0] * 60 + v[1]
        }
        var cues: [(Double, Double, String)] = []
        for block in text.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let ti = lines.firstIndex(where: { $0.contains("-->") }), ti + 1 < lines.count else { continue }
            let seg = lines[ti].components(separatedBy: "-->")
            guard seg.count == 2,
                  let a = secs(seg[0].trimmingCharacters(in: .whitespaces)),
                  let b = secs(seg[1].trimmingCharacters(in: .whitespaces).split(separator: " ").first.map(String.init) ?? "") else { continue }
            var body = lines[(ti + 1)...].joined(separator: "\n")
            body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "\\{[^}]+\\}", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { cues.append((a, b, body)) }
        }
        return cues.sorted { $0.0 < $1.0 }
    }
    func takeScreenshot() {
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("shot-\(Int(Date().timeIntervalSince1970)).jpg")
        player?.saveVideoSnapshot(at: dest.path, withWidth: 0, andHeight: 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            if FileManager.default.fileExists(atPath: dest.path) { screenshotURL = dest } else { hint("截图失败") }
        }
    }
    var aspectLabel: String { ["适应", "填充", "拉伸"][aspectMode % 3] }
    @State private var status = "加载中…"
    @State private var player: VLCMediaPlayer?
    @State private var position: Double = 0
    @State private var playing = true
    @State private var showAudio = false
    @State private var showSubs = false
    @State private var showSubFile = false
    @State private var subPickerDelegate: SubtitlePickerDelegate?
    @State private var showControls = true
    @State private var showSettings = false
    @State private var showSpeed = false
    @Environment(\.dismiss) private var dismiss
    @State private var tick = 0
    @State private var lastTap = Date()
    @State private var locked = false
    @State private var showLock = false
    @State private var onlineSubs: [(String,String)] = []
    @State private var showOnline = false
    @State private var subQuery = ""
    @State private var showSubSearch = false
    @State private var subAlert: String?
    @State private var subCues: [(Double, Double, String)] = []
    @State private var subOverlayOn = false
    @State private var subOverlayText = ""
    @State private var pip = PiPBridge()
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ZStack {
            VLCView(url: currentURL, status: $status, player: $player, position: $position, pip: pip)
                .id(currentURL.path)
                .scaleEffect(x: aspectMode % 3 == 1 ? 1.3 : 1, y: aspectMode % 3 == 1 ? 1.3 : (aspectMode % 3 == 2 ? 1.25 : 1))
                .clipped().allowsHitTesting(false)
            // 常驻隐藏音量视图：挂在层级里系统音量滑杆才生效，不拦截触摸
            VolumeHost(bridge: volumeBridge)
                .frame(width: 120, height: 30).opacity(0.01).allowsHitTesting(false)
            if locked && showLock { VStack { HStack { Spacer(); Button { locked = false; showControls = true; lastTap = Date() } label: { Image(systemName: "lock.fill").font(.title).foregroundStyle(.white) }.padding(.top, 50).padding(.horizontal) }; Spacer() } }
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 12).onChanged { v in
                        handleSideDrag(v, width: geo.size.width)
                    }.onEnded { v in
                        dragBase = nil; dragLeft = nil
                        guard !locked else { return }
                        if abs(v.translation.width) > abs(v.translation.height) * 1.5, abs(v.translation.width) > 40 {
                            let sec = Int32(min(max(v.translation.width / 10, -3600), 3600))
                            if sec >= 0 { player?.jumpForward(sec) } else { player?.jumpBackward(-sec) }
                            hint(sec >= 0 ? "快进 \(sec)秒" : "快退 \(-sec)秒")
                        }
                    })
                    .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in
                        guard !locked, let player else { return }
                        player.rate = player.rate >= 2 ? 1 : 2
                        hint(player.rate >= 2 ? "2x倍速" : "1x")
                    })
                    .onTapGesture(count: 2) { loc in
                        guard !locked else { return }
                        if loc.x < geo.size.width / 2 { player?.jumpBackward(10); hint("快退10秒") }
                        else { player?.jumpForward(10); hint("快进10秒") }
                    }
                    .onTapGesture {
                        if locked { showLock.toggle() }
                        else if showSettings { showSettings = false; showSpeed = false; showControls = true }
                        else { showControls.toggle() }
                        lastTap = Date()
                    }
            }
            if subOverlayOn && !subOverlayText.isEmpty {
                VStack { Spacer()
                    Text(subOverlayText).font(.title3.bold()).foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .shadow(color: .black, radius: 3, x: 0, y: 1)
                        .padding(.horizontal, 24).padding(.bottom, showControls ? 110 : 36)
                }.allowsHitTesting(false)
            }
            if !gestureHint.isEmpty {
                Text(gestureHint).font(.headline).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.6), in: Capsule())
            }
            VStack {
                if showControls {
                HStack { Spacer()
                    Button { startPiP() } label: { Image(systemName: "pip.enter").font(.title).foregroundStyle(.white) }
                    Button { locked.toggle(); if locked { showControls = false; showSettings = false } } label: { Image(systemName: locked ? "lock.fill" : "lock.open.fill").font(.title).foregroundStyle(.white) }
                    Button { showSettings.toggle(); showSpeed = false; showControls = true; lastTap = Date() } label: { Image(systemName: "gearshape.fill").font(.title).foregroundStyle(.white) }
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white) } }
                    .padding(.top, 50).padding(.horizontal)
                HStack(spacing: 6) {
                    Spacer()
                    if let r = PlayDiag.resolutionBadge(player: player) { badge(r) }
                    if let a = PlayDiag.audioBadge(player: player) { badge(a) }
                }.padding(.horizontal).padding(.top, 6)
                }
                if showControls && showSettings {
                    HStack {
                        Spacer()
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                settingsRow("音轨") { showAudio = true }
                                settingsRow("字幕") { showSubs = true }
                                settingsRow("添加字幕") { showSettings = false; showSpeed = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { presentSubtitlePicker() } }
                                settingsRow("在线字幕") { subQuery = currentURL.deletingPathExtension().lastPathComponent; showSubSearch = true }
                                settingsRow("播放列表") { showPlaylist = true }
                                settingsRow("上一集") { stepItem(-1) }
                                settingsRow("下一集") { stepItem(1) }
                                settingsRow("画面比例：\(aspectLabel)") { aspectMode = (aspectMode + 1) % 3; hint(aspectLabel) }
                                settingsRow(abA == nil ? "AB循环：设A点" : (abB == nil ? "AB循环：设B点" : "AB循环：关闭")) {
                                    if abA == nil { abA = position; hint("A点已设") }
                                    else if abB == nil { abB = position; hint("AB循环中") }
                                    else { abA = nil; abB = nil; hint("AB循环关闭") }
                                }
                                settingsRow("截图") { takeScreenshot() }
                                settingsRow("媒体信息") { showInfo = true }
                                Button { showSpeed.toggle(); lastTap = Date() } label: {
                                    HStack { Text("倍速").foregroundStyle(.white); Spacer(); Image(systemName: showSpeed ? "chevron.down" : "chevron.right").foregroundStyle(.white.opacity(0.7)) }
                                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 13).contentShape(Rectangle())
                                }
                                if showSpeed {
                                    ForEach([0.5,0.75,1.0,1.25,1.5,2.0], id: \.self) { r in
                                        settingsRow("    \(r)x") { player?.rate = Float(r); hint("\(r)x") }
                                    }
                                }
                            }
                        }
                        .frame(width: 260)
                        .frame(maxHeight: 520)
                        .simultaneousGesture(DragGesture(minimumDistance: 24).onChanged { v in
                            handleSideDrag(v, width: UIScreen.main.bounds.width)
                        }.onEnded { _ in dragBase = nil; dragLeft = nil })
                        .background(.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 20))
                    }.padding(.horizontal)
                }
                Spacer()
                if showControls {
                Text(PlayDiag.playbackInfo(player: player)).font(.caption2).foregroundStyle(.white.opacity(0.8))
                HStack {
                        Text(timeText(player?.time.intValue ?? 0)).foregroundStyle(.white).font(.caption)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.3)).frame(height: 4)
                                Capsule().fill(.white).frame(width: geo.size.width * position, height: 4)
                                Circle().fill(.white).frame(width: 12, height: 12).offset(x: geo.size.width * position - 6)
                            }.frame(height: 20)
                            .gesture(DragGesture(minimumDistance: 0).onChanged { v in position = min(max(v.location.x / geo.size.width, 0), 1) }
                                .onEnded { _ in player?.position = Float(position) })
                        }.frame(height: 20)
                        Text(timeText(player?.media?.length.intValue ?? 0)).foregroundStyle(.white).font(.caption)
                    }.padding(.horizontal)
                    HStack(spacing: 36) {
                        Button { stepItem(-1) } label: { Image(systemName: "backward.end.fill").font(.title2) }
                        Button { player?.jumpBackward(10) } label: { Image(systemName: "gobackward.10").font(.title) }
                        Button {
                            if playing { player?.pause() } else { player?.play() }
                            playing.toggle()
                        } label: { Image(systemName: playing ? "pause.fill" : "play.fill").font(.largeTitle) }
                        Button { player?.jumpForward(10) } label: { Image(systemName: "goforward.10").font(.title) }
                        Button { stepItem(1) } label: { Image(systemName: "forward.end.fill").font(.title2) }
                    }.foregroundStyle(.white).padding(.bottom, 8)
                }
            }
        }.background(.black).ignoresSafeArea().preferredColorScheme(.dark)
        .onChange(of: scenePhase) { _, phase in if phase == .background && playing { pip.start(player: player) } }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in tick += 1; if let pl = player { position = Double(pl.position); if subOverlayOn { let t = Double(pl.time.intValue) / 1000; subOverlayText = subCues.last(where: { t >= $0.0 && t <= $0.1 })?.2 ?? "" }; if tick % 20 == 0 { UserDefaults.standard.set(Double(pl.position), forKey: "pos_" + currentURL.lastPathComponent) } }; if let a = abA, let b = abB, b > a, position >= b { player?.position = Float(a); position = a }; if showSettings || showAudio || showSubs || showSubFile || showOnline || showSubSearch || showPlaylist || showInfo || screenshotURL != nil { showControls = true; lastTap = Date() } else if Date().timeIntervalSince(lastTap) > 5 { showControls = false } }
        .sheet(isPresented: $showPlaylist) {
            NavigationStack {
                List(playlist, id: \.path) { u in
                    Button { playItem(u); showPlaylist = false } label: {
                        HStack {
                            Text(u.lastPathComponent).lineLimit(2)
                                .foregroundStyle(u.path == currentURL.path ? .blue : .primary)
                            Spacer()
                            if u.path == currentURL.path { Image(systemName: "play.fill").foregroundStyle(.blue) }
                        }
                    }
                }.navigationTitle("播放列表（\(playlist.count)）")
            }
        }
        .sheet(isPresented: $showInfo) {
            NavigationStack {
                ScrollView { Text(PlayDiag.mediaInfo(player: player, url: currentURL)).font(.body.monospaced()).frame(maxWidth: .infinity, alignment: .leading).padding() }
                    .navigationTitle("媒体信息")
            }
        }
        .sheet(item: $screenshotURL) { u in
            VStack(spacing: 16) {
                if let img = UIImage(contentsOfFile: u.path) {
                    Image(uiImage: img).resizable().scaledToFit()
                    Button("保存到相册") { UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil); screenshotURL = nil }
                    ShareLink(item: u) { Label("分享截图", systemImage: "square.and.arrow.up") }
                } else { Text("截图失败") }
            }.padding()
        }
        .confirmationDialog("音轨", isPresented: $showAudio) {
            Button("关闭音频") { player?.currentAudioTrackIndex = -1 }
            ForEach(Array(((player?.audioTrackNames as? [String]) ?? []).enumerated()), id: \.offset) { i, name in
                Button("音轨：\(name)") {
                    if let idx = player?.audioTrackIndexes as? [NSNumber], i < idx.count { player?.currentAudioTrackIndex = idx[i].int32Value }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("添加字幕", isPresented: Binding(get: { subAlert != nil }, set: { if !$0 { subAlert = nil } })) {
            Button("好", role: .cancel) { subAlert = nil }
        } message: { Text(subAlert ?? "") }
        .alert("搜索字幕", isPresented: $showSubSearch) { TextField("电影名", text: $subQuery); Button("搜索") { searchSubs() }; Button("取消", role: .cancel) {} }
        .confirmationDialog("在线字幕", isPresented: $showOnline) {
            ForEach(Array(onlineSubs.enumerated()), id: \.offset) { _, item in
                Button(item.0) {
                    if let u = URL(string: item.1) {
                        URLSession.shared.downloadTask(with: u) { tmp, _, _ in
                            guard let tmp else { return }
                            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("sub.srt")
                            try? FileManager.default.removeItem(at: dest); try? FileManager.default.moveItem(at: tmp, to: dest)
                            DispatchQueue.main.async { player?.addPlaybackSlave(dest, type: .subtitle, enforce: true) }
                        }.resume()
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("字幕", isPresented: $showSubs) {
            ForEach(Array(((player?.videoSubTitlesNames as? [String]) ?? []).enumerated()), id: \.offset) { i, name in
                Button(name) { if let idx = player?.videoSubTitlesIndexes as? [NSNumber], i < idx.count { player?.currentVideoSubTitleIndex = idx[i].int32Value } }
            }
            Button("关闭字幕") { player?.currentVideoSubTitleIndex = -1; subOverlayOn = false; subOverlayText = "" }
            Button("取消", role: .cancel) {}
        }
    }
}
struct VLCView: UIViewRepresentable {
    let url: URL
    @Binding var status: String
    @Binding var player: VLCMediaPlayer?
    @Binding var position: Double
    let pip: PiPBridge
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .black
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        let player = VLCMediaPlayer()
        player.delegate = context.coordinator
        player.drawable = view
        let media = VLCMedia(url: url)
        media.addOptions(["network-caching": 10000, "file-caching": 10000, "avcodec-hw": "videotoolbox", "codec": "videotoolbox,avcodec", "deinterlace": 0, "postproc-q": 0, "clock-jitter": 0, "drop-late-frames": 1, "skip-frames": 1])
        player.media = media
        player.play()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { pip.setup(host: view, player: player) }
        context.coordinator.player = player
        DispatchQueue.main.async { self.player = player; let saved = UserDefaults.standard.double(forKey: "pos_" + url.lastPathComponent); if saved > 0.01 && saved < 0.99 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { player.position = Float(saved) } } }
        context.coordinator.status = $status
        context.coordinator.position = $position
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.player?.stop(); coordinator.player?.drawable = nil; coordinator.player = nil
        PlayDiag.clearBreadcrumb()
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator: NSObject, VLCMediaPlayerDelegate {
        var player: VLCMediaPlayer?
        var status: Binding<String>?
        var position: Binding<Double>?
        func mediaPlayerStateChanged(_ aNotification: Notification) {
            // VLC 在其内部线程回调：旧版直接在此改 PlayDiag.bufferCount 并写文件，
            // 与主线程读同一变量并发独占访问 -> Swift 陷阱 SIGTRAP(signal=5)。
            // 全部回主线程，且节流保存。
            DispatchQueue.main.async { [weak self] in
                guard let self, let p = self.player else { return }
                PlayDiag.notePlayerState(p)
                self.status?.wrappedValue = "状态 \(p.state.rawValue) 时长 \(p.media?.length.intValue ?? 0)ms 可播 \(p.isSeekable)"
                let pos = Double(p.position)
                if pos.isFinite { self.position?.wrappedValue = min(max(pos, 0), 1) }
            }
        }
    }
}

struct QuarkView: View {
    @State private var link = ""
    @State private var status = ""
    @State private var busy = false
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack {
                HStack { TextField("夸克分享链接", text: $link).textFieldStyle(.roundedBorder).autocorrectionDisabled()
                    Button(busy ? "解析中…" : "解析下载") { parseQuark() }.disabled(busy).fixedSize() }.padding(.horizontal).padding(.top, 8)
                if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal) }
                QuarkWebView(url: URL(string: "https://pan.quark.cn/")!)
            }
                .navigationTitle("夸克网盘")
        }
    }
}
extension QuarkView {
    static let quarkUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) quark-cloud-drive/3.20.0 Chrome/112.0.5615.165 Safari/537.36 Channel/pckk_other_ch"
    func setStatus(_ t: String) { Task { @MainActor in status = t } }
    func parseQuark() {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let pwd = text.components(separatedBy: "/s/").last?.components(separatedBy: CharacterSet(charactersIn: "?&# ")).first, !pwd.isEmpty, pwd != text else {
            status = "链接不对，粘贴 pan.quark.cn/s/… 分享链接"; return
        }
        var passcode = ""
        if let comps = URLComponents(string: text), let q = comps.queryItems?.first(where: { $0.name == "pwd" })?.value { passcode = q }
        busy = true; status = "读取夸克登录状态…"
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            let cookie = cookies.filter { $0.domain.contains("quark.cn") }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            Task { await self.runParse(pwd: pwd, passcode: passcode, cookie: cookie) }
        }
    }
    func request(_ url: String, method: String = "GET", body: [String: Any]? = nil, cookie: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: url)!); req.httpMethod = method; req.timeoutInterval = 30
        req.setValue(Self.quarkUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://pan.quark.cn/", forHTTPHeaderField: "Referer")
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let body { req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "quark", code: (resp as? HTTPURLResponse)?.statusCode ?? 0, userInfo: [NSLocalizedDescriptionKey: "夸克返回异常（HTTP \((resp as? HTTPURLResponse)?.statusCode ?? 0)）"])
        }
        let code = (json["code"] as? Int) ?? (json["status"] as? Int) ?? 200
        if code != 0 && code != 200 {
            let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? "错误码 \(code)"
            throw NSError(domain: "quark", code: code, userInfo: [NSLocalizedDescriptionKey: "\(msg)（\(code)）"])
        }
        return json
    }
    func runParse(pwd: String, passcode: String, cookie: String) async {
        defer { Task { @MainActor in busy = false } }
        do {
            if cookie.isEmpty { setStatus("未检测到登录，先在下面夸克页登录再解析（大文件需登录）") }
            setStatus("提取 token…")
            let j1 = try await request("https://pan.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc", method: "POST", body: ["pwd_id": pwd, "passcode": passcode], cookie: cookie)
            guard let stoken = (j1["data"] as? [String: Any])?["stoken"] as? String else { throw NSError(domain: "quark", code: 1, userInfo: [NSLocalizedDescriptionKey: "没拿到 token，链接可能失效或需提取码"]) }
            setStatus("读取文件列表…")
            var pdir = "0"; var file: [String: Any]?
            for _ in 0..<5 {
                let enc = stoken.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? stoken
                let j2 = try await request("https://pan.quark.cn/1/clouddrive/share/sharepage/detail?pr=ucpro&fr=pc&pwd_id=\(pwd)&stoken=\(enc)&pdir_fid=\(pdir)&_page=1&_size=50", cookie: cookie)
                guard let list = (j2["data"] as? [String: Any])?["list"] as? [[String: Any]], let first = list.first else {
                    throw NSError(domain: "quark", code: 2, userInfo: [NSLocalizedDescriptionKey: "文件列表为空"]) }
                if (first["dir"] as? Bool) == true, let fid = first["fid"] as? String { pdir = fid; continue }
                file = first; break
            }
            guard let file, let fid = file["fid"] as? String else { throw NSError(domain: "quark", code: 3, userInfo: [NSLocalizedDescriptionKey: "没找到文件"]) }
            let name = file["file_name"] as? String
            setStatus("获取直链：\(name ?? fid)…")
            let token = file["share_fid_token"] as? String ?? ""
            let j3 = try await request("https://drive-pc.quark.cn/1/clouddrive/file/download?entry=ft&fr=pc&pr=ucpro", method: "POST",
                body: ["fids": [fid], "fids_token": [token], "pwd_id": pwd, "stoken": stoken], cookie: cookie)
            guard let url = ((j3["data"] as? [[String: Any]])?.first)?["download_url"] as? String else {
                throw NSError(domain: "quark", code: 4, userInfo: [NSLocalizedDescriptionKey: "没拿到直链，可能需会员或文件过大"]) }
            await MainActor.run {
                if let err = manager.add(link: url, userAgent: Self.quarkUA, preferredName: name) { status = "添加失败：\(err)" }
                else { status = "已添加下载：\(name ?? "")"; dismiss() }
            }
        } catch {
            setStatus("解析失败：\(error.localizedDescription)")
        }
    }
}
struct QuarkWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView {
        let v = WKWebView(); v.allowsBackForwardNavigationGestures = true; v.scrollView.isScrollEnabled = true; v.scrollView.bounces = true
        v.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 Chrome/120 Safari/537.36"
        v.load(URLRequest(url: url))
        return v
    }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}


// MARK: - 画中画桥接：VLC 截图帧 -> AVSampleBufferDisplayLayer -> PiP
// nPlayer 闭源、无公开实现；libVLC 原生 PiP（VLCPictureInPictureDrawable）
// 只在 libVLC 4.0，当前 MobileVLCKit 3.7 没有。成熟的非 AVPlayer 播放器
// （如 extended-vlc-player）同样用截图桥：持续喂帧到
// AVSampleBufferDisplayLayer，再用 ContentSource(sampleBufferDisplayLayer:)。
// 旧桥问题：PiP 启动后才开始喂帧（启动时 layer 是空的）、没有
// controlTimebase、PTS 与时钟脱节（每 200ms 只推进 0.1s），小窗只有声音。
final class PiPBridge: NSObject, AVPictureInPictureSampleBufferPlaybackDelegate, AVPictureInPictureControllerDelegate {
    private let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private weak var player: VLCMediaPlayer?
    private weak var host: UIView?
    private var timer: DispatchSourceTimer?
    private var frame = 0
    private var busy = false
    private var tickCount = 0

    func setup(host: UIView, player: VLCMediaPlayer) {
        self.host = host; self.player = player
        guard controller == nil else { return }
        layer.videoGravity = .resizeAspect
        layer.opacity = 1
        layer.frame = host.bounds.width > 0 ? host.bounds : CGRect(x: 0, y: 0, width: 320, height: 180)
        if layer.superlayer == nil { host.layer.insertSublayer(layer, at: 0) }
        // timebase 与主机时钟同步，PTS 用主机时钟，帧才不会被当过期/未来帧丢弃
        var tb: CMTimebase?
        if CMTimebaseCreateWithSourceClock(allocator: nil, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &tb) == noErr, let tb {
            CMTimebaseSetRate(tb, rate: 1.0)
            layer.controlTimebase = tb
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let c = AVPictureInPictureController(contentSource: source)
        c.delegate = self
        c.canStartPictureInPictureAutomaticallyFromInline = true
        c.requiresLinearPlayback = false
        controller = c
        // 持续喂帧（不只 PiP 激活后）：PiP 启动时 layer 已有画面。
        // 前台每 3 拍喂一帧保活（约 600ms，640 宽不卡），PiP 中每拍喂（200ms）。
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + 0.5, repeating: .milliseconds(200))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }
    func start(player: VLCMediaPlayer?) {
        if let player { self.player = player }
        guard let controller, !controller.isPictureInPictureActive else { return }
        feedFrame()  // 启动前先喂一帧，避免空 layer 启动成只有声音
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, let controller = self.controller, !controller.isPictureInPictureActive else { return }
            controller.startPictureInPicture()
        }
    }
    private func tick() {
        tickCount += 1
        if let host, host.bounds.width > 0 { layer.frame = host.bounds }
        let pipActive = controller?.isPictureInPictureActive ?? false
        if !pipActive && tickCount % 3 != 0 { return }
        feedFrame()
    }
    private func feedFrame() {
        guard !busy, let player, player.isPlaying else { return }
        busy = true
        frame += 1
        // 双文件交替，避免读到上一帧未写完的文件
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("pip-frame-\(frame % 2).jpg").path
        player.saveVideoSnapshot(at: path, withWidth: 640, andHeight: 0)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count > 1024,
              let image = UIImage(data: data), let cg = image.cgImage else { busy = false; return }
        enqueue(cgImage: cg)
        busy = false
    }
    private func enqueue(cgImage: CGImage) {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferCGImageCompatibilityKey as String: true, kCVPixelBufferCGBitmapContextCompatibilityKey as String: true]
        guard CVPixelBufferCreate(nil, cgImage.width, cgImage.height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixelBuffer) == kCVReturnSuccess,
              let pb = pixelBuffer else { return }
        CVPixelBufferLockBaseAddress(pb, [])
        if let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: cgImage.width, height: cgImage.height,
                               bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                               space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pb, formatDescriptionOut: &format) == noErr, let format else { return }
        // PTS 用主机时钟当前时间，与 controlTimebase 同步；DisplayImmediately 立即显示
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 5),
                                        presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pb, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary], let first = attachments.first {
            first[kCMSampleAttachmentKey_DisplayImmediately as String] = true
        }
        if layer.status == .failed { layer.flush() }
        layer.enqueue(sample)
    }
    // AVPictureInPictureSampleBufferPlaybackDelegate
    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if playing { player?.play() } else { player?.pause() }
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        let dur = Double(player?.media?.length.intValue ?? 0) / 1000.0
        return dur > 0 ? CMTimeRange(start: .zero, duration: CMTime(seconds: dur, preferredTimescale: 600)) : CMTimeRange(start: .zero, duration: .positiveInfinity)
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { !(player?.isPlaying ?? false) }
    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize newRenderSize: CMVideoDimensions) {}
    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval skipInterval: CMTime, completion: @escaping () -> Void) {
        let delta = Int32(min(max(CMTimeGetSeconds(skipInterval).isFinite ? CMTimeGetSeconds(skipInterval) : 0, -3600), 3600))
        if delta >= 0 { player?.jumpForward(delta) } else { player?.jumpBackward(-delta) }
        completion()
    }
}

struct TaskDetailView: View {
    @EnvironmentObject var manager: DownloadManager
    @ObservedObject var item: DownloadItem
    @Environment(\.dismiss) private var dismiss
    @State private var files: [DownloadManager.FileDetail] = []
    @State private var playURL: URL?
    @State private var diagText = ""
    @State private var showDiag = false
    @State private var pendingPlay: URL?
    private static let videoExts: Set<String> = ["mp4","mkv","mov","avi","ts","m4v","webm","flv","wmv","mpg","mpeg","3gp","m2ts"]
    private func isVideo(_ file: DownloadManager.FileDetail) -> Bool {
        Self.videoExts.contains((file.name as NSString).pathExtension.lowercased())
    }
    private func resolveFileURL(_ file: DownloadManager.FileDetail) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if file.path.hasPrefix("/") { candidates.append(URL(fileURLWithPath: file.path)) }
        let torrentDir = DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
        candidates.append(torrentDir.appendingPathComponent(file.path))
        candidates.append(item.finalURL)
        if let found = candidates.first(where: { fm.fileExists(atPath: $0.path) }) { return found }
        return (fm.enumerator(at: torrentDir, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.first { $0.lastPathComponent == file.name }
    }
    private func resolvePlayURL(_ file: DownloadManager.FileDetail) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if file.path.hasPrefix("/") { candidates.append(URL(fileURLWithPath: file.path)) }
        let torrentDir = DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
        candidates.append(torrentDir.appendingPathComponent(file.path))
        candidates.append(item.finalURL); candidates.append(item.partURL)
        var found = candidates.first { fm.fileExists(atPath: $0.path) }
        if found == nil, let all = fm.enumerator(at: torrentDir, includingPropertiesForKeys: nil)?.allObjects as? [URL] {
            found = all.first { $0.lastPathComponent == file.name }
        }
        guard let src = found else { return nil }
        if !src.pathExtension.isEmpty { return src } // 保留同目录，播放列表/上下集可用
        // 硬链接到带正确后缀的临时名，边下边看也能播（同现有边下边看做法）
        let link = fm.temporaryDirectory.appendingPathComponent("play-\(UUID().uuidString).\((file.name as NSString).pathExtension)")
        try? fm.removeItem(at: link)
        if (try? fm.linkItem(at: src, to: link)) != nil { return link }
        return src
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.fileName).font(.headline)
                        ProgressView(value: item.progress)
                        HStack {
                            Text("\(DownloadStore.formatBytes(item.downloadedBytes)) / \(item.totalBytes > 0 ? DownloadStore.formatBytes(item.totalBytes) : "未知")")
                            Spacer()
                            if item.state == .downloading { Text(DownloadStore.formatSpeed(item.speed)) }
                            Text("\(Int(min(max(item.progress.isFinite ? item.progress : 0, 0), 1) * 100))%")
                        }.font(.caption).foregroundStyle(.secondary)
                        if !item.message.isEmpty {
                            Text(item.message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("任务进度 · \(item.state.title)") }
                if item.torrentHash != nil || item.state == .magnet || item.peerCount > 0 {
                    Section("种子与连接数据") {
                        LabeledContent("已连接做种", value: "\(item.seedCount) 个")
                        LabeledContent("Tracker 已知做种 / 下载者",
                                       value: "\(item.knownSeedCount >= 0 ? "\(item.knownSeedCount)" : "未知") / \(item.knownPeerCount >= 0 ? "\(item.knownPeerCount)" : "未知")")
                        LabeledContent("连接总数 / 传数据 / 被阻塞",
                                       value: "\(item.peerCount) / \(item.activePeerCount) / \(item.chokedPeerCount)")
                        LabeledContent("uTP 连接 / 加密连接 / 直链种子",
                                       value: "\(item.utpPeerCount) / \(item.encryptedPeerCount) / \(item.webSeedCount)")
                        LabeledContent("下载 / 上传速度",
                                       value: "↓\(DownloadStore.formatSpeed(item.speed)) ↑\(DownloadStore.formatSpeed(item.uploadSpeed))")
                        LabeledContent("已上传 / 分享率",
                                       value: "\(DownloadStore.formatBytes(item.uploadedBytes)) / \(item.downloadedBytes > 0 ? String(format: "%.2f", Double(item.uploadedBytes) / Double(item.downloadedBytes)) : "--")")
                        LabeledContent("可用副本", value: item.availability > 0 ? String(format: "%.2f", item.availability) : "--")
                        LabeledContent("分片", value: item.piecesTotal > 0 ? "\(item.piecesHave) / \(item.piecesTotal)" : "--")
                        LabeledContent("最快节点 / 前5占比",
                                       value: "\(DownloadStore.formatSpeed(item.topPeerSpeed)) / \(Int(item.topPeerShare * 100))%")
                        if !item.speedDiagnosis.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("速度诊断").font(.subheadline.bold())
                                Text(item.speedDiagnosis).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("文件（\(files.count)）") {
                    if files.isEmpty {
                        Text("正在获取种子信息，稍等…").foregroundStyle(.secondary)
                    }
                    ForEach(files) { file in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .top, spacing: 6) {
                                Text(file.name).font(.subheadline).lineLimit(3)
                                if isVideo(file) {
                                    Spacer()
                                    ResolutionText(url: resolveFileURL(file))
                                    Image(systemName: "play.circle.fill").foregroundStyle(.blue)
                                }
                            }
                            ProgressView(value: file.progress)
                                .tint(file.progress >= 1 ? .green : .blue)
                            HStack {
                                Text("\(DownloadStore.formatBytes(file.done)) / \(DownloadStore.formatBytes(file.size))")
                                Spacer()
                                Text(file.progress >= 1 ? "已完成" : "\(Int(file.progress * 100))%")
                                    .foregroundStyle(file.progress >= 1 ? .green : .secondary)
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 3)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard isVideo(file), playURL == nil else { return }
                            guard let url = resolvePlayURL(file) else {
                                diagText = "找不到文件：\(file.name)"; showDiag = true; return
                            }
                            let check = PlayDiag.preflight(url, expectedSize: file.size, taskFinished: item.state == .finished)
                            PlayDiag.breadcrumb("详情点播自检 \(check.ok ? "通过" : "警告")", file: file.name, size: file.size)
                            if check.ok { playURL = url } else { pendingPlay = url; diagText = check.text; showDiag = true }
                        }
                    }
                }
            }
            .navigationTitle("文件详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .onAppear { files = manager.fileDetails(item) }
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
                if playURL == nil { files = manager.fileDetails(item) }
            }
            .alert("播放检测", isPresented: $showDiag) {
                Button("复制") { UIPasteboard.general.string = diagText }
                Button("知道了", role: .cancel) { pendingPlay = nil }
            } message: { Text(diagText) }
            .fullScreenCover(item: $playURL) { url in VLCPlayerView(url: url) }
        }
    }
}

struct DownloadedFilesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var files: [URL] = []
    var body: some View {
        NavigationStack {
            List(files, id: \.path) { url in
                HStack {
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).lineLimit(2)
                        Text(sizeText(url)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
            .navigationTitle("下载文件")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() } } }
            .onAppear { reload() }
        }
    }
    func reload() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let all = (try? FileManager.default.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey])) ?? []
        files = all.filter { ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true) && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func sizeText(_ url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
    }
}

// 文档选择器代理：选中回调 / 取消回调都先关选择器，再把 URL 交回播放页。
final class SubtitlePickerDelegate: NSObject, UIDocumentPickerDelegate {
    private let onPick: (URL?) -> Void
    init(onPick: @escaping (URL?) -> Void) { self.onPick = onPick }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let url = urls.first
        controller.dismiss(animated: true) { self.onPick(url) }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        controller.dismiss(animated: true) { self.onPick(nil) }
    }
}

// 系统音量桥：持有常驻 MPVolumeView，设置其滑杆即调整系统音量。
final class VolumeBridge: NSObject {
    weak var volumeView: MPVolumeView?
    func setVolume(_ v: Float) {
        guard let volumeView else { return }
        for sub in volumeView.subviews {
            if let slider = sub as? UISlider { slider.value = v; return }
        }
    }
}
struct VolumeHost: UIViewRepresentable {
    let bridge: VolumeBridge
    func makeUIView(context: Context) -> MPVolumeView {
        let vv = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 120, height: 30))
        vv.showsRouteButton = false
        bridge.volumeView = vv
        return vv
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) { bridge.volumeView = uiView }
}
