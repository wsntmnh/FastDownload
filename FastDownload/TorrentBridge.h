#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// libtorrent (官方 arvidn/libtorrent v2.0.11，CI 从源码编译) 的最小 ObjC 桥接。
/// Swift 只通过这个接口操作磁力任务，不直接碰 C++。
/// 崩溃记录（C 实现，信号处理里只用 open/write/backtrace_symbols_fd）
#ifdef __cplusplus
extern "C" {
#endif
void FDInstallCrashHandler(const char *path);
void FDMarkLastAction(const char *action);
#ifdef __cplusplus
}
#endif

@interface TorrentBridge : NSObject

+ (instancetype)shared;

/// stateDir: DHT 路由表/session 状态持久化目录
- (void)startWithStateDir:(NSString *)stateDir;

/// 添加磁力任务。resumePath 为断点续传数据文件（可不存在）。
/// 成功返回 infohash 十六进制字符串，失败返回 nil 并填 error。
- (nullable NSString *)addMagnet:(NSString *)magnet
                        savePath:(NSString *)savePath
                      resumePath:(NSString *)resumePath
                           error:(NSString *_Nullable *_Nullable)error;

/// 查询状态：name/total/done/downRate/upRate/peers/seeds/progress/state/finished/error
- (nullable NSDictionary<NSString *, id> *)statusForHash:(NSString *)hash;

/// 种子内每个文件：name/path/size/done，无元数据返回空数组
- (NSArray<NSDictionary<NSString *, id> *> *)filesForHash:(NSString *)hash;
- (void)pauseHash:(NSString *)hash;
- (void)resumeHash:(NSString *)hash;
/// 移除任务；deleteFiles=YES 时连同已下载文件一起删
- (void)removeHash:(NSString *)hash deleteFiles:(BOOL)deleteFiles;
/// 保存 session/DHT 状态（进后台时调用）
- (void)saveState;

@end

NS_ASSUME_NONNULL_END
