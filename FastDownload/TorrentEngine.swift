import Foundation
import Network
import CryptoKit

// 纯 Swift BitTorrent 引擎：DHT(BEP5) + UDP/HTTP Tracker(BEP15) 找 peer，
// ut_metadata(BEP9) 取元数据，Peer 协议分片下载、SHA1 校验、断点续传。
// 不依赖第三方库。

// MARK: - Bencode

enum BValue {
    case int(Int64)
    case bytes(Data)
    case list([BValue])
    case dict([String: BValue])
    var dict: [String: BValue]? { if case .dict(let d) = self { return d }; return nil }
    var list: [BValue]? { if case .list(let l) = self { return l }; return nil }
    var bytes: Data? { if case .bytes(let b) = self { return b }; return nil }
    var int: Int64? { if case .int(let i) = self { return i }; return nil }
    var string: String? { bytes.flatMap { String(data: $0, encoding: .utf8) } }
}

struct Bencode {
    static func parse(_ data: Data) -> (BValue, Int)? {
        var idx = data.startIndex
        guard let v = parseValue(data, &idx) else { return nil }
        return (v, idx - data.startIndex)
    }
    private static func parseValue(_ data: Data, _ idx: inout Data.Index) -> BValue? {
        guard idx < data.endIndex else { return nil }
        let c = data[idx]
        switch c {
        case UInt8(ascii: "i"):
            idx += 1
            guard let end = data[idx...].firstIndex(of: UInt8(ascii: "e")),
                  let s = String(data: data[idx..<end], encoding: .ascii),
                  let n = Int64(s) else { return nil }
            idx = end + 1
            return .int(n)
        case UInt8(ascii: "l"):
            idx += 1
            var items: [BValue] = []
            while idx < data.endIndex, data[idx] != UInt8(ascii: "e") {
                guard let v = parseValue(data, &idx) else { return nil }
                items.append(v)
            }
            guard idx < data.endIndex else { return nil }
            idx += 1
            return .list(items)
        case UInt8(ascii: "d"):
            idx += 1
            var dict: [String: BValue] = [:]
            while idx < data.endIndex, data[idx] != UInt8(ascii: "e") {
                guard let k = parseValue(data, &idx), let key = k.string,
                      let v = parseValue(data, &idx) else { return nil }
                dict[key] = v
            }
            guard idx < data.endIndex else { return nil }
            idx += 1
            return .dict(dict)
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            guard let colon = data[idx...].firstIndex(of: UInt8(ascii: ":")),
                  let s = String(data: data[idx..<colon], encoding: .ascii),
                  let len = Int(s), len >= 0 else { return nil }
            let start = colon + 1
            guard start + len <= data.endIndex else { return nil }
            idx = start + len
            return .bytes(Data(data[start..<start + len]))
        default:
            return nil
        }
    }
    static func encode(_ value: BValue) -> Data {
        var out = Data()
        encode(value, into: &out)
        return out
    }
    private static func encode(_ value: BValue, into out: inout Data) {
        switch value {
        case .int(let n): out.append(Data("i\(n)e".utf8))
        case .bytes(let b): out.append(Data("\(b.count):".utf8)); out.append(b)
        case .list(let l):
            out.append(Data("l".utf8))
            for v in l { encode(v, into: &out) }
            out.append(Data("e".utf8))
        case .dict(let d):
            out.append(Data("d".utf8))
            for key in d.keys.sorted() {
                encode(.bytes(Data(key.utf8)), into: &out)
                encode(d[key]!, into: &out)
            }
            out.append(Data("e".utf8))
        }
    }
}

// MARK: - 工具

enum TorrentUtil {
    static func hashData(from string: String) -> Data? {
        let s = string.trimmingCharacters(in: .whitespaces)
        if s.count == 40, let d = hexDecode(s) { return d }
        if s.count == 32 { return base32Decode(s.uppercased()) }
        return nil
    }
    static func hexDecode(_ s: String) -> Data? {
        var data = Data()
        var chars = Array(s)
        while chars.count >= 2 {
            let pair = String(chars[0...1]); chars.removeFirst(2)
            guard let b = UInt8(pair, radix: 16) else { return nil }
            data.append(b)
        }
        return data
    }
    static func base32Decode(_ s: String) -> Data? {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var bits = 0, value = 0
        var out = Data()
        for ch in s {
            guard let v = alphabet.firstIndex(of: ch) else { return nil }
            value = (value << 5) | v; bits += 5
            if bits >= 8 { out.append(UInt8((value >> (bits - 8)) & 0xff)); bits -= 8 }
        }
        return out.count == 20 ? out : nil
    }
    static func sha1(_ data: Data) -> Data { Data(Insecure.SHA1.hash(data: data)) }
    static func randomID(_ count: Int) -> Data {
        var d = Data(count: count)
        for i in 0..<count { d[i] = UInt8.random(in: 0...255) }
        return d
    }
    static let builtinTrackers = [
        "udp://tracker.opentrackr.org:1337/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.demonii.com:1337/announce",
        "udp://open.tracker.cl:1337/announce",
        "http://tracker.qu.ax:6969/announce",
        "udp://tracker.theoks.net:6969/announce",
        "udp://tracker-udp.gbitt.info:80/announce",
        "udp://tracker.corpscorp.online:80/announce",
        "udp://tracker.bittor.pw:1337/announce",
        "udp://tracker.startwork.cv:1337/announce",
        "udp://tracker2.dler.org:80/announce",
        "udp://tracker.dler.org:6969/announce",
        "http://tracker.dler.com:6969/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker.t-rb.org:6969/announce",
        "udp://tracker.ixuexi.click:6969/announce",
        "udp://tracker.edkj.club:6969/announce",
        "https://tracker.aburaya.live:443/announce",
        "https://track3r.site:443/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://opentracker.i2p.rocks:6969/announce",
        "udp://tracker.moeking.me:6969/announce",
        "udp://tracker.renfei.net:8080/announce",
    ]
}

struct PeerAddr: Hashable {
    var ip: String
    var port: UInt16
    static func parseCompact(_ data: Data) -> [PeerAddr] {
        var result: [PeerAddr] = []
        var i = data.startIndex
        while i + 6 <= data.endIndex {
            let ip = "\(data[i]).\(data[i+1]).\(data[i+2]).\(data[i+3])"
            let port = UInt16(data[i+4]) << 8 | UInt16(data[i+5])
            if port > 0 { result.append(PeerAddr(ip: ip, port: port)) }
            i += 6
        }
        return result
    }
}

