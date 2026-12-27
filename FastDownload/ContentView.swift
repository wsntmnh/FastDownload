import SwiftUI
import QuickLook
import AVKit
import MediaPlayer
import WebKit
import MobileVLCKit
import AVKit
import MediaPlayer

struct ContentView: View {
    @EnvironmentObject var manager: DownloadManager
    @Environment(\.scenePhase) private var scenePhase
    @State private var showAdd = false
    @State private var showSettings = false
    @State private var showQuark = false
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
            .fullScreenCover(item: $previewURL) { url in VLCPlayerView(url: url) }
            .onAppear { manager.checkClipboard() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { manager.checkClipboard() }
            }
        }
    }
}

struct DownloadRow: View {
    @EnvironmentObject var manager: DownloadManager
    @ObservedObject var item: DownloadItem
    @Binding var previewURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: iconName)
                    .foregroundStyle(iconColor)
                Text(item.fileName)
                    .font(.headline)
                    .lineLimit(2)
                Spacer()
                Text(item.state.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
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
                    Text("\(Int(item.progress * 100))%")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            if item.state == .finished {
                Text(DownloadStore.formatBytes(item.totalBytes))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if item.peerCount > 0 || item.state == .magnet {
                Text("种子：\(item.peerCount) peer · \(DownloadStore.formatSpeed(item.speed)) · \(Int(item.progress * 100))%")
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
                    Button(role: .destructive) { manager.cancelAndDelete(item) } label: {
                        Label("取消", systemImage: "xmark")
                    }
                case .paused, .failed, .waiting:
                    Button { manager.resume(item) } label: { Label("继续", systemImage: "play.fill") }
                    Button(role: .destructive) { manager.cancelAndDelete(item) } label: {
                        Label("删除", systemImage: "trash")
                    }
                case .finished:
                    Button { previewURL = item.finalURL } label: { Label("播放", systemImage: "play.rectangle.fill") }
                    ShareLink(item: item.finalURL) { Label("分享", systemImage: "square.and.arrow.up") }
                    Button(role: .destructive) { manager.deleteFinishedFile(item) } label: {
                        Label("删除", systemImage: "trash")
                    }
                case .magnet:
                    Button { manager.resumeMagnet(item) } label: { Label("开始下载", systemImage: "play.fill") }
                    Button(role: .destructive) { manager.cancelAndDelete(item) } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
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
                    LabeledContent("版本", value: "1.8.5")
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
    func startPiP() {
        // VLC drawable PiP via AVPictureInPictureController if supported
        if AVPictureInPictureController.isPictureInPictureSupported() {
            // fallback: keep playing in background
        }
    }
    func searchSubs() {
        let name = subQuery.isEmpty ? url.deletingPathExtension().lastPathComponent : subQuery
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
    func timeText(_ ms: Int32) -> String { let s = Int(ms)/1000; return String(format: "%d:%02d:%02d", s/3600, (s%3600)/60, s%60) }
    let url: URL
    @State private var status = "加载中…"
    @State private var player: VLCMediaPlayer?
    @State private var position: Double = 0
    @State private var playing = true
    @State private var showAudio = false
    @State private var showSubs = false
    @State private var showSubFile = false
    @State private var showControls = true
    @Environment(\.dismiss) private var dismiss
    @State private var tick = 0
    @State private var lastTap = Date()
    @State private var locked = false
    @State private var showLock = false
    @State private var onlineSubs: [(String,String)] = []
    @State private var showOnline = false
    @State private var subQuery = ""
    @State private var showSubSearch = false
    var body: some View {
        ZStack {
            VLCView(url: url, status: $status, player: $player, position: $position).allowsHitTesting(false)
            if locked && showLock { VStack { HStack { Spacer(); Button { locked = false; showControls = true; lastTap = Date() } label: { Image(systemName: "lock.fill").font(.title).foregroundStyle(.white) }.padding(.top, 50).padding(.horizontal) }; Spacer() } }
            GeometryReader { geo in
                HStack(spacing: 0) {
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture().onChanged { v in UIScreen.main.brightness = min(max(UIScreen.main.brightness - v.translation.height/5000, 0), 1) })
                    Color.clear.contentShape(Rectangle()).gesture(DragGesture().onChanged { v in
                        let vol = MPVolumeView(); if let slider = vol.subviews.first(where: { $0 is UISlider }) as? UISlider { slider.value = min(max(slider.value - Float(v.translation.height)/5000, 0), 1) }
                    })
                }
            }.allowsHitTesting(!showControls)
            Color.clear.contentShape(Rectangle()).allowsHitTesting(!showControls).onTapGesture { if locked { showLock.toggle() } else { showControls = true }; lastTap = Date() }
            VStack {
                if showControls {
                HStack { Spacer()
                    Button { startPiP() } label: { Image(systemName: "pip.enter").font(.title).foregroundStyle(.white) }
                    Button { locked.toggle(); if locked { showControls = false } } label: { Image(systemName: locked ? "lock.fill" : "lock.open.fill").font(.title).foregroundStyle(.white) }
                    Menu {
                        Button("音轨") { showAudio = true }
                        Button("字幕") { showSubs = true }
                        Button("添加字幕") { showSubFile = true }
                        Button("在线字幕") { subQuery = url.deletingPathExtension().lastPathComponent; showSubSearch = true }
                        
                        Menu("倍速") { ForEach([0.5,0.75,1.0,1.25,1.5,2.0], id: \.self) { r in Button("\(r)x") { player?.rate = Float(r) } } }
                    } label: { Image(systemName: "gearshape.fill").font(.title).foregroundStyle(.white) }
                    Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title).foregroundStyle(.white) } }
                    .padding(.top, 50).padding(.horizontal)
                }
                Spacer()
                if showControls {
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
                    HStack(spacing: 40) {
                        Button { player?.jumpBackward(10) } label: { Image(systemName: "gobackward.10").font(.title) }
                        Button {
                            if playing { player?.pause() } else { player?.play() }
                            playing.toggle()
                        } label: { Image(systemName: playing ? "pause.fill" : "play.fill").font(.largeTitle) }
                        Button { player?.jumpForward(10) } label: { Image(systemName: "goforward.10").font(.title) }
                    }.foregroundStyle(.white).padding(.bottom, 8)
                }
            }.onTapGesture { showControls.toggle(); lastTap = Date() }
        }.background(.black).ignoresSafeArea().preferredColorScheme(.dark)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in tick += 1; if let pl = player { position = Double(pl.position); UserDefaults.standard.set(Double(pl.position), forKey: "pos_" + url.lastPathComponent) }; if Date().timeIntervalSince(lastTap) > 3 { showControls = false } }
        .confirmationDialog("音轨", isPresented: $showAudio) {
            Button("关闭音频") { player?.currentAudioTrackIndex = -1 }
            ForEach(Array(((player?.audioTrackNames as? [String]) ?? []).enumerated()), id: \.offset) { i, name in
                Button("音轨：\(name)") {
                    if let idx = player?.audioTrackIndexes as? [NSNumber], i < idx.count { player?.currentAudioTrackIndex = idx[i].int32Value }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .fileImporter(isPresented: $showSubFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result {
                _ = url.startAccessingSecurityScopedResource()
                player?.addPlaybackSlave(url, type: .subtitle, enforce: true)
            }
        }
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
            Button("关闭字幕") { player?.currentVideoSubTitleIndex = -1 }
            Button("取消", role: .cancel) {}
        }
    }
}
struct VLCView: UIViewRepresentable {
    let url: URL
    @Binding var status: String
    @Binding var player: VLCMediaPlayer?
    @Binding var position: Double
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.backgroundColor = .black
        let player = VLCMediaPlayer()
        player.delegate = context.coordinator
        player.drawable = view
        let media = VLCMedia(url: url)
        media.addOptions(["network-caching": 3000])
        player.media = media
        player.play()
        context.coordinator.player = player
        DispatchQueue.main.async { self.player = player; let saved = UserDefaults.standard.double(forKey: "pos_" + url.lastPathComponent); if saved > 0.01 && saved < 0.99 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { player.position = Float(saved) } } }
        context.coordinator.status = $status
        context.coordinator.position = $position
        return view
    }
    func updateUIView(_ uiView: UIView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    class Coordinator: NSObject, VLCMediaPlayerDelegate {
        var player: VLCMediaPlayer?
        var status: Binding<String>?
        var position: Binding<Double>?
        func mediaPlayerStateChanged(_ aNotification: Notification) {
            guard let p = player else { return }
            let s = "状态 \(p.state.rawValue) 时长 \(p.media?.length.intValue ?? 0)ms 可播 \(p.isSeekable)"
            DispatchQueue.main.async { self.status?.wrappedValue = s; self.position?.wrappedValue = Double(p.position) }
        }
    }
}

