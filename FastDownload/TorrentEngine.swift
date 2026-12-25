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
        "udp://open.demonii.com:1337/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
        "udp://opentracker.i2p.rocks:6969/announce",
        "udp://tracker.torrent.eu.org:451/announce",
        "udp://open.stealth.si:80/announce",
        "udp://tracker.moeking.me:6969/announce",
        "udp://explodie.org:6969/announce",
        "udp://tracker1.bt.moack.co.kr:80/announce",
        "https://tracker.tamersunion.org:443/announce",
        "https://tracker1.520.jp:443/announce",
        "udp://tracker.dler.org:6969/announce",
        "udp://tracker.bitsearch.to:1337/announce",
        "udp://tracker.theoks.net:6969/announce",
        "udp://movies.zsw.ca:6969/announce",
        "udp://tracker.skynetcloud.site:6969/announce",
        "udp://tracker.therarbg.to:6969/announce",
        "udp://tracker.gmi.gd:6969/announce",
        "udp://open.free-tracker.ga:6969/announce",
        "udp://tracker.srv00.com:6969/announce",
        "udp://tracker.filemail.com:6969/announce",
        "udp://tracker.renfei.net:8080/announce",
        "https://tracker.renfei.net:443/announce",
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
    private var buffer = Data()
    private var handshakeDone = false
    var bitfield: [Bool] = []
    var choked = true
    var utMetadataID: UInt8?
    var metadataSize: Int?
    var outstanding = 0
    var closed = false
    var onEvent: ((PeerConnection, PeerEvent) -> Void)?

    enum PeerEvent {
        case handshakeOK
        case bitfield
        case unchoke
        case choke
        case have(Int)
        case block(piece: Int, begin: Int, data: Data)
        case metadataPiece(index: Int, total: Int, data: Data)
        case metadataReject(Int)
        case pexPeers([PeerAddr])
        case closed
    }

    init(addr: PeerAddr, infoHash: Data, peerID: Data) {
        self.addr = addr
        conn = NWConnection(host: NWEndpoint.Host(addr.ip),
                            port: NWEndpoint.Port(rawValue: addr.port)!,
                            using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                var hs = Data()
                hs.append(19); hs.append(Data("BitTorrent protocol".utf8))
                var reserved = Data(count: 8); reserved[5] = 0x10 // BEP10 扩展
                hs.append(reserved); hs.append(infoHash); hs.append(peerID)
                self.sendRaw(hs)
                // 扩展握手
                let ext = Bencode.encode(.dict(["m": .dict(["ut_metadata": .int(1), "ut_pex": .int(2)])]))
                var msg = Data([20, 0]); msg.append(ext)
                self.sendMessage(msg)
                self.sendMessage(Data([2])) // interested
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
        conn.send(content: data, completion: .contentProcessed { _ in })
    }
    func sendMessage(_ payload: Data) {
        var len = UInt32(payload.count).bigEndian
        var data = Data(bytes: &len, count: 4)
        data.append(payload)
        sendRaw(data)
    }
    func requestBlock(piece: Int, begin: Int, length: Int) {
        var msg = Data([6])
        for v in [UInt32(piece), UInt32(begin), UInt32(length)] {
            var be = v.bigEndian; msg.append(Data(bytes: &be, count: 4))
        }
        outstanding += 1
        sendMessage(msg)
    }
    func requestMetadata(piece: Int) {
        guard let id = utMetadataID else { return }
        let body = Bencode.encode(.dict(["msg_type": .int(0), "piece": .int(Int64(piece))]))
        var msg = Data([20, id]); msg.append(body)
        sendMessage(msg)
    }

    private func receiveLoop() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.buffer.append(data)
                self.processBuffer()
            }
            if isComplete || error != nil { self.close(); return }
            self.receiveLoop()
        }
    }

    private func processBuffer() {
        if !handshakeDone {
            guard buffer.count >= 68 else { return }
            guard buffer[buffer.startIndex] == 19 else { close(); return }
            buffer.removeFirst(68)
            handshakeDone = true
            onEvent?(self, .handshakeOK)
        }
        while buffer.count >= 4 {
            let len = Int(buffer[buffer.startIndex]) << 24 | Int(buffer[buffer.startIndex+1]) << 16
                | Int(buffer[buffer.startIndex+2]) << 8 | Int(buffer[buffer.startIndex+3])
            if len == 0 { buffer.removeFirst(4); continue }
            guard len < 4_000_000 else { close(); return }
            guard buffer.count >= 4 + len else { return }
            let payload = Data(buffer[buffer.startIndex+4..<buffer.startIndex+4+len])
            buffer.removeFirst(4 + len)
            handle(payload)
            if closed { return }
        }
    }

    private func handle(_ payload: Data) {
        guard let id = payload.first else { return }
        let body = Data(payload.dropFirst())
        switch id {
        case 0: choked = true; onEvent?(self, .choke)
        case 1: choked = false; onEvent?(self, .unchoke)
        case 4:
            if body.count >= 4 {
                let piece = Int(body[body.startIndex]) << 24 | Int(body[body.startIndex+1]) << 16
                    | Int(body[body.startIndex+2]) << 8 | Int(body[body.startIndex+3])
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
        case 7:
            guard body.count >= 8 else { return }
            let piece = Int(body[body.startIndex]) << 24 | Int(body[body.startIndex+1]) << 16
                | Int(body[body.startIndex+2]) << 8 | Int(body[body.startIndex+3])
            let begin = Int(body[body.startIndex+4]) << 24 | Int(body[body.startIndex+5]) << 16
                | Int(body[body.startIndex+6]) << 8 | Int(body[body.startIndex+7])
            outstanding = max(0, outstanding - 1)
            onEvent?(self, .block(piece: piece, begin: begin, data: Data(body.dropFirst(8))))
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
                if type == 1 {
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
    private var triedPeers: Set<PeerAddr> = []
    var stopped = false

    private var info: TorrentInfo?
    private var metadataChunks: [Int: Data] = [:]
    private var metadataTotal = 0
    private var metadataRequested: Set<Int> = []

    private var donePieces: [Bool] = []
    private var pieceBuffers: [Int: (data: Data, blocks: [Bool], requested: [Bool])] = [:]
    private var pieceOwner: [Int: PeerAddr] = [:]
    private var fileHandle: FileHandle?
    private var discoverTimer: DispatchSourceTimer?
    private var lastAnnounce = Date.distantPast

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
        var id = Data("-FD1100-".utf8)
        id.append(TorrentUtil.randomID(12))
        peerID = id
    }

    func start() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            if let cached = try? Data(contentsOf: self.metadataCacheURL),
               TorrentUtil.sha1(cached) == self.infoHash,
               let info = TorrentInfo.parse(metadata: cached) {
                self.setupInfo(info)
            }
            self.discover()
            let timer = DispatchSource.makeTimerSource(queue: Self.queue)
            timer.schedule(deadline: .now() + 20, repeating: 20)
            timer.setEventHandler { [weak self] in self?.tick() }
            timer.resume()
            self.discoverTimer = timer
        }
    }

    func stop() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.stopped = true
            self.discoverTimer?.cancel()
            for peer in self.peers.values { peer.onEvent = nil; peer.close() }
            self.peers = [:]
            self.savePieces()
            try? self.fileHandle?.close()
        }
    }

    func cleanupCaches() {
        try? FileManager.default.removeItem(at: metadataCacheURL)
        try? FileManager.default.removeItem(at: piecesCacheURL)
    }

    private func tick() {
        guard !stopped else { return }
        // 清理超时未完成的 piece 占用
        report()
        if peers.count < 12 || Date().timeIntervalSince(lastAnnounce) > 120 {
            discover()
        }
        connectMore()
        assignWork()
    }

    private func report() {
        let peersCount = peers.values.filter { !$0.closed }.count
        if let info {
            let done = donePieces.enumerated().reduce(Int64(0)) { $0 + ($1.element ? info.pieceSize($1.offset) : 0) }
            let partial = pieceBuffers.values.reduce(Int64(0)) { $0 + Int64($1.blocks.filter { $0 }.count) * 16384 }
            onProgress?(min(info.totalBytes, done + partial), info.totalBytes, peersCount,
                        "磁力下载中 · \(peersCount) 个 peer")
        } else {
            onProgress?(0, 0, peersCount, "寻找 peer 获取种子信息…（\(peersCount) 个 peer）")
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
        let active = peers.values.filter { !$0.closed }.count
        guard active < 80 else { return }
        for addr in knownPeers where peers[addr] == nil && !triedPeers.contains(addr) {
            if peers.values.filter({ !$0.closed }).count >= 80 { break }
            triedPeers.insert(addr)
            let peer = PeerConnection(addr: addr, infoHash: infoHash, peerID: peerID)
            peer.onEvent = { [weak self] p, event in
                Self.queue.async { self?.handle(p, event) }
            }
            peers[addr] = peer
        }
        // 全部试过且连接太少时允许重试
        if triedPeers.count >= knownPeers.count, peers.values.filter({ !$0.closed }).count < 5 {
            triedPeers = Set(peers.keys)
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
        if let handle = fileHandle {
            let size = (try? fm.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
            if size != info.totalBytes { try? handle.truncate(atOffset: UInt64(info.totalBytes)) }
        }
        onMetadata?(info.name, info.totalBytes)
        report()
        if donePieces.allSatisfy({ $0 }) { finish() }
    }

    private func savePieces() {
        guard !donePieces.isEmpty else { return }
        try? Data(donePieces.map { $0 ? 1 : 0 }).write(to: piecesCacheURL, options: .atomic)
    }

    private func handle(_ peer: PeerConnection, _ event: PeerConnection.PeerEvent) {
        guard !stopped else { return }
        switch event {
        case .closed:
            peers.removeValue(forKey: peer.addr)
            for (piece, owner) in pieceOwner where owner == peer.addr {
                pieceOwner.removeValue(forKey: piece)
                if var buffer = pieceBuffers[piece] {
                    buffer.requested = buffer.blocks
                    pieceBuffers[piece] = buffer
                }
            }
            connectMore(); assignWork()
        case .handshakeOK:
            if info == nil { requestMetadata(from: peer) }
            report()
        case .bitfield, .have, .unchoke:
            assignWork()
        case .choke:
            break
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

    private func requestMetadata(from peer: PeerConnection) {
        guard info == nil, peer.utMetadataID != nil else {
            // 扩展握手可能还没到，稍后再试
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
        for peer in peers.values where !peer.closed && !peer.choked {
            while peer.outstanding < 16 {
                guard let (piece, begin, length) = nextBlock(for: peer, info: info) else { break }
                peer.requestBlock(piece: piece, begin: begin, length: length)
            }
        }
    }

    private func nextBlock(for peer: PeerConnection, info: TorrentInfo) -> (Int, Int, Int)? {
        // 优先继续自己占用的 piece
        var candidates: [Int] = []
        for (piece, owner) in pieceOwner where owner == peer.addr { candidates.append(piece) }
        if candidates.isEmpty {
            for piece in 0..<info.pieceCount where !donePieces[piece] && pieceOwner[piece] == nil {
                if piece < peer.bitfield.count, peer.bitfield[piece] {
                    candidates.append(piece); break
                }
            }
        }
        for piece in candidates {
            if pieceBuffers[piece] == nil {
                let size = Int(info.pieceSize(piece))
                let blocks = (size + 16383) / 16384
                pieceBuffers[piece] = (data: Data(count: size), blocks: [Bool](repeating: false, count: blocks), requested: [Bool](repeating: false, count: blocks))
            }
            guard var buffer = pieceBuffers[piece] else { continue }
            for block in 0..<buffer.blocks.count where !buffer.blocks[block] && !buffer.requested[block] {
                buffer.requested[block] = true
                pieceBuffers[piece] = buffer
                pieceOwner[piece] = peer.addr
                let begin = block * 16384
                let length = min(16384, buffer.data.count - begin)
                return (piece, begin, length)
            }
        }
        return nil
    }

    private func receiveBlock(piece: Int, begin: Int, data: Data, from peer: PeerConnection) {
        guard let info, piece < info.pieceCount, !donePieces[piece] else { return }
        if pieceBuffers[piece] == nil {
            let size = Int(info.pieceSize(piece))
            pieceBuffers[piece] = (data: Data(count: size),
                                   blocks: [Bool](repeating: false, count: (size + 16383) / 16384),
                                   requested: [Bool](repeating: false, count: (size + 16383) / 16384))
        }
        guard var buffer = pieceBuffers[piece], begin + data.count <= buffer.data.count else { return }
        buffer.data.replaceSubrange(begin..<begin + data.count, with: data)
        let blockIndex = begin / 16384
        if blockIndex < buffer.blocks.count { buffer.blocks[blockIndex] = true }
        pieceBuffers[piece] = buffer
        if buffer.blocks.allSatisfy({ $0 }) {
            if TorrentUtil.sha1(buffer.data) == info.pieceHashes[piece] {
                if let handle = fileHandle {
                    try? handle.seek(toOffset: UInt64(Int64(piece) * info.pieceLength))
                    try? handle.write(contentsOf: buffer.data)
                }
                donePieces[piece] = true
                pieceBuffers.removeValue(forKey: piece)
                pieceOwner.removeValue(forKey: piece)
                if donePieces.filter({ $0 }).count % 16 == 0 { savePieces() }
                report()
                if donePieces.allSatisfy({ $0 }) { finish(); return }
            } else {
                // 校验失败，整片重下
                pieceBuffers.removeValue(forKey: piece)
                pieceOwner.removeValue(forKey: piece)
            }
        }
        assignWork()
    }

    private func finish() {
        guard let info else { return }
        savePieces()
        try? fileHandle?.synchronize()
        try? fileHandle?.close()
        discoverTimer?.cancel()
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