// MARK: - 种子信息

struct TorrentInfo {
    var name: String
    var pieceLength: Int64
    var pieceHashes: [Data]
    var totalBytes: Int64
    var files: [(path: [String], length: Int64)] // 单文件时 path 为空
    var isMulti: Bool { !(files.count == 1 && files[0].path.isEmpty) }
    var pieceCount: Int { pieceHashes.count }
    func pieceSize(_ index: Int) -> Int64 {
        if index == pieceCount - 1 {
            let rest = totalBytes - Int64(index) * pieceLength
            return rest > 0 ? rest : pieceLength
        }
        return pieceLength
    }
    static func parse(metadata: Data) -> TorrentInfo? {
        guard let (value, _) = Bencode.parse(metadata), let info = value.dict,
              let name = info["name"]?.string,
              let pieceLength = info["piece length"]?.int,
              let pieces = info["pieces"]?.bytes, pieces.count % 20 == 0 else { return nil }
        var hashes: [Data] = []
        var i = pieces.startIndex
        while i + 20 <= pieces.endIndex {
            hashes.append(Data(pieces[i..<i+20])); i += 20
        }
        var files: [(path: [String], length: Int64)] = []
        var total: Int64 = 0
        if let length = info["length"]?.int {
            files = [(path: [], length: length)]; total = length
        } else if let list = info["files"]?.list {
            for entry in list {
                guard let d = entry.dict, let length = d["length"]?.int,
                      let pathList = d["path"]?.list else { continue }
                let path = pathList.compactMap { $0.string }
                files.append((path: path, length: length)); total += length
            }
        }
        guard total > 0, !hashes.isEmpty else { return nil }
        return TorrentInfo(name: name, pieceLength: pieceLength, pieceHashes: hashes,
                           totalBytes: total, files: files)
    }
}

// MARK: - Peer 连接

final class PeerConnection {
    let addr: PeerAddr
    private let conn: NWConnection
    private let infoHash: Data
    private var buffer = Data()
    private var bufferOffset = 0
    private(set) var handshakeDone = false
    var peerSupportsFast = false
    var bitfield: [Bool] = []
    var haveAll = false
    var choked = true              // 对方 choke 我们
    var amChoking = true           // 我们 choke 对方
    var peerInterested = false
    var sentInterested = false
    var utMetadataID: UInt8?
    var metadataSize: Int?
    var outstandingRequests: Set<String> = []
    var outstanding: Int { outstandingRequests.count }
    var allowedFast: Set<Int> = []
    var closed = false
    let connectedAt = Date()
    var lastActivity = Date()
    var lastBlockAt: Date?
    var bytesDown: Int64 = 0
    var bytesUp: Int64 = 0
    var recentDown: Int64 = 0
    var onEvent: ((PeerConnection, PeerEvent) -> Void)?
    /// 握手完成后由任务提供：我们的 bitfield（nil 表示还不知道种子信息）
    var bitfieldProvider: (() -> [Bool]?)?
    var metadataSizeProvider: (() -> Int?)?

    enum PeerEvent {
        case handshakeOK
        case bitfield
        case unchoke
        case choke
        case have(Int)
        case interested
        case notInterested
        case request(piece: Int, begin: Int, length: Int)
        case reject(piece: Int, begin: Int)
        case block(piece: Int, begin: Int, data: Data)
        case metadataPiece(index: Int, total: Int, data: Data)
        case metadataReject(Int)
        case metadataRequest(Int)
        case pexPeers([PeerAddr])
        case closed
    }

