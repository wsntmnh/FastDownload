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

#include <fstream>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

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
    std::ofstream out(path, std::ios::binary | std::ios::trunc);
    if (out) out.write(data.data(), (std::streamsize)data.size());
}

} // namespace

@implementation TorrentBridge {
    std::unique_ptr<lt::session> _session;
    std::map<std::string, lt::torrent_handle> _handles;      // infohash hex -> handle
    std::map<std::string, std::string> _resumePaths;         // infohash hex -> resume file
    std::string _statePath;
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
    pack.set_int(sp::connections_limit, 500);
    pack.set_int(sp::connection_speed, 200);
    pack.set_int(sp::torrent_connect_boost, 200);
    pack.set_int(sp::max_peerlist_size, 8000);
    pack.set_int(sp::peer_connect_timeout, 15);
    pack.set_int(sp::request_timeout, 60);
    pack.set_int(sp::peer_timeout, 120);
    pack.set_int(sp::max_out_request_queue, 1500);
    pack.set_int(sp::max_allowed_in_request_queue, 2000);
    pack.set_int(sp::active_downloads, 10);
    pack.set_int(sp::active_seeds, 10);
    pack.set_int(sp::active_limit, 20);
    pack.set_int(sp::unchoke_slots_limit, 20);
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
    pack.set_int(sp::checking_mem_usage, 512);
    pack.set_bool(sp::prefer_udp_trackers, true);
    pack.set_int(sp::num_want, 500);
    pack.set_int(sp::max_queued_disk_bytes, 64 * 1024 * 1024);
    pack.set_int(sp::send_buffer_watermark, 1024 * 1024);
    pack.set_int(sp::whole_pieces_threshold, 20);
    pack.set_int(sp::file_pool_size, 100);
    pack.set_bool(sp::announce_to_all_trackers, true);
    pack.set_bool(sp::announce_to_all_tiers, true);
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
    atp.flags |= lt::torrent_flags::sequential_download;
    // BEP19 web seed：种子/magnet 里的直链源 libtorrent 会自动用 HTTP 拉数据
    lt::torrent_handle handle = _session->add_torrent(atp, ec);
    if (ec) {
        if (error) *error = toNS(ec.message());
        return nil;
    }
    _handles[hash] = handle;
    _resumePaths[hash] = toStd(resumePath);
    return toNS(hash);
}

- (NSDictionary<NSString *, id> *)statusForHash:(NSString *)hash {
    std::lock_guard<std::mutex> lock(_mutex);
    [self drainAlertsLocked];
    auto it = _handles.find(toStd(hash));
    if (it == _handles.end() || !it->second.is_valid()) return nil;
    lt::torrent_status st = it->second.status(
        lt::torrent_handle::query_name | lt::torrent_handle::query_save_path);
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
    // 周期性保存 resume 数据，杀进程也能续
    static int counter = 0;
    if (++counter % 10 == 0) it->second.save_resume_data();
    return @{
        @"name": toNS(st.name),
        @"total": @(st.total_wanted),
        @"done": @(st.total_wanted_done),
        @"downRate": @(st.download_rate),
        @"upRate": @(st.upload_rate),
        @"peers": @(st.num_peers),
        @"seeds": @(st.num_seeds),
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
    it->second.save_resume_data();
    [self drainAlertsLocked];
    _session->remove_torrent(it->second,
                             deleteFiles ? lt::session::delete_files : lt::remove_flags_t{});
    _handles.erase(it);
    _resumePaths.erase(toStd(hash));
    [self saveStateLocked];
}

@end
