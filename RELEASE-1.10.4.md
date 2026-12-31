# 极速下载 1.10.4 build 51

- 根因：App 未在 Info.plist 声明字幕类型，SwiftUI fileImporter 用 UTType(filenameExtension:) 动态类型，与 .srt 实际系统类型（归 nPlayer 等 App 导出）不匹配，选择器里点选无反应、回调不触发；成功/失败 alert 在选择器消失动画中设置会被吞。
- 修复：Info.plist 声明 srt/ass/ssa/vtt/sub/sbv/ttml/dfxp/smi/sami/mpl 导入类型 + 文档类型；改 UIKit UIDocumentPickerViewController（UTType.data 全选、asCopy 系统复制进沙盒，iCloud 文件由系统下载）；选择器关完再加载/弹窗；VLC 加字幕轨后显式选中新轨并重试确认。
- 同时修复右边上下滑音量没反应：原每次新建未挂入层级的 MPVolumeView 设滑杆无效；改常驻隐藏 MPVolumeView（不拦截触摸）设系统音量，读 AVAudioSession.outputVolume，左亮度/右音量共享手势、设置面板 simultaneousGesture 不拦截，百分比提示显示目标值。
- 画中画：nPlayer 闭源无公开 PiP 实现；libVLC 原生 PiP（VLCPictureInPictureDrawable）只在 libVLC 4.0，MobileVLCKit 3.7 无此接口，截图桥是唯一路线（成熟实现同此）。旧桥 PiP 启动后才喂帧、无 controlTimebase、PTS 脱节。改持续预喂帧、timebase 同步主机时钟、PTS 用主机时钟、启动前喂帧、双文件交替防读半帧。