struct QuarkView: View {
    @State private var link = ""
    @EnvironmentObject var manager: DownloadManager
    var body: some View {
        NavigationStack {
            VStack {
                HStack { TextField("夸克分享链接", text: $link).textFieldStyle(.roundedBorder)
                    Button("解析下载") { parseQuark() } }.padding()
                QuarkWebView(url: URL(string: "https://pan.quark.cn/")!)
            }
                .navigationTitle("夸克网盘")
        }
    }
}
extension QuarkView {
    func parseQuark() {
        guard let pwd = link.components(separatedBy: "/s/").last?.components(separatedBy: "?").first else { return }
        Task {
            var req = URLRequest(url: URL(string: "https://pan.quark.cn/1/clouddrive/share/sharepage/token?pr=ucpro&fr=pc")!)
            req.httpMethod = "POST"; req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["pwd_id": pwd, "passcode": ""])
            guard let (d1, _) = try? await URLSession.shared.data(for: req),
                  let j1 = try? JSONSerialization.jsonObject(with: d1) as? [String: Any],
                  let stoken = (j1["data"] as? [String: Any])?["stoken"] as? String else { return }
            let detail = URL(string: "https://pan.quark.cn/1/clouddrive/share/sharepage/detail?pr=ucpro&fr=pc&pwd_id=\(pwd)&stoken=\(stoken)&pdir_fid=0&_page=1&_size=50")!
            guard let (d2, _) = try? await URLSession.shared.data(from: detail),
                  let j2 = try? JSONSerialization.jsonObject(with: d2) as? [String: Any],
                  let list = ((j2["data"] as? [String: Any])?["list"] as? [[String: Any]])?.first,
                  let fid = list["fid"] as? String else { return }
            let token = list["share_fid_token"] as? String ?? ""
            var req3 = URLRequest(url: URL(string: "https://drive-pc.quark.cn/1/clouddrive/file/download?entry=ft&fr=pc&pr=ucpro")!)
            req3.httpMethod = "POST"; req3.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req3.setValue("Mozilla/5.0 quark-cloud-drive/3.20.0 Chrome/112 Channel/pckk_other_ch", forHTTPHeaderField: "User-Agent")
            req3.httpBody = try? JSONSerialization.data(withJSONObject: ["fids": [fid], "fids_token": [token], "pwd_id": pwd, "stoken": stoken])
            guard let (d3, _) = try? await URLSession.shared.data(for: req3),
                  let j3 = try? JSONSerialization.jsonObject(with: d3) as? [String: Any],
                  let url = ((j3["data"] as? [[String: Any]])?.first)?["download_url"] as? String else { return }
            await MainActor.run { _ = manager.add(link: url) }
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
