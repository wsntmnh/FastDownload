#import "TorrentBridge.h"

#include <libtorrent/session.hpp>
#include <libtorrent/session_params.hpp>
#include <libtorrent/settings_pack.hpp>
#include <libtorrent/add_torrent_params.hpp>
#include <libtorrent/magnet_uri.hpp>
#include <libtorrent/torrent_handle.hpp>
#include <libtorrent/torrent_status.hpp>
#include <libtorrent/alert_types.hpp>
#include <libtorrent/read_resume_data.hpp>
#include <libtorrent/write_resume_data.hpp>
#include <libtorrent/error_code.hpp>
#include <libtorrent/hex.hpp>
#include <libtorrent/torrent_info.hpp>
#include <libtorrent/file_storage.hpp>
#include <libtorrent/peer_info.hpp>
#include <algorithm>

#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <cstdio>
#include <set>
#include <string>
#include <vector>


#include <csignal>
#include <cstring>
#include <execinfo.h>
#include <fcntl.h>
#include <unistd.h>
namespace {
char gCrashPath[1024] = {0};
char gLastAction[256] = {0};
void writeStr(int fd, const char *s) { if (s) { ssize_t r = write(fd, s, strlen(s)); (void)r; } }
void crashHandler(int sig, siginfo_t *info, void *) {
    int fd = open(gCrashPath, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd >= 0) {
        char buf[128];
        int n = snprintf(buf, sizeof(buf), "signal=%d\nfault_addr=%p\nlast_action=%s\nbacktrace:\n",
                         sig, info ? info->si_addr : nullptr, gLastAction);
        if (n > 0) { ssize_t r = write(fd, buf, (size_t)n); (void)r; }
        void *frames[64];
        int count = backtrace(frames, 64);
        if (count > 0) backtrace_symbols_fd(frames, count, fd);
        close(fd);
    }
    signal(sig, SIG_DFL);
    raise(sig);
}
} // namespace
void FDInstallCrashHandler(const char *path) {
    if (path) { strncpy(gCrashPath, path, sizeof(gCrashPath) - 1); }
    struct sigaction act;
    memset(&act, 0, sizeof(act));
    act.sa_sigaction = crashHandler;
    act.sa_flags = SA_SIGINFO;
    sigemptyset(&act.sa_mask);
    int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGFPE, SIGTRAP};
    for (int s : sigs) sigaction(s, &act, nullptr);
}
void FDMarkLastAction(const char *action) {
    if (action) { strncpy(gLastAction, action, sizeof(gLastAction) - 1); gLastAction[sizeof(gLastAction)-1]=0; }
}

namespace lt = libtorrent;

namespace {

std::string toStd(NSString *s) { return s ? std::string(s.UTF8String) : std::string(); }
NSString *toNS(std::string const &s) { return [NSString stringWithUTF8String:s.c_str()] ?: @""; }

std::vector<char> readFile(std::string const &path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return {};
    return std::vector<char>(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

void writeFile(std::string const &path, std::vector<char> const &data) {
    // 原子写：先写临时文件再 rename，避免崩溃/并发时 resume 文件写一半损坏
    std::string tmp = path + ".tmp";
    {
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        if (!out) return;
        out.write(data.data(), (std::streamsize)data.size());
        out.flush();
        if (!out) { std::remove(tmp.c_str()); return; }
    }
    std::rename(tmp.c_str(), path.c_str());
}

} // namespace

@implementation TorrentBridge {
    std::unique_ptr<lt::session> _session;
    std::map<std::string, lt::torrent_handle> _handles;      // infohash hex -> handle
    std::map<std::string, std::string> _resumePaths;         // infohash hex -> resume file
    std::string _statePath;
    std::map<std::string, int> _pollCounts;
    std::set<std::string> _prioritized;
    std::mutex _mutex;
}

+ (instancetype)shared {
    static TorrentBridge *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[TorrentBridge alloc] init]; });
    return instance;
}

