import Foundation
import UIKit

/// 下载引擎：HTTP 多连接分片并行（Range）+ 断点续传；
/// 服务器不支持 Range 或开启后台模式时走 URLSession background 单连接。
final class DownloadManager: NSObject, ObservableObject {
    @Published var items: [DownloadItem] = []
    @Published var clipboardHint: String?

    @AppStorageValue(key: "fd.threads", default: 8) var threads: Int
    @AppStorageValue(key: "fd.maxTasks", default: 2) var maxTasks: Int
    @AppStorageValue(key: "fd.background", default: false) var backgroundMode: Bool

    private var chunkSessions: [UUID: URLSession] = [:]
    private var segmentTasks: [Int: SegmentContext] = [:] // taskIdentifier -> context
    private var bgSession: URLSession!
    private var bgTasks: [UUID: URLSessionDownloadTask] = [:]
    private var bgTaskItem: [Int: UUID] = [:]
    private var speedTimer: Timer?
    private var lastSample: [UUID: (Date, Int64)] = [:]
    private var saveCounter = 0
    private var torrentTasks: [UUID: TorrentTask] = [:]
    // URLSession delegate 在后台队列回调，与主线程同时读写字典会并发崩溃，统一加锁
    private let dictLock = NSLock()
    private func locked<T>(_ body: () -> T) -> T { dictLock.lock(); defer { dictLock.unlock() }; return body() }
    private let persistQueue = DispatchQueue(label: "fd.persist", qos: .utility)
    private var lastPersist = Date.distantPast

    private final class SegmentContext {
        let itemID: UUID
        let segmentIndex: Int
        var handle: FileHandle?
        var received: Int64 = 0
        var baseDone: Int64 = 0
        var expectedStatus = 206
        init(itemID: UUID, segmentIndex: Int) {
            self.itemID = itemID
            self.segmentIndex = segmentIndex
        }
    }

    override init() {
        super.init()
        items = DownloadStore.load()
        let config = URLSessionConfiguration.background(withIdentifier: "com.shidongliang.fastdownload.bg")
        config.sessionSendsLaunchEvents = true
        config.isDiscretionary = false
        bgSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        // 恢复后台任务对应关系
        bgSession.getAllTasks { [weak self] tasks in
            guard let self else { return }
            self.locked {
                for task in tasks {
                    if let downloadTask = task as? URLSessionDownloadTask,
                       let desc = task.taskDescription,
                       let uuid = UUID(uuidString: desc) {
                        self.bgTasks[uuid] = downloadTask
                        self.bgTaskItem[task.taskIdentifier] = uuid
                    }
                }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                                               object: nil, queue: .main) { _ in
            PlayDiag.logDownload("收到内存警告 内存=\(PlayDiag.memoryText)，清分辨率缓存")
            VideoResolution.clearCache()
        }
        speedTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.sampleSpeeds()
        }
    }

    // MARK: - 新建

