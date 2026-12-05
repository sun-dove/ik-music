# IK Music

基于 Flutter 的 Windows 与 Android 音乐播放器，支持 QQ 音乐、网易云音乐、酷狗音乐和本地音乐。

当前源码版本为 **0.6.2/build 13**，包含新版页面、歌词、音源与音效功能。新功能通过独立构建参数启用，具体步骤见开发指南。[开发指南](docs/交付文档/ik%20062%20使用与构建.md)

<img src="assets/branding/dj-music/source/windows/yangyin-256.png" width="100" alt="IK Music 图标">

## 功能

- 多平台歌曲搜索、推荐歌单与电台，支持平台账号和收藏同步。
- 音乐库包含喜欢的音乐、我的歌单、本地音乐、下载和智能歌单，并提供最近播放。
- Windows 自适应列表与播放页，Android 独立底部导航、唱片播放页和触控操作面板。
- 歌曲列表支持页内搜索、独立播放按钮和更多操作，新版安卓支持单击选中、双击播放。
- 完整歌词、单行悬浮歌词、平滑跟随、歌词偏移、字号与颜色调整，以及可选逐字渲染。
- 多音源管理、首选来源、失败后自动尝试备用来源、成功来源记忆和暂停续播。
- 均衡器、KEMAR HRTF 空间音效、脉冲音效和 WAV／IRS 导入。
- Windows 托盘、单实例唤醒、系统媒体控制、字体选择与导入。

## 下载与使用

已发布安装包可在 GitHub Releases 按系统和架构选择。Windows 完整解压后运行 `yueyin_music.exe`，Android 手机通常选择 `arm64-v8a`。源码分支与已发布安装包的版本可能不同。[下载页面](https://github.com/sun-dove/ik-music/releases)

在“设置 → 平台账号”连接音乐平台，在“设置 → 音源”查看、启用和管理来源。音源可用性及歌曲音质取决于平台返回的资源和账号权限。安卓悬浮歌词需要系统悬浮窗权限。

反馈问题时请附应用版本、设备系统、歌曲、音源名称、操作步骤和页面提示。账号 Cookie、访问令牌与签名口令应保存在本机。

## 开发

- IK Music 独立入口为 `lib/main_video.dart`，界面和兼容层位于 `lib/video_app/`。
- Windows 原生窗口位于 `windows/runner/`，音源宿主位于 `lib/video_app/windows/`。
- 原生音效位于 `native/ik_spatial/`、`native/ik_impulse/` 和 `native/ik_vpf/`。
- 独立版本源为 `ik-version.json`，通过 `scripts/sync_ik_version.ps1` 同步。
- 原 Mconnect 入口为 `lib/main.dart`，版本与构建配置单独维护。

开发指南包含依赖、构建参数、原生音效接线及 Android 字体精简方式。[开发指南](docs/交付文档/ik%20062%20使用与构建.md)

## 开源说明

IK Music 基于 Mconnect 修改与扩展，保留上游版权声明与 MIT 许可证。第三方组件、字体、图标和音效素材适用各自权利声明。[LICENSE](LICENSE) · [NOTICE](NOTICE.md)

仓库地址为 `sun-dove/ik-music`。[GitHub](https://github.com/sun-dove/ik-music)
