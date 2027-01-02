import Foundation

/// 磁力下载：libtorrent 官方引擎（CI 从 arvidn/libtorrent v2.0.11 源码编译），
/// 通过 TorrentBridge 调用。MSE 加密、uTP、DHT 路由持久化、BEP19 web seed 全支持。
enum TorrentUtil {
    /// 校验磁力 hash 格式（hex 40 或 base32 32）
    static func hashData(from string: String) -> Data? {
        let s = string.trimmingCharacters(in: .whitespaces)
        if s.count == 40, s.allSatisfy({ $0.isHexDigit }) { return Data(count: 20) }
        if s.count == 32 { return Data(count: 20) }
        return nil
    }

    /// 内置 Tracker（ngosang/trackerslist trackers_all，2026-12-25 版前 100 个）
    static let builtinTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "http://tracker.opentrackr.org:1337/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://open.tracker.cl:1337/announce",
        "http://open.tracker.cl:1337/announce",
        "http://tracker.qu.ax:6969/announce",
        "udp://tracker.qu.ax:6969/announce",
        "udp://tracker.theoks.net:6969/announce",
        "udp://tracker-udp.gbitt.info:80/announce",
        "udp://tracker.corpscorp.online:80/announce",
        "udp://tracker.bittor.pw:1337/announce",
        "udp://tracker.startwork.cv:1337/announce",
        "udp://tracker2.dler.org:80/announce",
        "udp://tracker.dler.org:6969/announce",
        "http://tracker.dler.org:6969/announce",
        "http://tracker.dler.com:6969/announce",
        "http://tracker2.dler.org:80/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker.t-rb.org:6969/announce",
        "udp://tracker.ixuexi.click:6969/announce",
        "udp://tracker.edkj.club:6969/announce",
        "https://tracker.aburaya.live:443/announce",
        "https://track3r.site:443/announce",
        "https://t1.hloli.org:443/announce",
        "http://tracker.edkj.club:6969/announce",
        "udp://tracker.tryhackx.org:6969/announce",
        "udp://tracker.peerfect.org:6969/announce",
        "udp://tracker.opentrackr.com:6969/announce",
        "udp://tracker.ilibr.org:6969/announce",
        "udp://mail.segso.net:6969/announce",
        "udp://tracker.ducks.party:1984/announce",
        "http://tracker.renfei.net:8080/announce",
        "udp://tracker.nyaa.vc:6969/announce",
        "udp://retracker01-msk-virt.corbina.net:80/announce",
        "udp://tracker.gmi.gd:6969/announce",
        "https://tracker.pmman.tech:443/announce",
        "https://ht.therarbg.to:443/announce",
        "udp://t.overflow.biz:6969/announce",
        "udp://bittorrent-tracker.e-n-c-r-y-p-t.net:1337/announce",
        "http://t.overflow.biz:6969/announce",
        "udp://evan.im:6969/announce",
        "udp://tracker.wildkat.net:6969/announce",
        "udp://tracker.skynetcloud.site:6969/announce",
        "udp://tracker.fnix.net:6969/announce",
        "udp://tracker.filemail.com:6969/announce",
        "udp://tr4ck3r.duckdns.org:6969/announce",
        "udp://seedpeer.net:6969/announce",
        "udp://open.ftorrent.com:443/announce",
        "udp://ns575949.ip-51-222-82.net:6969/announce",
        "udp://martin-gebhardt.eu:25/announce",
        "https://tracker.nekomi.cn:443/announce",
        "https://tracker.gcrenwp.top:443/announce",
        "https://tracker.7471.top:443/announce",
        "https://004430.xyz:443/announce",
        "http://tracker.mywaifu.best:6969/announce",
        "http://tracker.dhitechnical.com:6969/announce",
        "http://tracker.bittor.pw:1337/announce",
        "http://004430.xyz:80/announce",
        "udp://tracker.bluefrog.pw:2710/announce",
        "udp://admin.52ywp.com:6969/announce",
        "https://tracker.zhuqiy.com:443/announce",
        "https://open.ftorrent.com:443/announce",
        "udp://tracker.torrents.observer:80/announce",
        "udp://tracker.okade.pro:1337/announce",
        "udp://tracker.nyaa.net:6969/announce",
        "udp://tracker.evergarden.uk:1914/announce",
        "udp://tracker.cn.nyaa.net:6969/announce",
        "udp://tracker.bunk.im:6969/announce",
        "udp://tracker.23794.top:6969/announce",
        "udp://tr3.ysagin.top:2715/announce",
        "udp://t1.itrus.su:1212/announce",
        "udp://opentracker.lain.moscow:6969/announce",
        "udp://kolankoalastree.newtrackon.co.nz:1337/announce",
        "udp://edgev.duckdns.org:6969/announce",
        "udp://archive.torrentonline.cc:42069/announce",
        "https://tracker.foreverpirates.co:443/announce",
        "https://tr.nyacat.pw:443/announce",
        "http://tracker.zhuqiy.dgj055.icu:80/announce",
        "http://tracker.okade.pro:1337/announce",
        "http://tracker.23794.top:6969/announce",
        "http://tr.nyacat.pw:80/announce",
        "http://tr.highstar.shop:80/announce",
        "http://opentracker.lain.moscow:6969/announce",
        "udp://www.2600.com:6969/announce",
        "udp://whybother.torrentonline.cc:42069/announce",
        "udp://tracker.playground.ru:6969/announce",
        "udp://t2.itrus.su:1212/announce",
        "udp://ipv4announce.sktorrent.eu:6969/announce",
        "https://t.213891.xyz:443/announce",
        "http://1337.abcvg.info:80/announce",
    ]
}

