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

    var onHash: ((_ hash: String) -> Void)?
    var onProgress: ((_ downloaded: Int64, _ total: Int64, _ peers: Int, _ message: String) -> Void)?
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
        let peers = (st["peers"] as? NSNumber)?.intValue ?? 0
        let seeds = (st["seeds"] as? NSNumber)?.intValue ?? 0
        let state = st["state"] as? String ?? ""
        let hasMetadata = (st["hasMetadata"] as? NSNumber)?.boolValue ?? false
        let isFinished = (st["finished"] as? NSNumber)?.boolValue ?? false
        if hasMetadata, !metadataSent, !name.isEmpty {
            metadataSent = true
            onMetadata?(name, total)
        }
        let message = hasMetadata
            ? "磁力下载中 · 连接 \(peers) · 做种 \(seeds)"
            : "\(state) · 连接 \(peers)"
        pollCount += 1
        if pollCount % 30 == 0 {
            PlayDiag.logDownload("磁力进度 \(done)/\(total) peer=\(peers) seed=\(seeds) 状态=\(state) 内存=\(PlayDiag.memoryText)")
        }
        onProgress?(done, total, peers, message)
        if isFinished {
            finished = true
            timer?.invalidate()
            TorrentBridge.shared().saveState()
            onFinish?(name)
        }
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
