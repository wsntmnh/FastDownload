import Foundation
import UIKit
import MobileVLCKit

// 播放检测：崩溃面包屑 + 异常/信号记录 + 播放前自检
enum PlayDiag {
    static var dir: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }
    static var crumbURL: URL { dir.appendingPathComponent(".play-breadcrumb.txt") }
    static var crashURL: URL { dir.appendingPathComponent(".last-crash.txt") }

    static func install() {
        NSSetUncaughtExceptionHandler { ex in
            let text = "时间 \(Date())\n类型 NSException\n名称 \(ex.name.rawValue)\n原因 \(ex.reason ?? "未知")\n堆栈\n\(ex.callStackSymbols.joined(separator: "\n"))\n面包屑\n\((try? String(contentsOf: PlayDiag.crumbURL, encoding: .utf8)) ?? "无")"
            try? text.write(to: PlayDiag.crashURL, atomically: true, encoding: .utf8)
        }
        for sig in [SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP] {
            signal(sig) { s in
                // 信号上下文只做最简文件写入
                let path = PlayDiag.crashURL.path
                let msg = "信号崩溃 signal=\(s)\n"
                if let fh = FileHandle(forWritingAtPath: path) {
                    fh.seekToEndOfFile(); fh.write(Data(msg.utf8)); try? fh.close()
                } else {
                    FileManager.default.createFile(atPath: path, contents: Data(msg.utf8))
                }
                signal(s, SIG_DFL); raise(s)
            }
        }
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
        return parts.isEmpty ? "暂无闪退记录" : parts.joined(separator: "\n\n")
    }
    static var bufferCount = 0
    static var infoURL: URL { dir.appendingPathComponent(".playback-info.txt") }
    static func playbackInfo(player: VLCMediaPlayer?) -> String {
        guard let player else { return "解码 硬解VideoToolBox优先 缓存10秒" }
        let sz = player.videoSize
        return "解码 硬解优先 分辨率 \(Int(sz.width))x\(Int(sz.height)) 倍速 \(player.rate)x 缓冲卡顿 \(bufferCount)次 状态 \(player.state.rawValue)"
    }
    static func savePlayback(player: VLCMediaPlayer) {
        try? playbackInfo(player: player).write(to: infoURL, atomically: true, encoding: .utf8)
    }
    static func clearReport() {
        try? FileManager.default.removeItem(at: crashURL); clearBreadcrumb()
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