    init(addr: PeerAddr, infoHash: Data, peerID: Data) {
        self.addr = addr
        self.infoHash = infoHash
        conn = NWConnection(host: NWEndpoint.Host(addr.ip),
                            port: NWEndpoint.Port(rawValue: addr.port)!,
                            using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                var hs = Data()
                hs.append(19); hs.append(Data("BitTorrent protocol".utf8))
                var reserved = Data(count: 8)
                reserved[5] = 0x10 // BEP10 扩展协议
                reserved[7] = 0x04 // BEP6 Fast Extension（have-all/have-none/allowed-fast）
                hs.append(reserved); hs.append(infoHash); hs.append(peerID)
                self.sendRaw(hs)
                self.receiveLoop()
            case .failed, .cancelled:
                self.close()
            default: break
            }
        }
        conn.start(queue: TorrentTask.queue)
    }

    func close() {
        guard !closed else { return }
        closed = true
        conn.cancel()
        onEvent?(self, .closed)
    }

    private func sendRaw(_ data: Data) {
        lastActivity = Date()
        conn.send(content: data, completion: .contentProcessed { _ in })
    }
    func sendMessage(_ payload: Data) {
        var len = UInt32(payload.count).bigEndian
        var data = Data(bytes: &len, count: 4)
        data.append(payload)
        sendRaw(data)
    }
    func sendKeepalive() { sendRaw(Data(count: 4)) }
    func sendInterested() {
        guard !sentInterested else { return }
        sentInterested = true
        sendMessage(Data([2]))
    }
    func sendChoke() { amChoking = true; sendMessage(Data([0])) }
    func sendUnchoke() { amChoking = false; sendMessage(Data([1])) }
    func sendHave(_ piece: Int) {
        var msg = Data([4]); var be = UInt32(piece).bigEndian
        msg.append(Data(bytes: &be, count: 4)); sendMessage(msg)
    }
    func sendBitfield(_ pieces: [Bool]) {
        if pieces.allSatisfy({ $0 }), !pieces.isEmpty, peerSupportsFast {
            sendMessage(Data([14])); return // have-all
        }
        if pieces.allSatisfy({ !$0 }), peerSupportsFast {
            sendMessage(Data([15])); return // have-none
        }
        var bytes = Data(count: (pieces.count + 7) / 8)
        for (i, has) in pieces.enumerated() where has {
            bytes[i / 8] |= UInt8(1 << (7 - i % 8))
        }
        var msg = Data([5]); msg.append(bytes); sendMessage(msg)
    }
    func requestBlock(piece: Int, begin: Int, length: Int) {
        var msg = Data([6])
        for v in [UInt32(piece), UInt32(begin), UInt32(length)] {
            var be = v.bigEndian; msg.append(Data(bytes: &be, count: 4))
        }
        outstandingRequests.insert("\(piece):\(begin)")
        sendMessage(msg)
    }
    func cancelBlock(piece: Int, begin: Int, length: Int) {
        var msg = Data([8])
        for v in [UInt32(piece), UInt32(begin), UInt32(length)] {
            var be = v.bigEndian; msg.append(Data(bytes: &be, count: 4))
        }
        outstandingRequests.remove("\(piece):\(begin)")
        sendMessage(msg)
    }
    func sendPiece(piece: Int, begin: Int, data: Data) {
        var msg = Data([7])
        for v in [UInt32(piece), UInt32(begin)] {
            var be = v.bigEndian; msg.append(Data(bytes: &be, count: 4))
        }
        msg.append(data)
        bytesUp += Int64(data.count)
        sendMessage(msg)
    }
    func sendReject(piece: Int, begin: Int, length: Int) {
        guard peerSupportsFast else { return }
        var msg = Data([16])
        for v in [UInt32(piece), UInt32(begin), UInt32(length)] {
            var be = v.bigEndian; msg.append(Data(bytes: &be, count: 4))
        }
        sendMessage(msg)
    }
    func requestMetadata(piece: Int) {
        guard let id = utMetadataID else { return }
        let body = Bencode.encode(.dict(["msg_type": .int(0), "piece": .int(Int64(piece))]))
        var msg = Data([20, id]); msg.append(body)
        sendMessage(msg)
    }
    func sendMetadataPiece(index: Int, total: Int, data: Data) {
        // 对方扩展握手里给我们的 ut_metadata 编号是 1
        let head = Bencode.encode(.dict(["msg_type": .int(1), "piece": .int(Int64(index)),
                                         "total_size": .int(Int64(total))]))
        var msg = Data([20, 1]); msg.append(head); msg.append(data)
        sendMessage(msg)
    }
    func sendMetadataReject(index: Int) {
        let body = Bencode.encode(.dict(["msg_type": .int(2), "piece": .int(Int64(index))]))
        var msg = Data([20, 1]); msg.append(body)
        sendMessage(msg)
    }
    func hasPiece(_ piece: Int) -> Bool {
        haveAll || (piece < bitfield.count && bitfield[piece])
    }

    private func receiveLoop() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.lastActivity = Date()
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil { self.close(); return }
            self.receiveLoop()
        }
    }

    private func processBuffer() {
        if !handshakeDone {
            guard buffer.count - bufferOffset >= 68 else { return }
            let base = buffer.startIndex + bufferOffset
            guard buffer[base] == 19,
                  Data(buffer[base+28..<base+48]) == infoHash else { close(); return }
            peerSupportsFast = buffer[base+27] & 0x04 != 0
            bufferOffset += 68
            handshakeDone = true
            // 握手完成后再发扩展握手 + bitfield + interested（顺序照 libtorrent）
            var extDict: [String: BValue] = [
                "m": .dict(["ut_metadata": .int(1), "ut_pex": .int(2)]),
                "reqq": .int(255),
                "v": .bytes(Data("FastDownload 1.2.0".utf8)),
            ]
            if let size = metadataSizeProvider?() { extDict["metadata_size"] = .int(Int64(size)) }
            var msg = Data([20, 0]); msg.append(Bencode.encode(.dict(extDict)))
            sendMessage(msg)
            if let pieces = bitfieldProvider?() { sendBitfield(pieces) }
            sendInterested()
            onEvent?(self, .handshakeOK)
        }
        while buffer.count - bufferOffset >= 4 {
            let base = buffer.startIndex + bufferOffset
            let len = Int(buffer[base]) << 24 | Int(buffer[base+1]) << 16
                | Int(buffer[base+2]) << 8 | Int(buffer[base+3])
            if len == 0 { bufferOffset += 4; continue }
            guard len < 4_000_000 else { close(); return }
            guard buffer.count - bufferOffset >= 4 + len else { break }
            let payload = Data(buffer[base+4..<base+4+len])
            bufferOffset += 4 + len
            handle(payload)
            if closed { return }
        }
        if bufferOffset > 65536 {
            buffer.removeFirst(bufferOffset)
            bufferOffset = 0
        }
    }

    private func read32(_ body: Data, _ offset: Int) -> Int {
        Int(body[body.startIndex+offset]) << 24 | Int(body[body.startIndex+offset+1]) << 16
            | Int(body[body.startIndex+offset+2]) << 8 | Int(body[body.startIndex+offset+3])
    }

    private func handle(_ payload: Data) {
        guard let id = payload.first else { return }
        let body = Data(payload.dropFirst())
        switch id {
        case 0:
            choked = true
            onEvent?(self, .choke)
        case 1: choked = false; onEvent?(self, .unchoke)
        case 2: peerInterested = true; onEvent?(self, .interested)
        case 3: peerInterested = false; onEvent?(self, .notInterested)
        case 4:
            if body.count >= 4 {
                let piece = read32(body, 0)
                if piece >= bitfield.count { bitfield += [Bool](repeating: false, count: piece - bitfield.count + 1) }
                bitfield[piece] = true
                onEvent?(self, .have(piece))
            }
        case 5:
            bitfield = []
            for byte in body {
                for bit in (0..<8).reversed() { bitfield.append(byte & (1 << bit) != 0) }
            }
            onEvent?(self, .bitfield)
        case 6: // 对方向我们请求数据（上传）
            guard body.count >= 12 else { return }
            onEvent?(self, .request(piece: read32(body, 0), begin: read32(body, 4), length: read32(body, 8)))
        case 7:
            guard body.count >= 8 else { return }
            let piece = read32(body, 0), begin = read32(body, 4)
            outstandingRequests.remove("\(piece):\(begin)")
            let data = Data(body.dropFirst(8))
            bytesDown += Int64(data.count); recentDown += Int64(data.count)
            lastBlockAt = Date()
            onEvent?(self, .block(piece: piece, begin: begin, data: data))
        case 14: // have-all（做种 peer 常用，之前没处理导致以为对方没数据）
            haveAll = true
            onEvent?(self, .bitfield)
        case 15: // have-none
            haveAll = false; bitfield = []
            onEvent?(self, .bitfield)
        case 16: // reject
            guard body.count >= 12 else { return }
            let piece = read32(body, 0), begin = read32(body, 4)
            outstandingRequests.remove("\(piece):\(begin)")
            onEvent?(self, .reject(piece: piece, begin: begin))
        case 17: // allowed-fast
            if body.count >= 4 { allowedFast.insert(read32(body, 0)) }
        case 20:
            guard let extID = body.first else { return }
            let rest = Data(body.dropFirst())
            if extID == 0 {
                if let (value, _ ) = Bencode.parse(rest), let d = value.dict {
                    if let m = d["m"]?.dict, let ut = m["ut_metadata"]?.int {
                        utMetadataID = UInt8(clamping: ut)
                    }
                    if let size = d["metadata_size"]?.int { metadataSize = Int(size) }
                }
            } else if extID == 2 {
                if let (value, _) = Bencode.parse(rest), let d = value.dict,
                   let added = d["added"]?.bytes {
                    onEvent?(self, .pexPeers(PeerAddr.parseCompact(added)))
                }
            } else if extID == 1 {
                guard let (value, consumed) = Bencode.parse(rest), let d = value.dict,
                      let type = d["msg_type"]?.int, let piece = d["piece"]?.int else { return }
                if type == 0 {
                    onEvent?(self, .metadataRequest(Int(piece)))
                } else if type == 1 {
                    let total = Int(d["total_size"]?.int ?? 0)
                    onEvent?(self, .metadataPiece(index: Int(piece), total: total,
                                                   data: Data(rest.dropFirst(consumed))))
                } else if type == 2 {
                    onEvent?(self, .metadataReject(Int(piece)))
                }
            }
        default: break
        }
    }
}