    func add(link raw: String, userAgent: String? = nil, preferredName: String? = nil) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = Self.normalizeMagnet(text)
        guard !text.isEmpty else { return "链接为空" }
        if let decoded = Self.decodeThunder(text) { text = decoded }
        // 一段文本里多个 magnet 自动拆成多个任务
        let magnets = Self.extractMagnets(text)
        if !magnets.isEmpty {
            var added = 0
            for magnet in magnets {
                guard let info = MagnetInfo.parse(magnet),
                      TorrentUtil.hashData(from: info.hash) != nil else { continue }
                if items.contains(where: { $0.urlString == magnet && $0.state != .finished }) { continue }
                let name = info.name ?? "磁力 \(info.hash.prefix(8))"
                let taken = Set(items.map(\.fileName))
                let item = DownloadItem(urlString: magnet,
                                        fileName: DownloadStore.uniqueName(name, taken: taken),
                                        state: .waiting)
                item.message = "磁力下载准备中…"
                items.insert(item, at: 0)
                added += 1
            }
            persist()
            pumpQueue()
            return added == 0 ? "磁力链接格式不对或已在列表中" : nil
        }
        let link = text
        guard let url = URL(string: link),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "只支持 http/https 直链、magnet 磁力、thunder 迅雷链接"
        }
        var name = preferredName ?? (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent)
        if name.isEmpty || name == "/" { name = "download.bin" }
        let taken = Set(items.map(\.fileName))
        let item = DownloadItem(urlString: link, fileName: DownloadStore.uniqueName(name, taken: taken)); item.userAgent = userAgent
        items.insert(item, at: 0)
        persist()
        pumpQueue()
        return nil
    }

    /// thunder:// 是 base64(AA + 真实链接 + ZZ)
    static func decodeThunder(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("thunder://") else { return nil }
        var payload = String(trimmed.dropFirst("thunder://".count))
        if let end = payload.firstIndex(where: { $0.isWhitespace }) {
            payload = String(payload[..<end])
        }
        payload = payload.removingPercentEncoding ?? payload
        guard let data = Data(base64Encoded: payload),
              var decoded = String(data: data, encoding: .utf8) else { return nil }
        if decoded.hasPrefix("AA") { decoded.removeFirst(2) }
        if decoded.hasSuffix("ZZ") { decoded.removeLast(2) }
        return decoded
    }

    static func normalizeMagnet(_ text: String) -> String {
        var t = text
        // 复制时被插入空格/换行的磁力链接：去掉空白
        if t.lowercased().contains("magnet") {
            t = t.components(separatedBy: .whitespacesAndNewlines).joined()
        }
        for bad in ["http://magnet/?", "https://magnet/?", "http://magnet?", "https://magnet?", "magnet://?"] {
            t = t.replacingOccurrences(of: bad, with: "magnet:?", options: .caseInsensitive)
        }
        return t
    }
    static func extractMagnets(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(
            pattern: "magnet:\\?[^\\s\"']+", options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    func checkClipboard() {
        guard let rawText = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        let text = Self.normalizeMagnet(rawText)
        guard
              !text.isEmpty, text.count < 8192 else { return }
        let lower = text.lowercased()
        let magnets = Self.extractMagnets(text)
        let isHTTP = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.contains("thunder://")
        guard !magnets.isEmpty || isHTTP else { return }
        // 已建过任务的不重复建
        let links = magnets.isEmpty ? [text] : magnets
        if links.allSatisfy({ link in items.contains(where: { $0.urlString == link }) }) { return }
        // 自动建任务开始下载，不只提示
        _ = add(link: text)
        clipboardHint = nil
    }

    // MARK: - 控制

    struct FileDetail: Identifiable {
        var id: String { path }
        var name: String; var path: String; var size: Int64; var done: Int64
        var progress: Double { size > 0 ? min(1, Double(done) / Double(size)) : 0 }
    }

    /// 任务内每个文件进度：磁力查 libtorrent，单文件任务返回自身
    func fileDetails(_ item: DownloadItem) -> [FileDetail] {
        if item.urlString.lowercased().hasPrefix("magnet:") {
            let hash = item.torrentHash ?? MagnetInfo.parse(item.urlString)?.hash.lowercased()
            if let hash {
                let files = TorrentBridge.shared().files(forHash: hash)
                if !files.isEmpty {
                    return files.map {
                        FileDetail(name: $0["name"] as? String ?? "",
                                   path: $0["path"] as? String ?? "",
                                   size: ($0["size"] as? NSNumber)?.int64Value ?? 0,
                                   done: ($0["done"] as? NSNumber)?.int64Value ?? 0)
                    }
                }
            }
            // 元数据未到/任务未启动：扫任务目录已有文件
            let dir = DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
            let urls = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey])?.allObjects as? [URL]) ?? []
            let found = urls.filter { ((try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true) }
                .map { url -> FileDetail in
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    return FileDetail(name: url.lastPathComponent, path: url.path, size: size, done: size)
                }
            if !found.isEmpty { return found }
        }
        let done = item.state == .finished ? max(item.totalBytes, item.downloadedBytes) : item.downloadedBytes
        return [FileDetail(name: item.fileName, path: item.fileName,
                           size: max(item.totalBytes, done), done: done)]
    }

    func pause(_ item: DownloadItem) {
        if let task = torrentTasks.removeValue(forKey: item.id) { task.stop() }
        if let session = chunkSessions[item.id] {
            session.invalidateAndCancel()
            chunkSessions[item.id] = nil
        }
        if let task = bgTasks[item.id] {
            task.cancel(byProducingResumeData: { [weak self] data in
                DispatchQueue.main.async {
                    item.resumeData = data
                    self?.persist()
                }
            })
            bgTasks[item.id] = nil
        }
        item.state = .paused
        item.speed = 0
        persist()
        pumpQueue()
    }

    func resumeMagnet(_ item: DownloadItem) {
        item.state = .waiting
        item.message = ""
        persist()
        pumpQueue()
    }

    func resume(_ item: DownloadItem) {
        guard item.state == .paused || item.state == .failed else { return }
        item.state = .waiting
        item.message = ""
        persist()
        pumpQueue()
    }

    func cancelAndDelete(_ item: DownloadItem) {
        let wasFinished = item.state == .finished
        pause(item)
        TorrentTask(itemID: item.id, magnet: item.urlString).cleanupCaches(deleteFiles: true)
        try? FileManager.default.removeItem(at: item.partURL)
        if wasFinished { try? FileManager.default.removeItem(at: item.finalURL) }
        if item.state == .finished {
            try? FileManager.default.removeItem(at: item.finalURL)
        }
        items.removeAll { $0.id == item.id }
        persist()
        pumpQueue()
    }

    func deleteFinishedFile(_ item: DownloadItem) {
        try? FileManager.default.removeItem(at: item.finalURL)
        items.removeAll { $0.id == item.id }
        persist()
    }

    private var activeCount: Int {
        items.filter { $0.state == .downloading || $0.state == .probing }.count
    }

    private func pumpQueue() {
        for item in items.reversed() where item.state == .waiting {
            if activeCount >= max(1, maxTasks) { break }
            start(item)
        }
    }

    private func start(_ item: DownloadItem) {
        if item.urlString.lowercased().hasPrefix("magnet:") {
            startTorrent(item)
            return
        }
        guard let url = URL(string: item.urlString) else {
            item.state = .failed
            item.message = "链接无效"
            return
        }
        item.state = .probing
        if backgroundMode {
            startBackground(item, url: url)
            return
        }
        // 探测 Range 支持和总大小：GET bytes=0-0
        var req = URLRequest(url: url)
        if let ua = item.userAgent { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.timeoutInterval = 30
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = max(1, threads)
        let probe = URLSession(configuration: config)
        probe.dataTask(with: req) { [weak self] _, response, error in
            DispatchQueue.main.async {
                guard let self, item.state == .probing else { return }
                if let error {
                    item.state = .failed
                    item.message = "连接失败：\(error.localizedDescription)"
                    self.persist()
                    self.pumpQueue()
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    item.state = .failed
                    item.message = "服务器响应异常"
                    self.persist()
                    self.pumpQueue()
                    return
                }
                if http.statusCode == 206,
                   let range = http.value(forHTTPHeaderField: "Content-Range"),
                   let total = Self.parseContentRangeTotal(range), total > 0 {
                    item.supportsRange = true
                    if item.totalBytes != total {
                        item.totalBytes = total
                        item.segments = []
                        item.downloadedBytes = 0
                    }
                    self.applyFileName(from: http, item: item)
                    self.startChunked(item, url: url)
                } else if (200...299).contains(http.statusCode) {
                    // 不支持 Range：后台单连接
                    item.supportsRange = false
                    if http.expectedContentLength > 0 { item.totalBytes = http.expectedContentLength }
                    self.applyFileName(from: http, item: item)
                    self.startBackground(item, url: url)
                } else {
                    item.state = .failed
                    item.message = "服务器返回 \(http.statusCode)"
                    self.persist()
                    self.pumpQueue()
                }
            }
        }.resume()
    }

    private static func parseContentRangeTotal(_ value: String) -> Int64? {
        // bytes 0-0/12345
        guard let slash = value.lastIndex(of: "/") else { return nil }
        return Int64(value[value.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }

    private func applyFileName(from http: HTTPURLResponse, item: DownloadItem) {
        guard item.downloadedBytes == 0, item.segments.isEmpty else { return }
        if let disposition = http.value(forHTTPHeaderField: "Content-Disposition"),
           let name = Self.fileName(fromDisposition: disposition) {
            let taken = Set(items.filter { $0.id != item.id }.map(\.fileName))
            item.fileName = DownloadStore.uniqueName(name, taken: taken)
        }
    }

    private static func fileName(fromDisposition value: String) -> String? {
        // filename*=UTF-8''xxx 或 filename="xxx"
        if let range = value.range(of: "filename*=") {
            var rest = String(value[range.upperBound...])
            if let semi = rest.firstIndex(of: ";") { rest = String(rest[..<semi]) }
            rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            if let idx = rest.range(of: "''") { rest = String(rest[idx.upperBound...]) }
            return rest.removingPercentEncoding ?? rest
        }
        if let range = value.range(of: "filename=") {
            var rest = String(value[range.upperBound...])
            if let semi = rest.firstIndex(of: ";") { rest = String(rest[..<semi]) }
            return rest.trimmingCharacters(in: CharacterSet(charactersIn: " \""))
        }
        return nil
    }


    // MARK: - 磁力下载

    private func startTorrent(_ item: DownloadItem) {
        guard MagnetInfo.parse(item.urlString) != nil else {
            item.state = .failed
            item.message = "磁力链接格式不对"
            persist(); pumpQueue()
            return
        }
        item.state = .downloading
        item.message = "寻找 peer…"
        lastSample[item.id] = (Date(), item.downloadedBytes)
        let task = TorrentTask(itemID: item.id, magnet: item.urlString)
        torrentTasks[item.id] = task
        task.onHash = { [weak self, weak item] hash in
            DispatchQueue.main.async { item?.torrentHash = hash; self?.persist() }
        }
        task.onProgress = { [weak item] downloaded, total, stats, message in
            DispatchQueue.main.async {
                guard let item, item.state == .downloading else { return }
                if total > 0 { item.totalBytes = total }
                item.downloadedBytes = max(item.downloadedBytes, downloaded)
                item.peerCount = stats.peers
                item.seedCount = stats.seeds
                item.knownSeedCount = stats.knownSeeds
                item.knownPeerCount = stats.knownPeers
                item.activePeerCount = stats.activePeers
                item.chokedPeerCount = stats.chokedPeers
                item.utpPeerCount = stats.utpPeers
                item.encryptedPeerCount = stats.encryptedPeers
                item.webSeedCount = stats.webSeeds
                item.speed = stats.downRate
                item.uploadSpeed = stats.upRate
                item.availability = stats.availability
                item.piecesHave = stats.piecesHave
                item.piecesTotal = stats.piecesTotal
                item.uploadedBytes = stats.uploaded
                item.topPeerSpeed = stats.topPeerRate
                item.topPeerShare = stats.topPeerShare
                if item.speedDiagnosis != stats.diagnosis { item.speedDiagnosis = stats.diagnosis }
                item.message = message
            }
        }
        task.onMetadata = { [weak self, weak item] name, total in
            DispatchQueue.main.async {
                guard let self, let item else { return }
                item.totalBytes = total
                if item.downloadedBytes == 0 {
                    let taken = Set(self.items.filter { $0.id != item.id }.map(\.fileName))
                    item.fileName = DownloadStore.uniqueName(name, taken: taken)
                }
                self.persist()
            }
        }
        task.onFinish = { [weak self, weak item] name in
            DispatchQueue.main.async {
                guard let self, let item else { return }
                let task = self.torrentTasks.removeValue(forKey: item.id)
                self.finishTorrent(item, task: task, torrentName: name)
            }
        }
        task.onFail = { [weak self, weak item] message in
            DispatchQueue.main.async {
                guard let self, let item else { return }
                item.state = .failed
                item.message = message
                self.torrentTasks.removeValue(forKey: item.id)
                self.persist(); self.pumpQueue()
            }
        }
        task.start()
        persist()
    }

    private func finishTorrent(_ item: DownloadItem, task: TorrentTask?, torrentName: String) {
        let fm = FileManager.default
        do {
            // libtorrent 下到任务独立目录，完成移到 Documents 根目录
            let saveDir = task?.saveDir
                ?? DownloadStore.documents.appendingPathComponent(".torrent-\(item.id.uuidString)")
            let source = saveDir.appendingPathComponent(torrentName)
            if fm.fileExists(atPath: source.path) {
                let taken = Set(items.filter { $0.id != item.id }.map(\.fileName))
                item.fileName = DownloadStore.uniqueName(torrentName, taken: taken)
                try? fm.removeItem(at: item.finalURL)
                try fm.moveItem(at: source, to: item.finalURL)
            }
            try? fm.removeItem(at: saveDir)
            item.state = .finished
            item.downloadedBytes = item.totalBytes
            item.speed = 0
            item.peerCount = 0
            item.message = "已保存到文件 App「极速下载」文件夹"
        } catch {
            item.state = .failed
            item.message = "保存文件失败：\(error.localizedDescription)"
        }
        persist()
        pumpQueue()
    }

    // MARK: - 分片下载

    private func startChunked(_ item: DownloadItem, url: URL) {
        let threadCount = item.userAgent != nil ? 32 : max(1, min(32, threads))
        if item.segments.isEmpty {
            let segmentCount = max(threadCount, min(threadCount * 4, Int(max(1, item.totalBytes / (2 * 1024 * 1024)))))
            let size = (item.totalBytes + Int64(segmentCount) - 1) / Int64(segmentCount)
            var segments: [Segment] = []
            var start: Int64 = 0
            while start < item.totalBytes {
                let end = min(item.totalBytes - 1, start + size - 1)
                segments.append(Segment(start: start, end: end))
                start = end + 1
            }
            item.segments = segments
            item.downloadedBytes = 0
        }
        // 准备 .part 文件（预分配到总大小）
        let fm = FileManager.default
        if !fm.fileExists(atPath: item.partURL.path) {
            fm.createFile(atPath: item.partURL.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: item.partURL) {
            let current = (try? fm.attributesOfItem(atPath: item.partURL.path)[.size] as? Int64) ?? 0
            if current != item.totalBytes {
                try? handle.truncate(atOffset: UInt64(item.totalBytes))
            }
            try? handle.close()
        }
        item.downloadedBytes = item.segments.reduce(0) { $0 + $1.done }
        item.state = .downloading
        item.message = "多连接加速：\(threadCount) 线程 · \(item.segments.count) 分片"
        lastSample[item.id] = (Date(), item.downloadedBytes)

        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = threadCount
        config.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        chunkSessions[item.id] = session
        launchSegments(item, url: url, session: session, threadCount: threadCount)
        persist()
    }

    private func launchSegments(_ item: DownloadItem, url: URL, session: URLSession, threadCount: Int) {
        let running = segmentTasks.values.filter { $0.itemID == item.id }.count
        var slots = threadCount - running
        for (index, segment) in item.segments.enumerated() where slots > 0 {
            if segment.isComplete { continue }
            if segmentTasks.values.contains(where: { $0.itemID == item.id && $0.segmentIndex == index }) { continue }
            let from = segment.start + segment.done
            var req = URLRequest(url: url)
            if let ua = item.userAgent { req.setValue(ua, forHTTPHeaderField: "User-Agent") }
            req.setValue("bytes=\(from)-\(segment.end)", forHTTPHeaderField: "Range")
            req.timeoutInterval = 60
            let task = session.dataTask(with: req)
            let context = SegmentContext(itemID: item.id, segmentIndex: index)
            context.baseDone = segment.done
            locked { segmentTasks[task.taskIdentifier] = context }
            task.resume()
            slots -= 1
        }
        if item.segments.allSatisfy(\.isComplete) {
            finishChunked(item)
        }
    }

    private func finishChunked(_ item: DownloadItem) {
        chunkSessions[item.id]?.finishTasksAndInvalidate()
        chunkSessions[item.id] = nil
        let fm = FileManager.default
        try? fm.removeItem(at: item.finalURL)
        do {
            try fm.moveItem(at: item.partURL, to: item.finalURL)
            item.state = .finished
            item.downloadedBytes = item.totalBytes
            item.speed = 0
            item.message = "已保存到文件 App「极速下载」文件夹"
        } catch {
            item.state = .failed
            item.message = "保存文件失败：\(error.localizedDescription)"
        }
        persist()
        pumpQueue()
    }

    // MARK: - 后台单连接

    private func startBackground(_ item: DownloadItem, url: URL) {
        item.state = .downloading
        item.message = backgroundMode ? "后台下载（单连接）" : "服务器不支持分片，后台单连接下载"
        lastSample[item.id] = (Date(), item.downloadedBytes)
        let task: URLSessionDownloadTask
        if let resumeData = item.resumeData {
            task = bgSession.downloadTask(withResumeData: resumeData)
            item.resumeData = nil
        } else {
            var bgReq = URLRequest(url: url)
            if let ua = item.userAgent { bgReq.setValue(ua, forHTTPHeaderField: "User-Agent") }
            task = bgSession.downloadTask(with: bgReq)
        }
        task.taskDescription = item.id.uuidString
        bgTasks[item.id] = task
        bgTaskItem[task.taskIdentifier] = item.id
        task.resume()
        persist()
    }

    // MARK: - 速度与保存

    private func sampleSpeeds() {
        let now = Date()
        for item in items where item.state == .downloading {
            // 磁力速度由 TorrentTask 用 libtorrent 速率平滑给出，这里采样会抖
            if item.torrentHash != nil || item.urlString.lowercased().hasPrefix("magnet:") { continue }
            if let (date, bytes) = lastSample[item.id] {
                let dt = now.timeIntervalSince(date)
                if dt > 0 {
                    let instant = Double(item.downloadedBytes - bytes) / dt
                    item.speed = item.speed == 0 ? instant : item.speed * 0.6 + instant * 0.4
                }
            }
            lastSample[item.id] = (now, item.downloadedBytes)
        }
        saveCounter += 1
        if saveCounter % 10 == 0 { persist() } // 每 5 秒存一次进度，断点续传
    }

    func persist() {
        // 节流+串行后台写：进度回调频繁时不再每5秒主线程同步编码写盘
        let now = Date()
        guard now.timeIntervalSince(lastPersist) > 2 else { return }
        lastPersist = now
        let snapshot = items
        persistQueue.async { DownloadStore.save(snapshot) }
    }
    func persistNow() {
        lastPersist = Date()
        let snapshot = items
        persistQueue.async { DownloadStore.save(snapshot) }
    }

    private func item(by id: UUID) -> DownloadItem? {
        items.first { $0.id == id }
    }
}

// MARK: - URLSessionDelegate

extension DownloadManager: URLSessionDataDelegate, URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let context = locked({ segmentTasks[dataTask.taskIdentifier] }),
              let http = response as? HTTPURLResponse else {
            completionHandler(.allow)
            return
        }
        if http.statusCode != 206 {
            // 分片请求被服务器忽略 Range，取消并报错，避免写坏文件
            DispatchQueue.main.async { [weak self] in
                guard let self, let item = self.item(by: context.itemID) else { return }
                self.chunkSessions[item.id]?.invalidateAndCancel()
                self.chunkSessions[item.id] = nil
                item.state = .failed
                item.message = "服务器分片响应异常（\(http.statusCode)），点继续重试"
                self.persist()
                self.pumpQueue()
            }
            completionHandler(.cancel)
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let item = self.item(by: context.itemID),
                  context.segmentIndex < item.segments.count else { return }
            let segment = item.segments[context.segmentIndex]
            if let handle = try? FileHandle(forWritingTo: item.partURL) {
                try? handle.seek(toOffset: UInt64(segment.start + segment.done))
                context.handle = handle
            }
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let context = locked({ segmentTasks[dataTask.taskIdentifier] }) else { return }
        // FileHandle 写入在 delegate 队列串行执行；进度回主线程更新
        if context.handle == nil {
            // didReceive response 的主线程回调可能还没建好 handle，这里兜底
            let semaphore = DispatchSemaphore(value: 0)
            DispatchQueue.main.async { [weak self] in
                if let self, let item = self.item(by: context.itemID),
                   context.segmentIndex < item.segments.count, context.handle == nil {
                    let segment = item.segments[context.segmentIndex]
                    if let handle = try? FileHandle(forWritingTo: item.partURL) {
                        try? handle.seek(toOffset: UInt64(segment.start + segment.done + context.received))
                        context.handle = handle
                    }
                }
                semaphore.signal()
            }
            semaphore.wait()
        }
        try? context.handle?.write(contentsOf: data)
        context.received += Int64(data.count)
        let received = context.received
        DispatchQueue.main.async { [weak self] in
            guard let self, let item = self.item(by: context.itemID),
                  context.segmentIndex < item.segments.count else { return }
            item.segments[context.segmentIndex].done = min(
                item.segments[context.segmentIndex].length, context.baseDone + received)
            item.downloadedBytes = item.segments.reduce(0) { $0 + $1.done }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let context = locked({ segmentTasks.removeValue(forKey: task.taskIdentifier) }) {
            try? context.handle?.close()
            DispatchQueue.main.async { [weak self] in
                guard let self, let item = self.item(by: context.itemID) else { return }
                guard item.state == .downloading, let session = self.chunkSessions[item.id],
                      let url = URL(string: item.urlString) else { return }
                if let error, (error as NSError).code != NSURLErrorCancelled {
                    // 单分片失败：稍后重试该分片（已下载部分保留）
                    item.message = "分片连接中断，自动重试中…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        guard let self, item.state == .downloading,
                              let session = self.chunkSessions[item.id] else { return }
                        self.launchSegments(item, url: url, session: session,
                                            threadCount: max(1, min(32, self.threads)))
                    }
                    return
                }
                if item.segments.allSatisfy(\.isComplete) {
                    self.finishChunked(item)
                } else {
                    self.launchSegments(item, url: url, session: session,
                                        threadCount: max(1, min(32, self.threads)))
                }
                self.persist()
            }
            return
        }
        // 后台下载完成/失败在 download delegate 里处理文件，这里只处理错误状态
        if let itemID = locked({ bgTaskItem.removeValue(forKey: task.taskIdentifier) }),
           let error, (error as NSError).code != NSURLErrorCancelled {
            DispatchQueue.main.async { [weak self] in
                guard let self, let item = self.item(by: itemID), item.state == .downloading else { return }
                item.state = .failed
                item.message = "下载失败：\(error.localizedDescription)"
                item.speed = 0
                self.bgTasks[itemID] = nil
                self.persist()
                self.pumpQueue()
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let itemID = locked({ bgTaskItem[downloadTask.taskIdentifier] }) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let item = self.item(by: itemID) else { return }
            item.downloadedBytes = totalBytesWritten
            if totalBytesExpectedToWrite > 0 { item.totalBytes = totalBytesExpectedToWrite }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let itemID = locked({ bgTaskItem[downloadTask.taskIdentifier] }) else { return }
        // 必须在回调返回前同步移走临时文件
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("fd-\(itemID.uuidString)")
        try? FileManager.default.removeItem(at: tempCopy)
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self, let item = self.item(by: itemID) else { return }
                item.state = .failed
                item.message = "保存文件失败：\(error.localizedDescription)"
                self.persist()
                self.pumpQueue()
            }
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, let item = self.item(by: itemID) else { return }
            let fm = FileManager.default
            try? fm.removeItem(at: item.finalURL)
            do {
                try fm.moveItem(at: tempCopy, to: item.finalURL)
                item.state = .finished
                if item.totalBytes == 0 {
                    item.totalBytes = item.downloadedBytes
                }
                item.downloadedBytes = item.totalBytes
                item.speed = 0
                item.message = "已保存到文件 App「极速下载」文件夹"
            } catch {
                item.state = .failed
                item.message = "保存文件失败：\(error.localizedDescription)"
            }
            self.bgTasks[itemID] = nil
            self.persist()
            self.pumpQueue()
        }
    }
}

/// 简单的 UserDefaults 包装，避免在 ObservableObject 里用 @AppStorage 的限制
@propertyWrapper
struct AppStorageValue<Value> {
    let key: String
    let defaultValue: Value
    init(key: String, default defaultValue: Value) {
        self.key = key
        self.defaultValue = defaultValue
    }
    var wrappedValue: Value {
        get { UserDefaults.standard.object(forKey: key) as? Value ?? defaultValue }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
