# 极速下载 1.3.0 正式版 (build 4)

磁力速度大改：自研引擎换成 libtorrent 官方引擎。
- 路线 A：在 GitHub Actions 里从官方仓库 arvidn/libtorrent 固定 tag v2.0.11（校验 commit 9d7443f）编译 iOS arm64 静态库，Boost 只用头文件；最小 ObjC++ 桥接层给 Swift 调用（scripts/build-libtorrent.sh 可复现，CI 缓存静态库）。没用任何第三方封装代码。
- 补齐自研引擎短板：MSE/PE 加密连接（优先加密、兼容明文）、uTP、DHT 路由表持久化（下次打开找 peer 快）、连接上限 500、连接速度 200、内置 ngosang trackers_all 前 92 个 Tracker 并全部 announce、断点续传 resume 数据、做种回传。
- 磁力转直链结论：磁力本身没有服务器文件，转直链本质是离线缓存服务器先下好再给 HTTP 直链，依赖对方服务器/会员；没有免费稳定的公开合规服务，不接来路不明的缓存站。已实现可行部分：种子自带 web seed 直链源（BEP19 url-list / magnet ws 参数）时 libtorrent 自动用 HTTP 拉数据；设置里加「磁力转直链」说明讲清原理和限制。
- 保留：剪贴板自动添加、迅雷链接、多 magnet 拆分、HTTP 多线程分片、文件列表。界面显示速度/peer/做种数。
- 真机速度需实测：种子热度、运营商对 BT 限制、NAT 都会影响；冷门种子仍可能慢。