- (void)startWithStateDir:(NSString *)stateDir {
    std::lock_guard<std::mutex> lock(_mutex);
    if (_session) return;
    _statePath = toStd(stateDir) + "/libtorrent-session.state";

    lt::settings_pack pack;
    using sp = lt::settings_pack;
    pack.set_str(sp::user_agent, "FastDownload/1.3.0 libtorrent/2.0.11");
    pack.set_str(sp::peer_fingerprint, "-FD1300-");
    pack.set_int(sp::alert_mask, lt::alert_category::error | lt::alert_category::status
                                     | lt::alert_category::storage);
    // 找 peer / 连接加速：连接数和连接速度拉高（对照 libtorrent 官方调优文档）
    pack.set_int(sp::connections_limit, 200); // 1.10.7: 500连接在iOS易OOM/抖动，200足够
    pack.set_int(sp::connection_speed, 30); // 1.10.9: 连接太快 churn 大，慢速节点不断进出致速度抖
    pack.set_int(sp::torrent_connect_boost, 30);
    pack.set_int(sp::max_peerlist_size, 2000);
    pack.set_int(sp::peer_connect_timeout, 15);
    pack.set_int(sp::request_timeout, 30); // 慢节点请求早超时换节点，旧值60秒拖住分片
    pack.set_int(sp::peer_timeout, 60);    // 死连接早释放名额，旧值120秒占着连接数
    pack.set_int(sp::inactivity_timeout, 120);
    pack.set_int(sp::handshake_timeout, 10);
    pack.set_int(sp::max_out_request_queue, 300);
    pack.set_int(sp::max_allowed_in_request_queue, 200);
    pack.set_int(sp::active_downloads, 3);
    pack.set_int(sp::active_seeds, 3);
    pack.set_int(sp::active_limit, 5);
    pack.set_int(sp::unchoke_slots_limit, 12);
    // 1.10.9 速度稳定：按上传速率开名额（互惠换下载名额）、做种优先快节点、
    // TCP/uTP 不互相节流（uTP 延迟拥塞控制在忙碌 WiFi 上锯齿掉速）、
    // 优先补完已开始的分片（少留半成品分片等慢节点）
    pack.set_int(sp::choking_algorithm, sp::rate_based_choker);
    pack.set_int(sp::seed_choking_algorithm, sp::fastest_upload);
    pack.set_int(sp::mixed_mode_algorithm, sp::prefer_tcp);
    pack.set_bool(sp::prioritize_partial_pieces, true);
    pack.set_int(sp::suggest_mode, sp::suggest_read_cache);
    pack.set_bool(sp::enable_dht, true);
    pack.set_bool(sp::enable_lsd, true);
    pack.set_bool(sp::enable_upnp, true);
    pack.set_bool(sp::enable_natpmp, true);
    pack.set_bool(sp::enable_incoming_tcp, true);
    pack.set_bool(sp::enable_outgoing_tcp, true);
    pack.set_bool(sp::enable_incoming_utp, true);
    pack.set_bool(sp::enable_outgoing_utp, true);
    // MSE/PE 加密：允许明文和加密，优先加密（很多 peer 只接受加密连接）
    pack.set_int(sp::out_enc_policy, sp::pe_enabled);
    pack.set_int(sp::in_enc_policy, sp::pe_enabled);
    pack.set_int(sp::allowed_enc_level, sp::pe_both);
    pack.set_bool(sp::prefer_rc4, true);
    pack.set_str(sp::dht_bootstrap_nodes,
                 "router.bittorrent.com:6881,dht.transmissionbt.com:6881,"
                 "router.utorrent.com:6881,dht.libtorrent.org:25401");
    pack.set_int(sp::checking_mem_usage, 128);
    pack.set_bool(sp::prefer_udp_trackers, true);
    pack.set_int(sp::num_want, 100); // Tracker 一次返回太多慢节点，连接 churn
    pack.set_int(sp::max_queued_disk_bytes, 16 * 1024 * 1024);
    pack.set_int(sp::send_buffer_watermark, 512 * 1024);
    pack.set_int(sp::send_buffer_low_watermark, 128 * 1024);
    pack.set_int(sp::aio_threads, 4);
    pack.set_int(sp::hashing_threads, 2);
    pack.set_int(sp::read_cache_line_size, 32);
    pack.set_int(sp::write_cache_line_size, 32);
    pack.set_int(sp::request_queue_time, 2);
    pack.set_int(sp::whole_pieces_threshold, 5); // 整片请求门槛低些，慢节点不整片拖住
    pack.set_int(sp::file_pool_size, 40);
    pack.set_bool(sp::announce_to_all_trackers, false); // 92 tracker全announce=风暴
    pack.set_bool(sp::announce_to_all_tiers, false);
    pack.set_bool(sp::apply_ip_filter_to_trackers, false);

    lt::session_params params;
    // 恢复 DHT 路由表等状态，下次打开找 peer 快很多
    auto saved = readFile(_statePath);
    if (!saved.empty()) {
        try {
            params = lt::read_session_params(lt::span<char const>(saved.data(), saved.size()));
        } catch (...) {
            params = lt::session_params();
        }
    }
    params.settings = pack;
    _session = std::make_unique<lt::session>(params);
}

