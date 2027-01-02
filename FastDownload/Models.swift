import Foundation

enum DownloadState: String, Codable {
    case waiting, probing, downloading, paused, finished, failed, magnet
    var title: String {
        switch self {
        case .waiting: return "等待中"
        case .probing: return "连接中"
        case .downloading: return "下载中"
        case .paused: return "已暂停"
        case .finished: return "已完成"
        case .failed: return "失败"
        case .magnet: return "磁力链接"
        }
    }
}

struct Segment: Codable {
    var start: Int64
    var end: Int64 // inclusive
    var done: Int64 = 0
    var length: Int64 { end - start + 1 }
    var isComplete: Bool { done >= length }
}

struct MagnetInfo {
    var hash: String
    var name: String?
    var trackers: [String]

    static func parse(_ text: String) -> MagnetInfo? {
        guard text.lowercased().hasPrefix("magnet:?"),
              let comps = URLComponents(string: text) else { return nil }
        var hash: String?
        var name: String?
        var trackers: [String] = []
        for item in comps.queryItems ?? [] {
            switch item.name {
            case "xt":
                if let v = item.value, v.lowercased().hasPrefix("urn:btih:") {
                    hash = String(v.dropFirst("urn:btih:".count))
                }
            case "dn": name = item.value
            case "tr": if let v = item.value { trackers.append(v) }
            default: break
            }
        }
        guard let hash, !hash.isEmpty else { return nil }
        return MagnetInfo(hash: hash, name: name, trackers: trackers)
    }
}

final class DownloadItem: ObservableObject, Identifiable, Codable {
    let id: UUID
    var urlString: String
    @Published var fileName: String
    @Published var state: DownloadState
    @Published var totalBytes: Int64
    @Published var downloadedBytes: Int64
    @Published var speed: Double = 0 // bytes per second
    @Published var message: String = ""
    @Published var peerCount: Int = 0
    // 种子/连接数据（磁力任务，1.10.9）
    @Published var seedCount: Int = 0          // 已连接做种
    @Published var knownSeedCount: Int = -1    // Tracker 已知做种，-1 未知
    @Published var knownPeerCount: Int = -1    // Tracker 已知下载者
    @Published var activePeerCount: Int = 0    // 正在传数据的连接
    @Published var chokedPeerCount: Int = 0    // 被对方阻塞的连接
    @Published var utpPeerCount: Int = 0
    @Published var encryptedPeerCount: Int = 0
    @Published var webSeedCount: Int = 0
    @Published var uploadSpeed: Double = 0
    @Published var availability: Double = 0    // 可用副本数
    @Published var piecesHave: Int = 0
    @Published var piecesTotal: Int = 0
    @Published var uploadedBytes: Int64 = 0
    @Published var topPeerSpeed: Double = 0
    @Published var topPeerShare: Double = 0    // 前5节点占总速度比例
    @Published var speedDiagnosis: String = ""
    var segments: [Segment] = []
    var supportsRange: Bool = false
    var resumeData: Data?
    var userAgent: String?
    var torrentHash: String?
    var createdAt: Date

    init(urlString: String, fileName: String, state: DownloadState = .waiting) {
        self.id = UUID()
        self.urlString = urlString
        self.fileName = fileName
        self.state = state
        self.totalBytes = 0
        self.downloadedBytes = 0
        self.createdAt = Date()
    }

    var progress: Double {
        guard totalBytes > 0 else { return state == .finished ? 1 : 0 }
        let p = Double(downloadedBytes) / Double(totalBytes)
        return p.isFinite ? min(max(p, 0), 1) : 0
    }

    var etaText: String {
        guard state == .downloading, speed > 0, totalBytes > downloadedBytes else { return "" }
        let raw = Double(totalBytes - downloadedBytes) / speed
        guard raw.isFinite, raw >= 0 else { return "" }
        let seconds = Int(min(raw, 86400 * 30)) // 速度极低时不溢出陷阱
        if seconds < 60 { return "剩余 \(seconds) 秒" }
        if seconds < 3600 { return "剩余 \(seconds / 60) 分 \(seconds % 60) 秒" }
        return "剩余 \(seconds / 3600) 小时 \((seconds % 3600) / 60) 分"
    }

    var partURL: URL { DownloadStore.documents.appendingPathComponent(fileName + ".part") }
    var finalURL: URL { DownloadStore.documents.appendingPathComponent(fileName) }

    enum CodingKeys: String, CodingKey {
        case id, urlString, fileName, state, totalBytes, downloadedBytes, message
        case segments, supportsRange, resumeData, createdAt, userAgent, torrentHash
    }

    required init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        urlString = try c.decode(String.self, forKey: .urlString)
        fileName = try c.decode(String.self, forKey: .fileName)
        state = try c.decode(DownloadState.self, forKey: .state)
        totalBytes = try c.decode(Int64.self, forKey: .totalBytes)
        downloadedBytes = try c.decode(Int64.self, forKey: .downloadedBytes)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        segments = try c.decodeIfPresent([Segment].self, forKey: .segments) ?? []
        supportsRange = try c.decodeIfPresent(Bool.self, forKey: .supportsRange) ?? false
        resumeData = try c.decodeIfPresent(Data.self, forKey: .resumeData)
        userAgent = try c.decodeIfPresent(String.self, forKey: .userAgent)
        torrentHash = try c.decodeIfPresent(String.self, forKey: .torrentHash)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        if state == .downloading || state == .probing { state = .paused }
        if state == .waiting { state = .paused }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(urlString, forKey: .urlString)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(state, forKey: .state)
        try c.encode(totalBytes, forKey: .totalBytes)
        try c.encode(downloadedBytes, forKey: .downloadedBytes)
        try c.encode(message, forKey: .message)
        try c.encode(segments, forKey: .segments)
        try c.encode(supportsRange, forKey: .supportsRange)
        try c.encodeIfPresent(resumeData, forKey: .resumeData)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(torrentHash, forKey: .torrentHash)
        try c.encodeIfPresent(userAgent, forKey: .userAgent)
    }
}

enum DownloadStore {
    static var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    static var metadataURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("downloads.json")
    }

    static func load() -> [DownloadItem] {
        guard let data = try? Data(contentsOf: metadataURL),
              let items = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return [] }
        return items
    }

    static func save(_ items: [DownloadItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: metadataURL, options: .atomic)
    }

    static func sanitize(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = name.components(separatedBy: bad).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "download.bin" : cleaned
    }

    static func uniqueName(_ name: String, taken: Set<String>) -> String {
        let base = sanitize(name)
        if !taken.contains(base),
           !FileManager.default.fileExists(atPath: documents.appendingPathComponent(base).path) {
            return base
        }
        let ns = base as NSString
        let ext = ns.pathExtension
        let stem = ext.isEmpty ? base : ns.deletingPathExtension
        var i = 1
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(i))" : "\(stem) (\(i)).\(ext)"
            if !taken.contains(candidate),
               !FileManager.default.fileExists(atPath: documents.appendingPathComponent(candidate).path) {
                return candidate
            }
            i += 1
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func formatSpeed(_ speed: Double) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(speed.isFinite ? max(0, min(speed, 1e12)) : 0), countStyle: .file) + "/s"
    }
}