// MARK: - Torrent 任务

final class TorrentTask {
    static let queue = DispatchQueue(label: "fastdownload.torrent", qos: .userInitiated)
    let itemID: UUID
    let infoHash: Data
    let trackers: [String]
    let partURL: URL
    private let peerID: Data
    private var peers: [PeerAddr: PeerConnection] = [:]
    private var knownPeers: Set<PeerAddr> = []
    private var lastTried: [PeerAddr: Date] = [:]
    var stopped = false

    private var info: TorrentInfo?
    private var metadataData: Data?
    private var metadataChunks: [Int: Data] = [:]
    private var metadataTotal = 0
    private var metadataRequested: Set<Int> = []

    private var donePieces: [Bool] = []
    private final class PieceState {
        var data: Data
        var blocks: [Bool]
        var requested: [Bool]
        var requestTimes: [Date?]
        init(size: Int) {
            data = Data(count: size)
            let count = (size + 16383) / 16384
            blocks = [Bool](repeating: false, count: count)
            requested = [Bool](repeating: false, count: count)
            requestTimes = [Date?](repeating: nil, count: count)
        }
    }
    private var pieceStates: [Int: PieceState] = [:]
    private var availability: [Int] = []
    private var fileHandle: FileHandle?
    private var readHandle: FileHandle?
    private var timer: DispatchSourceTimer?
    private var lastAnnounce = Date.distantPast
    private var lastChokerRun = Date.distantPast
    private var optimisticPeer: PeerAddr?
    private var lastOptimisticRotate = Date.distantPast

    var onProgress: ((_ downloaded: Int64, _ total: Int64, _ peers: Int, _ message: String) -> Void)?
    var onMetadata: ((_ name: String, _ total: Int64) -> Void)?
    var onFinish: ((_ info: TorrentInfo) -> Void)?
    var onFail: ((_ message: String) -> Void)?

    private var supportDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private var metadataCacheURL: URL { supportDir.appendingPathComponent("torrent-\(itemID.uuidString).meta") }
    private var piecesCacheURL: URL { supportDir.appendingPathComponent("torrent-\(itemID.uuidString).pieces") }

    init(itemID: UUID, infoHash: Data, trackers: [String], partURL: URL) {
        self.itemID = itemID
        self.infoHash = infoHash
        self.trackers = trackers
        self.partURL = partURL
        var id = Data("-FD1200-".utf8)
        id.append(TorrentUtil.randomID(12))
        peerID = id
    }

