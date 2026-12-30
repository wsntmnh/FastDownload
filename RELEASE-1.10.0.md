# 极速下载 1.10.0 build 47

- 显示视频分辨率：文件详情每个视频旁、任务列表视频、播放页控制栏显示分辨率（如 3840×2160），读不到显示 --。
- 读取方式：mp4/mov 用 AVAsset 元数据，mkv/avi/mp4 解析文件头（PixelWidth/PixelHeight、tkhd、avih），带缓存，未下到文件头时每 5 秒重试。