- (void)saveStateLocked {
    if (!_session || _statePath.empty()) return;
    auto buf = lt::write_session_params_buf(
        _session->session_state(lt::session_handle::save_dht_state));
    writeFile(_statePath, buf);
}

- (void)saveState {
    std::lock_guard<std::mutex> lock(_mutex);
    [self saveStateLocked];
}

/// 处理 alert：保存 resume 数据、完成时存状态
- (void)drainAlertsLocked {
    if (!_session) return;
    std::vector<lt::alert *> alerts;
    _session->pop_alerts(&alerts);
    for (lt::alert *a : alerts) {
        if (auto *rd = lt::alert_cast<lt::save_resume_data_alert>(a)) {
            auto hash = lt::aux::to_hex(rd->params.info_hashes.get_best());
            auto it = _resumePaths.find(hash);
            if (it != _resumePaths.end()) {
                writeFile(it->second, lt::write_resume_data_buf(rd->params));
            }
        } else if (lt::alert_cast<lt::torrent_finished_alert>(a)) {
            [self saveStateLocked];
        }
    }
}

- (NSString *)addMagnet:(NSString *)magnet
               savePath:(NSString *)savePath
             resumePath:(NSString *)resumePath
                  error:(NSString **)error {
    std::lock_guard<std::mutex> lock(_mutex);
    if (!_session) {
        if (error) *error = @"磁力引擎未启动";
        return nil;
    }
    lt::error_code ec;
    lt::add_torrent_params atp = lt::parse_magnet_uri(toStd(magnet), ec);
    if (ec) {
        if (error) *error = toNS(ec.message());
        return nil;
    }
    std::string hash = lt::aux::to_hex(atp.info_hashes.get_best());
    if (_handles.count(hash)) return toNS(hash);

    // 断点续传：有 resume 数据就恢复 piece 进度
    auto resumeData = readFile(toStd(resumePath));
    if (!resumeData.empty()) {
        lt::error_code rec;
        lt::add_torrent_params resumed = lt::read_resume_data(
            lt::span<char const>(resumeData.data(), resumeData.size()), rec);
        if (!rec && resumed.info_hashes == atp.info_hashes) {
            // 保留磁力里的 tracker/web seed，合并 resume 进度
            for (auto const &tr : atp.trackers) resumed.trackers.push_back(tr);
            for (auto const &ws : atp.url_seeds) resumed.url_seeds.push_back(ws);
            atp = resumed;
        }
    }
    atp.save_path = toStd(savePath);
    atp.flags &= ~lt::torrent_flags::paused;
    atp.flags |= lt::torrent_flags::auto_managed;
    // 1.10.7: 不再 sequential_download（顺序下载只请求下几片，速度抖动/被choke）；
    // 改为 metadata 到达后给首尾片高优先级，兼顾边下边看与群速度稳定
    // BEP19 web seed：种子/magnet 里的直链源 libtorrent 会自动用 HTTP 拉数据
    lt::torrent_handle handle = _session->add_torrent(atp, ec);
    if (ec) {
        if (error) *error = toNS(ec.message());
        return nil;
    }
    handle.set_max_connections(120); // 单任务连接上限，双任务不互相抢满200
    handle.set_max_uploads(12);
    _handles[hash] = handle;
    _resumePaths[hash] = toStd(resumePath);
    return toNS(hash);
}

