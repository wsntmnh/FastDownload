import Foundation
import Darwin
import UIKit
import MobileVLCKit

// 信号崩溃记录：sigaction + backtrace_symbols_fd 直接写 fd（不分配内存）
// signal=5 是 SIGTRAP：Swift 运行时陷阱（并发独占访问/越界/整数溢出/强制解包），
// 不是内存被系统杀（那不会留下信号记录）。记录信号号、出错地址、最后动作、调用栈。
var crashPathBuffer: [CChar] = []
var crashMarkBuffer: [CChar] = Array(repeating: 0, count: 256)
func crashWrite(_ fd: Int32, _ s: String) {
    var b = Array(s.utf8CString)
    _ = b.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count - 1) }
}
func crashWriteHex(_ fd: Int32, _ v: UInt) {
    let hex: [CChar] = Array("0123456789abcdef".utf8CString)
    var out: [CChar] = [48, 120]
    var shift = 60
    while shift >= 0 { out.append(hex[Int((v >> UInt(shift)) & 0xf)]); shift -= 4 }
    out.append(10)
    _ = out.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
}
func crashSignalHandler(_ s: Int32, _ info: UnsafeMutablePointer<siginfo_t>?, _ ctx: UnsafeMutableRawPointer?) {
    let fd = crashPathBuffer.withUnsafeBufferPointer { open($0.baseAddress, O_WRONLY | O_CREAT | O_TRUNC, 0o644) }
    if fd >= 0 {
        crashWrite(fd, "signal=")
        var digits: [CChar] = [CChar(48 + s / 10), CChar(48 + s % 10), 10]
        _ = digits.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }
        crashWrite(fd, "fault_addr=")
        crashWriteHex(fd, UInt(bitPattern: info?.pointee.si_addr))
        crashWrite(fd, "last_action=")
        _ = crashMarkBuffer.withUnsafeBufferPointer { write(fd, $0.baseAddress, strlen($0.baseAddress)) }
        crashWrite(fd, "\nbacktrace:\n")
        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let n = backtrace(&frames, 64)
        if n > 0 { backtrace_symbols_fd(&frames, n, fd) }
        close(fd)
    }
    signal(s, SIG_DFL)
    raise(s)
}

// 播放检测：崩溃面包屑 + 异常/信号记录 + 播放前自检
enum PlayDiag {
    static var dir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var crumbURL: URL { dir.appendingPathComponent(".play-breadcrumb.txt") }
    static var crashURL: URL { dir.appendingPathComponent(".last-crash.txt") }