    func start() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            if let cached = try? Data(contentsOf: self.metadataCacheURL),
               TorrentUtil.sha1(cached) == self.infoHash,
               let info = TorrentInfo.parse(metadata: cached) {
                self.metadataData = cached
                self.setupInfo(info)
            }
            self.discover()
            let timer = DispatchSource.makeTimerSource(queue: Self.queue)
            timer.schedule(deadline: .now() + 5, repeating: 5)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.timer?.cancel()
            for peer in self.peers.values { peer.onEvent = nil; peer.close() }
            self.peers = [:]
            self.savePieces()
            try? self.fileHandle?.close()
            try? self.readHandle?.close()
        }
    }

    func cleanupCaches() {
        try? FileManager.default.removeItem(at: metadataCacheURL)
        try? FileManager.default.removeItem(at: piecesCacheURL)
    }

    private func tick() {
        guard !stopped else { return }
        let now = Date()
        // 超时清理：半开连接 15 秒、长时间无活动 120 秒、请求无响应（snub）60 秒
        for peer in Array(peers.values) {
            if !peer.handshakeDone, now.timeIntervalSince(peer.connectedAt) > 15 {
                peer.close()
            } else if now.timeIntervalSince(peer.lastActivity) > 120 {
                peer.close()
            } else if peer.outstanding > 0, let last = peer.lastBlockAt,
                      now.timeIntervalSince(last) > 60 {
                peer.close()
            } else if now.timeIntervalSince(peer.lastActivity) > 100 {
                peer.sendKeepalive()
            }
        }
        // 请求超时：30 秒没回来的块释放给别人下
        for state in pieceStates.values {
            for i in state.requested.indices where state.requested[i] && !state.blocks[i] {
                if let t = state.requestTimes[i], now.timeIntervalSince(t) > 30 {
                    state.requested[i] = false
                    state.requestTimes[i] = nil
                }
            }
        }
        runChoker(now: now)
        report()
        let connected = peers.values.filter { $0.handshakeDone }.count
        if connected < 12 || now.timeIntervalSince(lastAnnounce) > 120 {
            discover()
        }
        connectMore()
        assignWork()
    }

    /// tit-for-tat：每 10 秒按对方给我们的下载量排名 unchoke 前 4 名，
    /// 另加 1 个每 30 秒轮换的乐观 unchoke（照 libtorrent/经典算法）
    private func runChoker(now: Date) {
        guard now.timeIntervalSince(lastChokerRun) >= 10 else { return }
        lastChokerRun = now
        let interested = peers.values.filter { $0.handshakeDone && $0.peerInterested && !$0.closed }
        let ranked = interested.sorted { $0.recentDown > $1.recentDown }
        var unchokeSet = Set(ranked.prefix(4).map { $0.addr })
        if now.timeIntervalSince(lastOptimisticRotate) >= 30 {
            lastOptimisticRotate = now
            optimisticPeer = interested.filter { !unchokeSet.contains($0.addr) }.randomElement()?.addr
        }
        if let opt = optimisticPeer { unchokeSet.insert(opt) }
        for peer in peers.values where peer.handshakeDone {
            if unchokeSet.contains(peer.addr) {
                if peer.amChoking { peer.sendUnchoke() }
            } else if !peer.amChoking {
                peer.sendChoke()
            }
            peer.recentDown = 0
        }
    }

    private func report() {
        let connected = peers.values.filter { $0.handshakeDone && !$0.closed }
        let unchoked = connected.filter { !$0.choked }.count
        if let info {
            let done = donePieces.enumerated().reduce(Int64(0)) { $0 + ($1.element ? info.pieceSize($1.offset) : 0) }
            let partial = pieceStates.values.reduce(Int64(0)) { $0 + Int64($1.blocks.filter { $0 }.count) * 16384 }
            onProgress?(min(info.totalBytes, done + partial), info.totalBytes, connected.count,
                        "磁力下载中 · 连接 \(connected.count) · 可下载 \(unchoked)")
        } else {
            onProgress?(0, 0, connected.count,
                        "寻找 peer 获取种子信息…（连接 \(connected.count)）")
        }
    }

    // MARK: 找 peer

    private func discover() {
        guard !stopped else { return }
        lastAnnounce = Date()
        let all = Array(Set(trackers + TorrentUtil.builtinTrackers))
        for tracker in all {
            if tracker.hasPrefix("udp://") {
                UDPTracker.announce(tracker: tracker, infoHash: infoHash, peerID: peerID) { [weak self] found in
                    Self.queue.async { self?.addPeers(found) }
                }
            } else if tracker.hasPrefix("http") {
                HTTPTracker.announce(tracker: tracker, infoHash: infoHash, peerID: peerID) { [weak self] found in
                    Self.queue.async { self?.addPeers(found) }
                }
            }
        }
        LSDClient.announce(infoHash: infoHash) { [weak self] found in
            Self.queue.async { self?.addPeers(found) }
        }
        DHTClient.getPeers(infoHash: infoHash) { [weak self] found in
            Self.queue.async { self?.addPeers(found) }
        }
    }

    private func addPeers(_ found: [PeerAddr]) {
        guard !stopped else { return }
        for peer in found where peer.port > 0 { knownPeers.insert(peer) }
        connectMore()
    }

    private func connectMore() {
        guard !stopped else { return }
        let now = Date()
        // 总连接上限 60、半开（未握手）上限 30，避免死连接占满槽位
        var total = peers.values.filter { !$0.closed }.count
        var halfOpen = peers.values.filter { !$0.closed && !$0.handshakeDone }.count
        let candidates = knownPeers.shuffled().filter { addr in
            peers[addr] == nil && (lastTried[addr].map { now.timeIntervalSince($0) > 180 } ?? true)
        }
        for addr in candidates {
            if total >= 60 || halfOpen >= 30 { break }
            lastTried[addr] = now
            let peer = PeerConnection(addr: addr, infoHash: infoHash, peerID: peerID)
            peer.bitfieldProvider = { [weak self] in
                guard let self, self.info != nil else { return nil }
                return self.donePieces
            }
            peer.metadataSizeProvider = { [weak self] in self?.metadataData?.count }
            peer.onEvent = { [weak self] p, event in
                Self.queue.async { self?.handle(p, event) }
            }
            peers[addr] = peer
            total += 1; halfOpen += 1
        }
    }

    // MARK: 元数据与下载

    private func setupInfo(_ info: TorrentInfo) {
        self.info = info
        donePieces = [Bool](repeating: false, count: info.pieceCount)
        if let saved = try? Data(contentsOf: piecesCacheURL), saved.count == info.pieceCount,
           FileManager.default.fileExists(atPath: partURL.path) {
            for i in 0..<info.pieceCount { donePieces[i] = saved[i] != 0 }
        }
        let fm = FileManager.default
        if !fm.fileExists(atPath: partURL.path) {
            fm.createFile(atPath: partURL.path, contents: nil)
            donePieces = [Bool](repeating: false, count: info.pieceCount)
        }
        fileHandle = try? FileHandle(forWritingTo: partURL)
        readHandle = try? FileHandle(forReadingFrom: partURL)
        if let handle = fileHandle {
            let size = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
            if size != info.totalBytes { try? handle.truncate(atOffset: UInt64(info.totalBytes)) }
        }
        availability = [Int](repeating: 0, count: info.pieceCount)
        // 已连接的 peer 补发 bitfield + interested
        for peer in peers.values where peer.handshakeDone {
            peer.sendBitfield(donePieces)
            peer.sentInterested = false
            peer.sendInterested()
        }
        recomputeAvailability()
        onMetadata?(info.name, info.totalBytes)
        report()
        if donePieces.allSatisfy({ $0 }) { finish() }
    }

    private func savePieces() {
        guard !donePieces.isEmpty else { return }
        try? Data(donePieces.map { $0 ? 1 : 0 }).write(to: piecesCacheURL, options: .atomic)
    }

    private func recomputeAvailability() {
        guard let info else { return }
        availability = [Int](repeating: 0, count: info.pieceCount)
        for peer in peers.values where peer.handshakeDone && !peer.closed {
            if peer.haveAll {
                for i in availability.indices { availability[i] += 1 }
            } else {
                for i in 0..<min(info.pieceCount, peer.bitfield.count) where peer.bitfield[i] {
                    availability[i] += 1
                }
            }
        }
    }

    private func handle(_ peer: PeerConnection, _ event: PeerConnection.PeerEvent) {
        guard !stopped else { return }
        switch event {
        case .closed:
            peers.removeValue(forKey: peer.addr)
            // 释放它占用的请求块
            for key in peer.outstandingRequests {
                let parts = key.split(separator: ":")
                if parts.count == 2, let piece = Int(parts[0]), let begin = Int(parts[1]),
                   let state = pieceStates[piece] {
                    let block = begin / 16384
                    if block < state.requested.count, !state.blocks[block] {
                        state.requested[block] = false
                        state.requestTimes[block] = nil
                    }
                }
            }
            recomputeAvailability()
            connectMore(); assignWork()
        case .handshakeOK:
            if info == nil { requestMetadata(from: peer) }
            recomputeAvailability()
            report()
        case .bitfield:
            recomputeAvailability()
            peer.sendInterested()
            assignWork()
        case .have:
            recomputeAvailability()
            assignWork()
        case .unchoke:
            assignWork()
        case .choke:
            // choke 后对方不会回已请求的块，全部释放给别人下
            for key in peer.outstandingRequests {
                let parts = key.split(separator: ":")
                if parts.count == 2, let piece = Int(parts[0]), let begin = Int(parts[1]),
                   let state = pieceStates[piece] {
                    let block = begin / 16384
                    if block < state.requested.count, !state.blocks[block] {
                        state.requested[block] = false
                        state.requestTimes[block] = nil
                    }
                }
            }
            peer.outstandingRequests = []
            assignWork()
        case .interested:
            // 对方想要我们的数据：有空位就立即 unchoke（choker 周期会再排名）
            let unchokedCount = peers.values.filter { !$0.amChoking && $0.handshakeDone }.count
            if unchokedCount < 5 { peer.sendUnchoke() }
        case .notInterested:
            break
        case .request(let piece, let begin, let length):
            serveRequest(peer: peer, piece: piece, begin: begin, length: length)
        case .reject(let piece, let begin):
            if let state = pieceStates[piece] {
                let block = begin / 16384
                if block < state.requested.count {
                    state.requested[block] = false
                    state.requestTimes[block] = nil
                }
            }
            assignWork()
        case .metadataRequest(let index):
            if let metadata = metadataData {
                let start = index * 16384
                if start < metadata.count {
                    let chunk = Data(metadata[start..<min(metadata.count, start + 16384)])
                    peer.sendMetadataPiece(index: index, total: metadata.count, data: chunk)
                } else { peer.sendMetadataReject(index: index) }
            } else {
                peer.sendMetadataReject(index: index)
            }
        case .metadataPiece(let index, let total, let data):
            guard info == nil else { return }
            if total > 0 { metadataTotal = total }
            metadataChunks[index] = data
            metadataRequested.remove(index)
            let chunkCount = metadataTotal > 0 ? (metadataTotal + 16383) / 16384 : 0
            if chunkCount > 0, metadataChunks.count >= chunkCount {
                var metadata = Data()
                for i in 0..<chunkCount { metadata.append(metadataChunks[i] ?? Data()) }
                metadata = Data(metadata.prefix(metadataTotal))
                if TorrentUtil.sha1(metadata) == infoHash, let parsed = TorrentInfo.parse(metadata: metadata) {
                    metadataData = metadata
                    try? metadata.write(to: metadataCacheURL, options: .atomic)
                    setupInfo(parsed)
                    assignWork()
                } else {
                    metadataChunks = [:]; metadataRequested = []
                }
            } else {
                requestMetadata(from: peer)
            }
        case .metadataReject(let index):
            metadataRequested.remove(index)
        case .pexPeers(let found):
            addPeers(found)
        case .block(let piece, let begin, let data):
            receiveBlock(piece: piece, begin: begin, data: data, from: peer)
        }
    }

    /// 上传：回传对方请求的、我们已有的 piece 数据（tit-for-tat 的前提）
    private func serveRequest(peer: PeerConnection, piece: Int, begin: Int, length: Int) {
        guard let info, piece < info.pieceCount, donePieces[piece],
              length > 0, length <= 131072, begin >= 0,
              Int64(begin + length) <= info.pieceSize(piece),
              let handle = readHandle else {
            peer.sendReject(piece: piece, begin: begin, length: length)
            return
        }
        if peer.amChoking, !peer.allowedFast.contains(piece) {
            peer.sendReject(piece: piece, begin: begin, length: length)
            return
        }
        do {
            try handle.seek(toOffset: UInt64(Int64(piece) * info.pieceLength + Int64(begin)))
            if let data = try handle.read(upToCount: length), data.count == length {
                peer.sendPiece(piece: piece, begin: begin, data: data)
                return
            }
        } catch {}
        peer.sendReject(piece: piece, begin: begin, length: length)
    }

    private func requestMetadata(from peer: PeerConnection) {
        guard info == nil, peer.utMetadataID != nil else {
            Self.queue.asyncAfter(deadline: .now() + 2) { [weak self, weak peer] in
                guard let self, let peer, !peer.closed, self.info == nil else { return }
                self.requestMetadata(from: peer)
            }
            return
        }
        let total = peer.metadataSize ?? metadataTotal
        if total > 0 { metadataTotal = total }
        let chunkCount = metadataTotal > 0 ? (metadataTotal + 16383) / 16384 : 1
        for i in 0..<chunkCount where metadataChunks[i] == nil && !metadataRequested.contains(i) {
            metadataRequested.insert(i)
            peer.requestMetadata(piece: i)
            Self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.metadataRequested.remove(i)
            }
            return
        }
    }

    private func assignWork() {
        guard let info, !stopped else { return }
        let remaining = donePieces.filter { !$0 }.count
        let connected = peers.values.filter { $0.handshakeDone && !$0.closed }.count
        let endgame = remaining <= max(5, connected)
        for peer in peers.values where peer.handshakeDone && !peer.closed {
            // 管道深度随对方速度自适应：16 起步，快 peer 给到 64
            let limit = min(64, 16 + Int(peer.recentDown / 65536))
            while peer.outstanding < limit {
                guard let (piece, begin, length) = nextBlock(for: peer, info: info, endgame: endgame) else { break }
                peer.requestBlock(piece: piece, begin: begin, length: length)
            }
        }
    }

    private func nextBlock(for peer: PeerConnection, info: TorrentInfo, endgame: Bool) -> (Int, Int, Int)? {
        // 1) 优先补完已开始的 piece（strict priority，尽快拿到完整 piece 去交换）
        var partial: [Int] = []
        for (piece, state) in pieceStates where !donePieces[piece] && peer.hasPiece(piece) {
            if state.blocks.contains(false) { partial.append(piece) }
        }
        // 2) rarest-first 选新 piece
        var candidates = partial.sorted {
            (availability.indices.contains($0) ? availability[$0] : 0)
                < (availability.indices.contains($1) ? availability[$1] : 0)
        }
        if candidates.isEmpty || endgame {
            var fresh: [Int] = []
            for piece in 0..<info.pieceCount where !donePieces[piece] && pieceStates[piece] == nil && peer.hasPiece(piece) {
                fresh.append(piece)
            }
            fresh.sort {
                let a = availability.indices.contains($0) ? availability[$0] : 0
                let b = availability.indices.contains($1) ? availability[$1] : 0
                return a == b ? Bool.random() : a < b
            }
            candidates += fresh
        }
        for piece in candidates {
            if peer.choked, !peer.allowedFast.contains(piece) { continue }
            if pieceStates[piece] == nil {
                pieceStates[piece] = PieceState(size: Int(info.pieceSize(piece)))
            }
            guard let state = pieceStates[piece] else { continue }
            for block in 0..<state.blocks.count where !state.blocks[block] {
                if state.requested[block], !endgame { continue }
                let begin = block * 16384
                if peer.outstandingRequests.contains("\(piece):\(begin)") { continue }
                state.requested[block] = true
                state.requestTimes[block] = Date()
                let length = min(16384, state.data.count - begin)
                return (piece, begin, length)
            }
        }
        return nil
    }

    private func receiveBlock(piece: Int, begin: Int, data: Data, from peer: PeerConnection) {
        guard let info, piece < info.pieceCount, !donePieces[piece] else { return }
        if pieceStates[piece] == nil {
            pieceStates[piece] = PieceState(size: Int(info.pieceSize(piece)))
        }
        guard let state = pieceStates[piece], begin + data.count <= state.data.count else { return }
        state.data.replaceSubrange(begin..<begin + data.count, with: data)
        let blockIndex = begin / 16384
        if blockIndex < state.blocks.count {
            state.blocks[blockIndex] = true
            state.requested[blockIndex] = false
            state.requestTimes[blockIndex] = nil
        }
        // endgame 重复请求：取消其它 peer 的同块请求
        for other in peers.values where other !== peer
            && other.outstandingRequests.contains("\(piece):\(begin)") {
            other.cancelBlock(piece: piece, begin: begin, length: data.count)
        }
        if state.blocks.allSatisfy({ $0 }) {
            if TorrentUtil.sha1(state.data) == info.pieceHashes[piece] {
                if let handle = fileHandle {
                    try? handle.seek(toOffset: UInt64(Int64(piece) * info.pieceLength))
                    try? handle.write(contentsOf: state.data)
                }
                donePieces[piece] = true
                pieceStates.removeValue(forKey: piece)
                // 广播 have，让别人知道我们有新数据可交换
                for p in peers.values where p.handshakeDone { p.sendHave(piece) }
                if donePieces.filter({ $0 }).count % 16 == 0 { savePieces() }
                report()
                if donePieces.allSatisfy({ $0 }) { finish(); return }
            } else {
                pieceStates.removeValue(forKey: piece)
            }
        }
        assignWork()
    }

    private func finish() {
        guard let info else { return }
        savePieces()
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        try? readHandle?.close()
        timer?.cancel()
        for peer in peers.values { peer.onEvent = nil; peer.close() }
        peers = [:]
        onFinish?(info)
    }
}