- (NSDictionary<NSString *, id> *)statusForHash:(NSString *)hash {
    std::lock_guard<std::mutex> lock(_mutex);
    [self drainAlertsLocked];
    auto it = _handles.find(toStd(hash));
    if (it == _handles.end() || !it->second.is_valid()) return nil;
    lt::torrent_status st;
    try { st = it->second.status(
        lt::torrent_handle::query_name | lt::torrent_handle::query_save_path); } catch (...) { return nil; }
    NSString *state = @"下载中";
    switch (st.state) {
        case lt::torrent_status::checking_files: state = @"校验文件"; break;
        case lt::torrent_status::downloading_metadata: state = @"获取种子信息"; break;
        case lt::torrent_status::downloading: state = @"下载中"; break;
        case lt::torrent_status::finished: state = @"已完成"; break;
        case lt::torrent_status::seeding: state = @"做种中"; break;
        case lt::torrent_status::checking_resume_data: state = @"恢复进度"; break;
        default: break;
    }
    if (st.paused && !st.is_finished) state = @"已暂停";
    // 首尾片高优先级（边下边看需要文件头，MKV索引常在尾部）
    std::string hashKey = toStd(hash);
    if (st.has_metadata && !_prioritized.count(hashKey)) {
        _prioritized.insert(hashKey);
        if (auto ti = it->second.torrent_file()) {
            int np = ti->num_pieces();
            for (int i = 0; i < np && i < 32; ++i)
                it->second.piece_priority(lt::piece_index_t(i), lt::top_priority);
            for (int i = np > 8 ? np - 8 : 0; i < np; ++i)
                it->second.piece_priority(lt::piece_index_t(i), lt::top_priority);
        }
    }
    // 周期性保存 resume 数据（每任务30秒一次，原全局计数器双任务时5秒一次写盘）
    if (!st.is_finished && ++_pollCounts[hashKey] % 30 == 0) it->second.save_resume_data();
    // 种子/连接明细（1.10.9）：逐连接统计，分析速度为什么抖
    int activePeers = 0, chokedPeers = 0, utpPeers = 0, encryptedPeers = 0, webSeeds = 0;
    int connectingPeers = 0, snubbedPeers = 0;
    std::vector<int> peerRates;
    try {
        std::vector<lt::peer_info> infos;
        it->second.get_peer_info(infos);
        for (auto const &pi : infos) {
            if (pi.payload_down_speed > 0) { activePeers++; peerRates.push_back(pi.payload_down_speed); }
            if (pi.flags & lt::peer_info::remote_choked) chokedPeers++;
            if (pi.flags & lt::peer_info::utp_socket) utpPeers++;
            if ((pi.flags & lt::peer_info::rc4_encrypted) ||
                (pi.flags & lt::peer_info::plaintext_encrypted)) encryptedPeers++;
            if (pi.flags & lt::peer_info::connecting) connectingPeers++;
            if (pi.flags & lt::peer_info::snubbed) snubbedPeers++;
            if ((pi.connection_type & lt::peer_info::web_seed) ||
                (pi.connection_type & lt::peer_info::http_seed)) webSeeds++;
        }
    } catch (...) {}
    std::sort(peerRates.begin(), peerRates.end(), std::greater<int>());
    long long top5 = 0;
    for (size_t i = 0; i < peerRates.size() && i < 5; ++i) top5 += peerRates[i];
    int piecesTotal = 0;
    if (auto ti = it->second.torrent_file()) piecesTotal = ti->num_pieces();
    return @{
        @"name": toNS(st.name),
        @"total": @(st.total_wanted),
        @"done": @(st.total_wanted_done),
        @"downRate": @(st.download_rate),
        @"upRate": @(st.upload_rate),
        @"payloadDownRate": @(st.download_payload_rate),
        @"payloadUpRate": @(st.upload_payload_rate),
        @"totalUploaded": @(st.total_payload_upload),
        @"peers": @(st.num_peers),
        @"seeds": @(st.num_seeds),
        @"knownSeeds": @(st.num_complete),
        @"knownPeers": @(st.num_incomplete),
        @"listSeeds": @(st.list_seeds),
        @"listPeers": @(st.list_peers),
        @"connectCandidates": @(st.connect_candidates),
        @"activePeers": @(activePeers),
        @"chokedPeers": @(chokedPeers),
        @"utpPeers": @(utpPeers),
        @"encryptedPeers": @(encryptedPeers),
        @"webSeeds": @(webSeeds),
        @"connectingPeers": @(connectingPeers),
        @"snubbedPeers": @(snubbedPeers),
        @"availability": @(st.distributed_copies),
        @"piecesHave": @(st.num_pieces),
        @"piecesTotal": @(piecesTotal),
        @"topPeerRate": @(peerRates.empty() ? 0 : peerRates[0]),
        @"top5Rate": @((long long)top5),
        @"progress": @(st.progress),
        @"state": state,
        @"finished": @(st.is_finished),
        @"hasMetadata": @(st.has_metadata),
        @"error": st.errc ? toNS(st.errc.message()) : @"",
    };
}