/// 种子/连接数据快照（详情页显示 + 速度诊断）
struct TorrentStats {
    var peers = 0, seeds = 0, knownSeeds = -1, knownPeers = -1
    var listSeeds = 0, listPeers = 0, connectCandidates = 0
    var activePeers = 0, chokedPeers = 0, utpPeers = 0
    var encryptedPeers = 0, webSeeds = 0, connectingPeers = 0, snubbedPeers = 0
    var downRate: Double = 0, upRate: Double = 0 // 平滑后
    var availability: Double = 0
    var piecesHave = 0, piecesTotal = 0
    var uploaded: Int64 = 0
    var topPeerRate: Double = 0, topPeerShare: Double = 0
    var diagnosis = ""
}

/// 一个磁力任务：把 magnet 交给 libtorrent，轮询状态回调界面。
final class TorrentTask {
    let itemID: UUID
    let magnet: String
    private(set) var hash: String?
    private var timer: Timer?
    private var metadataSent = false
    private var finished = false
    private var pollCount = 0
    private var polling = false
    private var smoothDown: Double = 0
    private var smoothUp: Double = 0
    private var rateHistory: [Double] = [] // 最近30秒 payload 速度，算波动

    var onHash: ((_ hash: String) -> Void)?
    var onProgress: ((_ downloaded: Int64, _ total: Int64, _ stats: TorrentStats, _ message: String) -> Void)?
    var onMetadata: ((_ name: String, _ total: Int64) -> Void)?
    var onFinish: ((_ name: String) -> Void)?
    var onFail: ((_ message: String) -> Void)?

