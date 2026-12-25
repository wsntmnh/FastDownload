# 极速下载 1.2.0 正式版 (build 3)

修复磁力任务 80 peer 但 0 KB/s 下不动：
- 处理 BEP6 have-all/have-none/allowed-fast/reject：做种 peer 不发 bitfield 时也能识别其数据并请求。
- 实现上传与 tit-for-tat choker：发 bitfield/have、回传对方请求的 piece、每 10 秒按贡献排名 unchoke 前 4 名 + 乐观 unchoke 轮换。
- 连接超时清理：半开 15 秒、无活动 120 秒、请求无响应 60 秒断开；总连接上限 60、半开上限 30，死连接不再占满槽位；失败 peer 180 秒后可重试。
- 界面 peer 数改为真实握手连接数，并显示可下载（未被 choke）数。
- choke/reject/请求超时（30 秒）时释放已请求块给别人下，不再永久卡住。
- rarest-first 选片 + 已开始 piece 优先补完 + endgame 重复请求取消慢块；请求管道随 peer 速度自适应 16-64。
- 握手完成后再发扩展握手/bitfield/interested，并校验 infohash；keepalive 保活。
- Tracker 更新为 ngosang trackers_best 最新列表，DHT 增加 bootstrap 节点。
- 未实现 MSE/PE 加密连接（成本高），只连明文 peer，加密-only peer 会被超时清理换掉。