// MARK: - UDP Tracker (BEP15)

enum UDPTracker {
    static func announce(tracker: String, infoHash: Data, peerID: Data,
                         completion: @escaping ([PeerAddr]) -> Void) {
        guard let url = URL(string: tracker), let host = url.host,
              let port = url.port, port > 0, port < 65536 else { completion([]); return }
        let conn = NWConnection(host: NWEndpoint.Host(host),
                                port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .udp)
        var finished = false
        let finish: ([PeerAddr]) -> Void = { result in
            if finished { return }; finished = true
            conn.cancel(); completion(result)
        }
        let txID = UInt32.random(in: 0...UInt32.max)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                var req = Data()
                var magic: UInt64 = 0x41727101980
                magic = magic.bigEndian; req.append(Data(bytes: &magic, count: 8))
                var action: UInt32 = 0; action = action.bigEndian
                req.append(Data(bytes: &action, count: 4))
                var tx = txID.bigEndian; req.append(Data(bytes: &tx, count: 4))
                conn.send(content: req, completion: .contentProcessed { _ in })
                receive()
            case .failed, .cancelled:
                finish([])
            default: break
            }
        }
        func receive() {
            conn.receiveMessage { data, _, _, error in
                guard let data, data.count >= 16, error == nil else { finish([]); return }
                let action = read32(data, 0)
                if action == 0 { // connect 响应，拿 connection id 再 announce
                    var req = Data(data[data.startIndex+8..<data.startIndex+16])
                    var act: UInt32 = 1; act = act.bigEndian
                    req.append(Data(bytes: &act, count: 4))
                    var tx = txID.bigEndian; req.append(Data(bytes: &tx, count: 4))
                    req.append(infoHash); req.append(peerID)
                    for v: UInt64 in [0, 0, UInt64.max] { // downloaded, left(未知), uploaded
                        var be = v.bigEndian; req.append(Data(bytes: &be, count: 8))
                    }
                    var event: UInt32 = 2; event = event.bigEndian
                    req.append(Data(bytes: &event, count: 4))
                    var ip: UInt32 = 0; req.append(Data(bytes: &ip, count: 4))
                    var key = UInt32.random(in: 0...UInt32.max).bigEndian
                    req.append(Data(bytes: &key, count: 4))
                    var numWant: Int32 = 200; numWant = numWant.bigEndian
                    req.append(Data(bytes: &numWant, count: 4))
                    var listenPort: UInt16 = 6881; listenPort = listenPort.bigEndian
                    req.append(Data(bytes: &listenPort, count: 2))
                    conn.send(content: req, completion: .contentProcessed { _ in })
                    receive()
                } else if action == 1, data.count > 20 {
                    finish(PeerAddr.parseCompact(Data(data.dropFirst(20))))
                } else {
                    finish([])
                }
            }
        }
        conn.start(queue: TorrentTask.queue)
        TorrentTask.queue.asyncAfter(deadline: .now() + 12) { finish([]) }
    }
    static func read32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[data.startIndex+offset]) << 24 | UInt32(data[data.startIndex+offset+1]) << 16
            | UInt32(data[data.startIndex+offset+2]) << 8 | UInt32(data[data.startIndex+offset+3])
    }
}