    /// 每个任务独立下载目录，完成后再移到 Documents 根目录，避免同名冲突
    var saveDir: URL {
        DownloadStore.documents.appendingPathComponent(".torrent-\(itemID.uuidString)")
    }
    private var resumePath: String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("torrent-\(itemID.uuidString).resume").path
    }
    private static var stateDir: String {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("libtorrent")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    init(itemID: UUID, magnet: String) {
        self.itemID = itemID
        self.magnet = magnet
    }

    func start() {
        TorrentBridge.shared().start(withStateDir: Self.stateDir)
        try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
        // 给磁力补齐内置 Tracker + 已有 web seed 保留，找 peer 更快
        var full = magnet
        let existing = Set(MagnetInfo.parse(magnet)?.trackers ?? [])
        for tracker in TorrentUtil.builtinTrackers.prefix(24) where !existing.contains(tracker) { // 只加前24个，92个全加announce风暴
            if let encoded = tracker.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                full += "&tr=\(encoded)"
            }
        }
        var error: NSString?
        hash = TorrentBridge.shared().addMagnet(full, savePath: saveDir.path,
                                                resumePath: resumePath, error: &error)
        if let hash { onHash?(hash) }
        guard hash != nil else {
            onFail?(error as String? ?? "磁力链接解析失败")
            return
        }
        PlayDiag.logDownload("磁力开始 hash=\(hash ?? "?")")
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.poll() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        poll()
    }

    private func poll() {
        guard !polling else { return }
        polling = true; defer { polling = false }
        guard let hash, !finished,
              let st = TorrentBridge.shared().status(forHash: hash) else { return }
        let name = st["name"] as? String ?? ""
        let total = (st["total"] as? NSNumber)?.int64Value ?? 0
        let done = (st["done"] as? NSNumber)?.int64Value ?? 0
        func intVal(_ k: String) -> Int { (st[k] as? NSNumber)?.intValue ?? 0 }
        let state = st["state"] as? String ?? ""
        let hasMetadata = (st["hasMetadata"] as? NSNumber)?.boolValue ?? false
        let isFinished = (st["finished"] as? NSNumber)?.boolValue ?? false
        if hasMetadata, !metadataSent, !name.isEmpty {
            metadataSent = true
            onMetadata?(name, total)
        }
        // 速度用 libtorrent 的 payload 速率平滑显示。旧版靠界面每0.5秒采样
        // 已下字节差，磁力进度1秒才更新一次，采样一半是0一半是双倍，显示必抖。
        let rawDown = Double(intVal("payloadDownRate"))
        let rawUp = Double(intVal("payloadUpRate"))
        smoothDown = smoothDown == 0 ? rawDown : smoothDown * 0.7 + rawDown * 0.3
        smoothUp = smoothUp == 0 ? rawUp : smoothUp * 0.7 + rawUp * 0.3
        if hasMetadata, !isFinished {
            rateHistory.append(rawDown)
            if rateHistory.count > 30 { rateHistory.removeFirst(rateHistory.count - 30) }
        }
        var stats = TorrentStats()
        stats.peers = intVal("peers"); stats.seeds = intVal("seeds")
        stats.knownSeeds = intVal("knownSeeds"); stats.knownPeers = intVal("knownPeers")
        stats.listSeeds = intVal("listSeeds"); stats.listPeers = intVal("listPeers")
        stats.connectCandidates = intVal("connectCandidates")
        stats.activePeers = intVal("activePeers"); stats.chokedPeers = intVal("chokedPeers")
        stats.utpPeers = intVal("utpPeers"); stats.encryptedPeers = intVal("encryptedPeers")
        stats.webSeeds = intVal("webSeeds"); stats.connectingPeers = intVal("connectingPeers")
        stats.snubbedPeers = intVal("snubbedPeers")
        stats.downRate = smoothDown; stats.upRate = smoothUp
        stats.availability = (st["availability"] as? NSNumber)?.doubleValue ?? 0
        stats.piecesHave = intVal("piecesHave"); stats.piecesTotal = intVal("piecesTotal")
        stats.uploaded = (st["totalUploaded"] as? NSNumber)?.int64Value ?? 0
        stats.topPeerRate = Double(intVal("topPeerRate"))
        let top5 = Double((st["top5Rate"] as? NSNumber)?.int64Value ?? 0)
        stats.topPeerShare = rawDown > 0 ? min(1, top5 / rawDown) : 0
        stats.diagnosis = diagnose(stats, rawDown: rawDown, hasMetadata: hasMetadata,
                                   progress: total > 0 ? Double(done) / Double(total) : 0)
        let message = hasMetadata
            ? "磁力下载中 · 连接 \(stats.peers) · 做种 \(stats.seeds)"
            : "\(state) · 连接 \(stats.peers)"
        pollCount += 1
        if pollCount % 30 == 0 {
            PlayDiag.logDownload("磁力进度 \(done)/\(total) peer=\(stats.peers) seed=\(stats.seeds) 传数据=\(stats.activePeers) 被阻塞=\(stats.chokedPeers) 速度=\(Int(rawDown)) 状态=\(state) 内存=\(PlayDiag.memoryText)")
        }
        onProgress?(done, total, stats, message)
        if isFinished {
            finished = true
            timer?.invalidate()
            TorrentBridge.shared().saveState()
            onFinish?(name)
        }
    }

    /// 按种子/连接数据判断速度为什么不稳定（详情页显示）
    private func diagnose(_ s: TorrentStats, rawDown: Double, hasMetadata: Bool, progress: Double) -> String {
        guard hasMetadata else { return "还在获取种子信息，连上节点后才有速度" }
        var reasons: [String] = []
        if s.seeds == 0, s.knownSeeds <= 0 {
            reasons.append("没连上做种节点，靠普通节点互传，速度容易忽高忽低")
        } else if s.seeds == 0 {
            reasons.append("已知做种 \(s.knownSeeds) 个但还没连上，正在排队连接")
        }
        if s.peers >= 20, s.activePeers <= max(2, s.peers / 10) {
            reasons.append("连接 \(s.peers) 个但真正在传数据的只有 \(s.activePeers) 个，多数节点慢或不给数据")
        }
        if s.peers >= 10, s.chokedPeers * 10 > s.peers * 7 {
            reasons.append("\(s.chokedPeers) 个节点阻塞了我们（对方上传名额满），等名额轮换时会一阵快一阵慢")
        }
        if rawDown > 0, s.topPeerShare > 0.6 {
            reasons.append("前5个节点占了 \(Int(s.topPeerShare * 100))% 速度，靠少数节点，节点一断开就掉速")
        }
        if s.availability > 0, s.availability < 1.1, progress < 0.9 {
            reasons.append(String(format: "种子可用副本只有 %.2f，稀有分片要等节点", s.availability))
        }
        if rateHistory.count >= 10 {
            let avg = rateHistory.reduce(0, +) / Double(rateHistory.count)
            if avg > 10240 {
                let variance = rateHistory.reduce(0) { $0 + ($1 - avg) * ($1 - avg) } / Double(rateHistory.count)
                let cv = variance.squareRoot() / avg
                if cv > 0.9 {
                    reasons.append("最近30秒速度波动大（平均 \(DownloadStore.formatSpeed(avg))，最低 \(DownloadStore.formatSpeed(rateHistory.min() ?? 0))，最高 \(DownloadStore.formatSpeed(rateHistory.max() ?? 0))）")
                }
            }
        }
        if s.webSeeds > 0 { reasons.append("有 \(s.webSeeds) 个直链种子在传，这部分相对稳定") }
        if reasons.isEmpty { return "节点状态正常，波动多半来自对方节点速度和网络" }
        return reasons.joined(separator: "；")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        PlayDiag.logDownload("磁力停止 hash=\(hash ?? "?")")
        if let hash { TorrentBridge.shared().pauseHash(hash) }
        TorrentBridge.shared().saveState()
    }

    func cleanupCaches(deleteFiles: Bool) {
        if let hash {
            TorrentBridge.shared().removeHash(hash, deleteFiles: deleteFiles)
        }
        try? FileManager.default.removeItem(atPath: resumePath)
        if deleteFiles { try? FileManager.default.removeItem(at: saveDir) }
    }
}