- (NSArray<NSDictionary<NSString *, id> *> *)filesForHash:(NSString *)hash {
    std::lock_guard<std::mutex> lock(_mutex);
    auto it = _handles.find(toStd(hash));
    if (it == _handles.end() || !it->second.is_valid()) return @[];
    auto ti = it->second.torrent_file();
    if (!ti) return @[];
    lt::file_storage const &fs = ti->files();
    std::vector<std::int64_t> progress;
    it->second.file_progress(progress, lt::torrent_handle::piece_granularity);
    NSMutableArray *result = [NSMutableArray array];
    for (lt::file_index_t i(0); i < fs.end_file(); ++i) {
        int idx = static_cast<int>(i);
        std::int64_t done = idx < (int)progress.size() ? progress[idx] : 0;
        std::int64_t size = fs.file_size(i);
        if (done > size) done = size;
        [result addObject:@{@"name": toNS(fs.file_name(i).to_string()),
                            @"path": toNS(fs.file_path(i)),
                            @"size": @(size), @"done": @(done)}];
    }
    return result;
}

- (void)pauseHash:(NSString *)hash {
    std::lock_guard<std::mutex> lock(_mutex);
    auto it = _handles.find(toStd(hash));
    if (it == _handles.end()) return;
    it->second.save_resume_data();
    it->second.pause();
    [self drainAlertsLocked];
}

- (void)resumeHash:(NSString *)hash {
    std::lock_guard<std::mutex> lock(_mutex);
    auto it = _handles.find(toStd(hash));
    if (it != _handles.end()) it->second.resume();
}

- (void)removeHash:(NSString *)hash deleteFiles:(BOOL)deleteFiles {
    std::lock_guard<std::mutex> lock(_mutex);
    auto it = _handles.find(toStd(hash));
    if (it == _handles.end() || !_session) return;
    lt::torrent_handle handle = it->second;
    _handles.erase(it);
    _resumePaths.erase(toStd(hash));
    _pollCounts.erase(toStd(hash));
    _prioritized.erase(toStd(hash));
    if (!deleteFiles) handle.save_resume_data();
    _session->remove_torrent(handle,
                             deleteFiles ? lt::session::delete_files : lt::remove_flags_t{});
    [self saveStateLocked];
}

@end