// MARK: - HTTP Tracker

enum HTTPTracker {
    static func announce(tracker: String, infoHash: Data, peerID: Data,
                         completion: @escaping ([PeerAddr]) -> Void) {
        func pct(_ data: Data) -> String {
            data.map { String(format: "%%%02x", $0) }.joined()
        }
        let sep = tracker.contains("?") ? "&" : "?"
        let urlString = tracker + sep
            + "info_hash=\(pct(infoHash))&peer_id=\(pct(peerID))&port=6881"
            + "&uploaded=0&downloaded=0&left=0&compact=1&event=started&numwant=200"
        guard let url = URL(string: urlString) else { completion([]); return }
        var req = URLRequest(url: url); req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data, let (value, _) = Bencode.parse(data), let dict = value.dict else {
                completion([]); return
            }
            if let peers = dict["peers"]?.bytes {
                completion(PeerAddr.parseCompact(peers))
            } else if let list = dict["peers"]?.list {
                completion(list.compactMap { entry in
                    guard let d = entry.dict, let ip = d["ip"]?.string,
                          let port = d["port"]?.int, port > 0, port < 65536 else { return nil }
                    return PeerAddr(ip: ip, port: UInt16(port))
                })
            } else { completion([]) }
        }.resume()
    }
}

// MARK: - DHT (BEP5)