    static var logURL: URL { dir.appendingPathComponent(".download-log.txt") }
    private static let logLock = NSLock()
    /// 下载诊断日志：开始/停止/每30秒进度/内存警告，设置里可看可复制可截图
    static func logDownload(_ line: String) {
        mark(line)
        logLock.lock(); defer { logLock.unlock() }
        let fmt = DateFormatter(); fmt.dateFormat = "MM-dd HH:mm:ss"
        let text = "[\(fmt.string(from: Date()))] \(line)\n"
        if let fh = FileHandle(forWritingAtPath: logURL.path) {
            fh.seekToEndOfFile(); fh.write(Data(text.utf8)); try? fh.close()
        } else {
            try? text.write(to: logURL, atomically: true, encoding: .utf8)
        }
        // 日志上限 256KB，超了截断保留后半
        if let data = try? Data(contentsOf: logURL), data.count > 256 * 1024 {
            try? data.suffix(128 * 1024).write(to: logURL, options: .atomic)
        }
    }
    static var memoryText: String {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return "未知" }
        return ByteCountFormatter.string(fromByteCount: Int64(info.resident_size), countStyle: .memory)
    }
    static var diskFreeText: String {
        let v = try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = v?.volumeAvailableCapacityForImportantUsage else { return "未知" }
        return ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
    }

    static func install() {
        // 预先把崩溃文件路径存成 C 字符串，信号处理里只用 open/write/close
        // （旧版在信号上下文里用 Swift String/FileHandle，非异步信号安全，会二次崩溃掩盖真因）
        crashPathBuffer = Array(crashURL.path.utf8CString)
        mark("app_start")
        NSSetUncaughtExceptionHandler { ex in
            let text = "时间 \(Date())\n类型 NSException\n名称 \(ex.name.rawValue)\n原因 \(ex.reason ?? "未知")\n堆栈\n\(ex.callStackSymbols.joined(separator: "\n"))\n面包屑\n\((try? String(contentsOf: PlayDiag.crumbURL, encoding: .utf8)) ?? "无")\n下载日志\n\((try? String(contentsOf: PlayDiag.logURL, encoding: .utf8)) ?? "无")"
            try? text.write(to: PlayDiag.crashURL, atomically: true, encoding: .utf8)
        }
        for sig in [SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            var act = sigaction()
            act.__sigaction_u.__sa_sigaction = crashSignalHandler
            act.sa_flags = SA_SIGINFO
            sigemptyset(&act.sa_mask)
            sigaction(sig, &act, nil)
        }
        logDownload("软件启动 内存=\(memoryText) 磁盘可用=\(diskFreeText)")
    }

    static func breadcrumb(_ step: String, file: String, size: Int64) {
        let text = "时间 \(Date())\n步骤 \(step)\n文件 \(file)\n大小 \(size)\n系统 \(UIDevice.current.systemVersion) 设备 \(UIDevice.current.model)"
        try? text.write(to: crumbURL, atomically: true, encoding: .utf8)
    }
    static func clearBreadcrumb() { try? FileManager.default.removeItem(at: crumbURL) }

    static var lastReport: String {
        var parts: [String] = []
        if let c = try? String(contentsOf: crashURL, encoding: .utf8), !c.isEmpty { parts.append("上次崩溃记录：\n" + c) }
        if let b = try? String(contentsOf: crumbURL, encoding: .utf8), !b.isEmpty {
            parts.append("上次播放未正常结束（可能闪退）：\n" + b)
        }
        if let i = try? String(contentsOf: infoURL, encoding: .utf8), !i.isEmpty { parts.append("最近播放：\n" + i) }
        parts.append("当前内存 \(memoryText) 磁盘可用 \(diskFreeText) 系统 \(UIDevice.current.systemVersion)")
        if let l = try? String(contentsOf: logURL, encoding: .utf8), !l.isEmpty {
            parts.append("下载日志（最近）：\n" + String(l.suffix(4000)))
        }
        return parts.isEmpty ? "暂无闪退记录" : parts.joined(separator: "\n\n")
    }
    /// 记录崩溃前最后动作（写进全局 C 缓冲，信号处理里原样输出定位位置）
    static func mark(_ s: String) {
        let bytes = Array(s.utf8.prefix(200))
        for i in 0..<crashMarkBuffer.count { crashMarkBuffer[i] = i < bytes.count ? CChar(bitPattern: bytes[i]) : 0 }
    }
    static var bufferCount = 0
    private static var lastPlaybackSave = Date.distantPast
    private static var lastPlayerState: Int32 = -1
    /// VLC 状态回调不在主线程：只在主线程调用本方法；缓冲只计进入次数，
    /// 保存节流 5 秒。旧版每次状态变化（缓冲821次）都跨线程改计数+写文件，
    /// Swift 并发独占访问陷阱即 SIGTRAP(signal=5)，是最可能崩溃点。
    static func notePlayerState(_ p: VLCMediaPlayer) {
        let st = p.state.rawValue
        if p.state == .buffering, lastPlayerState != st { bufferCount += 1 }
        lastPlayerState = st
        mark("player_state_\(st)_buffer_\(bufferCount)")
        if Date().timeIntervalSince(lastPlaybackSave) >= 5 {
            lastPlaybackSave = Date()
            savePlayback(player: p)
        }
    }
    static var infoURL: URL { dir.appendingPathComponent(".playback-info.txt") }
    static func playbackInfo(player: VLCMediaPlayer?) -> String {
        guard let player else { return "解码 硬解VideoToolBox优先 缓存10秒" }
        let sz = player.videoSize
        let res = sz.width > 0 && sz.height > 0 ? "\(Int(sz.width))×\(Int(sz.height))" : "--"
        return "解码 硬解优先 分辨率 \(res) 倍速 \(player.rate)x 缓冲卡顿 \(bufferCount)次 状态 \(player.state.rawValue)"
    }

    // MARK: - 播放页徽标（文字徽标，不使用官方 logo 图）
    static func resolutionBadge(player: VLCMediaPlayer?) -> String? {
        guard let player else { return nil }
        let h = Int(player.videoSize.height.rounded())
        guard h > 0 else { return nil }
        switch h {
        case 2000...: return "2160p"
        case 1400..<2000: return "1440p"
        case 1000..<1400: return "1080p"
        case 700..<1000: return "720p"
        case 460..<700: return "480p"
        default: return "\(h)p"
        }
    }
    static func audioBadge(player: VLCMediaPlayer?) -> String? {
        guard let player, player.currentAudioTrackIndex >= 0 else { return nil }
        let tracks = (player.media?.tracksInformation as? [[String: Any]]) ?? []
        let audios = tracks.filter { ($0[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeAudio }
        let current = audios.first { (($0[VLCMediaTracksInformationId] as? NSNumber)?.int32Value ?? -999) == player.currentAudioTrackIndex } ?? audios.first
        var hints: [String] = []
        if let current {
            if let d = current[VLCMediaTracksInformationDescription] as? String { hints.append(d) }
            if let n = current[VLCMediaTracksInformationCodec] as? NSNumber {
                let v = n.uint32Value
                let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
                hints.append(String(bytes: bytes, encoding: .ascii) ?? "")
                let rev = Array(bytes.reversed())
                hints.append(String(bytes: rev, encoding: .ascii) ?? "")
            }
        }
        // 音轨名兜底（常含编码名）
        let names = (player.audioTrackNames as? [String]) ?? []
        let indexes = (player.audioTrackIndexes as? [NSNumber]) ?? []
        if let i = indexes.firstIndex(where: { $0.int32Value == player.currentAudioTrackIndex }), i < names.count {
            hints.append(names[i])
        } else if let first = names.first { hints.append(first) }
        let h = hints.joined(separator: " ").lowercased()
        if h.isEmpty { return nil }
        if h.contains("atmos") { return "DOLBY ATMOS" }
        if h.contains("truehd") || h.contains("trhd") || h.contains("mlpa") { return "TRUEHD" }
        if h.contains("eac3") || h.contains("e-ac-3") || h.contains("ec-3") || h.contains("ac3") || h.contains("ac-3") || h.contains("a52") { return "DOLBY AUDIO" }
        if h.contains("dts") { return "DTS" }
        if h.contains("aac") || h.contains("mp4a") { return "AAC" }
        if h.contains("flac") { return "FLAC" }
        if h.contains("opus") { return "OPUS" }
        if h.contains("alac") { return "ALAC" }
        if h.contains("vorb") { return "VORBIS" }
        if h.contains("mp3") || h.contains("mpga") || h.contains(".mp3") { return "MP3" }
        if h.contains("pcm") || h.contains("lpcm") { return "PCM" }
        return nil
    }

    static func fourCC(_ n: NSNumber?) -> String {
        guard let n else { return "--" }
        let v = n.uint32Value
        let bytes = [UInt8((v >> 24) & 0xff), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
        let t = (String(bytes: bytes, encoding: .ascii) ?? "").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? "--" : t
    }
    static func mediaInfo(player: VLCMediaPlayer?, url: URL) -> String {
        var lines = ["文件 \(url.lastPathComponent)"]
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        if let size { lines.append("大小 \(ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file))") }
        if let player {
            let sz = player.videoSize
            lines.append("分辨率 \(sz.width > 0 ? "\(Int(sz.width))×\(Int(sz.height))" : "--")（\(resolutionBadge(player: player) ?? "--")）")
            lines.append("音频格式 \(audioBadge(player: player) ?? "--")")
            lines.append("时长 \((player.media?.length.intValue ?? 0) / 1000) 秒 倍速 \(player.rate)x")
            let tracks = (player.media?.tracksInformation as? [[String: Any]]) ?? []
            for t in tracks {
                let type = (t[VLCMediaTracksInformationType] as? String) ?? "?"
                let codec = fourCC(t[VLCMediaTracksInformationCodec] as? NSNumber)
                let br = (t[VLCMediaTracksInformationBitrate] as? NSNumber)?.intValue ?? 0
                var extra = ""
                if type == VLCMediaTracksInformationTypeVideo {
                    let w = (t[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.intValue ?? 0
                    let h = (t[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.intValue ?? 0
                    let fr = (t[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
                    let den = (t[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 1
                    extra = " \(w)×\(h) \(den > 0 && fr > 0 ? String(format: "%.2f", fr / den) : "--")fps"
                } else if type == VLCMediaTracksInformationTypeAudio {
                    let ch = (t[VLCMediaTracksInformationAudioChannelsNumber] as? NSNumber)?.intValue ?? 0
                    let rate = (t[VLCMediaTracksInformationAudioRate] as? NSNumber)?.intValue ?? 0
                    extra = " \(ch)声道 \(rate)Hz"
                }
                lines.append("\(type)轨 编码 \(codec)\(extra) 码率 \(br > 0 ? "\(br / 1000)kbps" : "--")")
            }
            if tracks.isEmpty { lines.append("轨道信息加载中，稍后再看") }
        }
        return lines.joined(separator: "\n")
    }
    static func savePlayback(player: VLCMediaPlayer) {
        try? playbackInfo(player: player).write(to: infoURL, atomically: true, encoding: .utf8)
    }
    static func clearReport() {
        try? FileManager.default.removeItem(at: crashURL); clearBreadcrumb()
        try? FileManager.default.removeItem(at: logURL)
    }

    struct Check { var ok: Bool; var text: String }
    static func preflight(_ url: URL, expectedSize: Int64, taskFinished: Bool) -> Check {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return Check(ok: false, text: "文件不存在：\(url.lastPathComponent)") }
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let allocated = Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        guard size > 0 else { return Check(ok: false, text: "文件大小为 0，还没下到数据") }
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return Check(ok: false, text: "文件不可读") }
        let head = (try? fh.read(upToCount: 16)) ?? Data(); try? fh.close()
        guard head.count >= 4 else { return Check(ok: false, text: "文件头读不到，数据不完整") }
        var lines = ["文件 \(url.lastPathComponent)", "大小 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))",
                     "实际占用 \(ByteCountFormatter.string(fromByteCount: allocated, countStyle: .file))",
                     "格式 .\(url.pathExtension.lowercased()) 头字节 \(head.map { String(format: "%02x", $0) }.joined(separator: " "))"]
        // 未完成文件禁止直接播：稀疏文件逻辑大小已满但分片是空洞，VLC 读未下完分片会闪退
        let pct = expectedSize > 0 ? min(100, Int(Double(size) * 100 / Double(expectedSize))) : 100
        let allocPct = size > 0 && allocated > 0 ? min(100, Int(Double(allocated) * 100 / Double(size))) : 100
        lines.append("文件完成度 \(pct)% 实际数据 \(allocPct)%")
        if !taskFinished && (pct < 100 || allocPct < 95) {
            lines.append("不可播：文件还没下载完成，直接播会闪退。请等下载完成再播，或用任务的边下边看（顺序下载）。")
            return Check(ok: false, text: lines.joined(separator: "\n"))
        }
        lines.append("可播：自检通过")
        return Check(ok: true, text: lines.joined(separator: "\n"))
    }
}

// MARK: - 视频分辨率读取（文件头解析 + AVAsset，读不到返回 nil 显示 --）
import AVFoundation
enum VideoResolution {
    private static var cache: [String: String] = [:]
    private static var negativeAt: [String: Date] = [:]
    private static let lock = NSLock()
    static func clearCache() { lock.lock(); cache.removeAll(); negativeAt.removeAll(); lock.unlock() }
    static func text(for url: URL?) async -> String {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return "--" }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 1024 else { return "--" }
        let key = url.path // 不带size：下载中size每秒变，旧key每秒失效重读16MB
        lock.lock(); let hit = cache[key]
        let neg = negativeAt[key].map { Date().timeIntervalSince($0) < 30 } ?? false
        lock.unlock()
        if let hit { return hit }
        if neg { return "--" }
        var result: String?
        // AVAsset：mp4/mov/m4v 最准
        if ["mp4","mov","m4v","3gp"].contains(url.pathExtension.lowercased()) {
            let asset = AVURLAsset(url: url)
            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                let sz = (try? await track.load(.naturalSize)) ?? .zero
                let tr = (try? await track.load(.preferredTransform)) ?? .identity
                let applied = sz.applying(tr)
                let w = Int(abs(applied.width).rounded()), h = Int(abs(applied.height).rounded())
                if w > 0, h > 0 { result = "\(w)×\(h)" }
            }
        }
        if result == nil { result = parseHeader(url) }
        let value = result ?? "--"
        lock.lock()
        if result != nil {
            if cache.count > 64 { cache.removeAll() }
            cache[key] = value
        } else { negativeAt[key] = Date() }
        lock.unlock()
        return value
    }
    private static func read(_ url: URL, offset: UInt64, count: Int) -> Data {
        guard let fh = FileHandle(forReadingAtPath: url.path) else { return Data() }
        defer { try? fh.close() }
        try? fh.seek(toOffset: offset)
        return (try? fh.read(upToCount: count)) ?? Data()
    }
    private static func parseHeader(_ url: URL) -> String? {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        let total = size?.int64Value ?? 0
        var chunks = [read(url, offset: 0, count: 2 * 1024 * 1024)]
        if total > 4 * 1024 * 1024 { chunks.append(read(url, offset: UInt64(total - 1024 * 1024), count: 1024 * 1024)) }
        for data in chunks {
            if let r = parseMP4(data) ?? parseMKV(data) ?? parseAVI(data) { return r }
        }
        return nil
    }
    private static func be32(_ d: Data, _ i: Int) -> Int {
        Int(d[i]) << 24 | Int(d[i+1]) << 16 | Int(d[i+2]) << 8 | Int(d[i+3])
    }
    private static func parseMP4(_ d: Data) -> String? {
        let bytes = [UInt8](d); guard bytes.count > 16 else { return nil }
        var best: (Int, Int)?
        for i in 4..<(bytes.count - 8) where bytes[i] == 0x74 && bytes[i+1] == 0x6B && bytes[i+2] == 0x68 && bytes[i+3] == 0x64 { // tkhd
            let boxSize = be32(d, i - 4)
            guard boxSize >= 32, boxSize < 10000, i - 4 + boxSize <= bytes.count else { continue }
            let end = i - 4 + boxSize
            let w = be32(d, end - 8) >> 16, h = be32(d, end - 4) >> 16
            if w >= 16, h >= 16, w <= 16384, h <= 16384, best == nil || w * h > best!.0 * best!.1 { best = (w, h) }
        }
        return best.map { "\($0.0)×\($0.1)" }
    }
    private static func parseMKV(_ d: Data) -> String? {
        let bytes = [UInt8](d); guard bytes.count > 16 else { return nil }
        func uintAt(_ i: Int) -> (Int, Int)? { // EBML vint size + uint value
            guard i < bytes.count else { return nil }
            let first = bytes[i]; guard first != 0 else { return nil }
            var len = 1; var mask: UInt8 = 0x80
            while first & mask == 0 { len += 1; mask >>= 1; if len > 8 { return nil } }
            guard i + len <= bytes.count else { return nil }
            var v = Int(first & (mask - 1))
            for j in 1..<len { v = (v << 8) | Int(bytes[i + j]) }
            return (v, len)
        }
        var widths: [(Int, Int)] = [], heights: [(Int, Int)] = []
        for i in 0..<(bytes.count - 2) where bytes[i] == 0xB0 || bytes[i] == 0xBA { // PixelWidth / PixelHeight
            guard let (sz, slen) = uintAt(i + 1), sz >= 1, sz <= 4, i + 1 + slen + sz <= bytes.count else { continue }
            var v = 0
            for j in 0..<sz { v = (v << 8) | Int(bytes[i + 1 + slen + j]) }
            guard v >= 16, v <= 16384 else { continue }
            if bytes[i] == 0xB0 { widths.append((i, v)) } else { heights.append((i, v)) }
        }
        for (wi, w) in widths {
            if let h = heights.first(where: { abs($0.0 - wi) < 64 })?.1 {
                let ratio = Double(w) / Double(h)
                if ratio > 0.2, ratio < 5 { return "\(w)×\(h)" }
            }
        }
        return nil
    }
    private static func parseAVI(_ d: Data) -> String? {
        let bytes = [UInt8](d); guard bytes.count > 64 else { return nil }
        for i in 0..<(bytes.count - 48) where bytes[i] == 0x61 && bytes[i+1] == 0x76 && bytes[i+2] == 0x69 && bytes[i+3] == 0x68 { // avih
            func le32(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o+1]) << 8 | Int(bytes[o+2]) << 16 | Int(bytes[o+3]) << 24 }
            let w = le32(i + 40), h = le32(i + 44)
            if w >= 16, h >= 16, w <= 16384, h <= 16384 { return "\(w)×\(h)" }
        }
        return nil
    }
}