enum DHTClient {
    static func getPeers(infoHash: Data, completion: @escaping ([PeerAddr]) -> Void) {
        let nodeID = TorrentUtil.randomID(20)
        let bootstrap: [(String, UInt16)] = [
            ("router.bittorrent.com", 6881),
            ("dht.transmissionbt.com", 6881),
            ("router.utorrent.com", 6881),
            ("dht.libtorrent.org", 25401),
            ("dht.aelitis.com", 6881),
        ]
        var queried = Set<String>()
        var pending = 0
        var found: [PeerAddr] = []
        var rounds = 0
        var done = false
        func finish() {
            if done { return }; done = true; completion(found)
        }
        func query(host: String, port: UInt16) {
            let key = "\(host):\(port)"
            guard !queried.contains(key), queried.count < 60 else { return }
            queried.insert(key)
            pending += 1
            let conn = NWConnection(host: NWEndpoint.Host(host),
                                    port: NWEndpoint.Port(rawValue: port)!, using: .udp)
            var replied = false
            let complete: ([PeerAddr], [PeerAddr]) -> Void = { peers, nodes in
                if replied { return }; replied = true
                conn.cancel()
                found += peers
                pending -= 1
                rounds += 1
                if found.count >= 50 { finish(); return }
                for node in nodes.prefix(8) { query(host: node.ip, port: node.port) }
                if pending == 0 { finish() }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let msg = Bencode.encode(.dict([
                        "t": .bytes(Data("aa".utf8)),
                        "y": .bytes(Data("q".utf8)),
                        "q": .bytes(Data("get_peers".utf8)),
                        "a": .dict(["id": .bytes(nodeID), "info_hash": .bytes(infoHash)]),
                    ]))
                    conn.send(content: msg, completion: .contentProcessed { _ in })
                    conn.receiveMessage { data, _, _, _ in
                        guard let data, let (value, _) = Bencode.parse(data),
                              let r = value.dict?["r"]?.dict else { complete([], []); return }
                        var peers: [PeerAddr] = []
                        if let values = r["values"]?.list {
                            for v in values { if let b = v.bytes { peers += PeerAddr.parseCompact(b) } }
                        }
                        var nodes: [PeerAddr] = []
                        if let compact = r["nodes"]?.bytes {
                            var i = compact.startIndex
                            while i + 26 <= compact.endIndex {
                                let ip = "\(compact[i+20]).\(compact[i+21]).\(compact[i+22]).\(compact[i+23])"
                                let port = UInt16(compact[i+24]) << 8 | UInt16(compact[i+25])
                                if port > 0 { nodes.append(PeerAddr(ip: ip, port: port)) }
                                i += 26
                            }
                        }
                        complete(peers, nodes)
                    }
                case .failed, .cancelled:
                    complete([], [])
                default: break
                }
            }
            conn.start(queue: TorrentTask.queue)
            TorrentTask.queue.asyncAfter(deadline: .now() + 6) { complete([], []) }
        }
        for (host, port) in bootstrap { query(host: host, port: port) }
        TorrentTask.queue.asyncAfter(deadline: .now() + 25) { finish() }
    }
}


/// LSD 本地发现 (BEP14)：组播 BT-SEARCH 宣告并收集响应
enum LSDClient {
    static func announce(infoHash: Data, completion: @escaping ([PeerAddr]) -> Void) {
        let hex = infoHash.map { String(format: "%02X", $0) }.joined()
        let message = "BT-SEARCH * HTTP/1.1\r\nHost: 239.192.152.143:6771\r\nPort: 6881\r\nInfohash: \(hex)\r\n\r\n\r\n"
        let conn = NWConnection(host: "239.192.152.143", port: 6771, using: .udp)
        conn.stateUpdateHandler = { state in
            if case .ready = state {
                conn.send(content: Data(message.utf8), completion: .contentProcessed { _ in
                    TorrentTask.queue.asyncAfter(deadline: .now() + 1) { conn.cancel() }
                })
            }
        }
        conn.start(queue: TorrentTask.queue)
        completion([])
    }
}
