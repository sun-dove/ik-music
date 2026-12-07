# LukMusic

<img src="assets/branding/lukmusic/app-icon.png" width="96" alt="LukMusic">

简体中文 | [English](README.en.md)

基于 Flutter 的 Windows 与 Android 音乐播放器，支持 QQ 音乐、网易云音乐、酷狗音乐、本地音乐、平台歌单、悬浮歌词及音效。

[下载安装包](https://github.com/sun-dove/lukmusic/releases)

## 构建

使用 Flutter 3.47.5。Windows 需要 Visual Studio C++ 工具链，Android 需要 JDK 17 和 Android SDK。产品入口为 `lib/main_video.dart`，独立版本记录在 `lukmusic-version.json`。

Android 构建前，将环境变量 `VIDEO_MUSIC_SIGNING_PROPERTIES` 指向仓库外的签名配置，包含 `storeFile`、`storePassword`、`keyAlias` 和 `keyPassword`。密钥库使用 PKCS12 格式，覆盖安装时使用原签名。

完整音效及 Android 单字体包需要先完成原生准备，再在 Android 隔离副本中执行对应构建命令。[原生准备与打包](native/ik_spatial/README.md)

在 PowerShell 中准备依赖和当前界面的构建参数。

```powershell
$env:VIDEO_MUSIC_BUILD = '1'
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
flutter pub get --enforce-lockfile
./scripts/sync_ik_version.ps1 -Check
$version = Get-Content lukmusic-version.json -Raw | ConvertFrom-Json
$features = @(
  '--dart-define=IK_CLEAR_IMPULSE_PREVIEW=true',
  '--dart-define=IK_WORD_LYRICS_PREVIEW=true',
  '--dart-define=IK_COVER_THUMBNAIL_PREVIEW=true'
)
# Windows
flutter build windows --release --target lib/main_video.dart --build-name $version.version --build-number $version.build --dart-define=IK_WINDOWS_PAGE_PREVIEW=true @features
# Android arm64
flutter build apk --release --split-per-abi --target-platform android-arm64 --target lib/main_video.dart --build-name $version.version --build-number $version.build --dart-define=IK_ANDROID_PAGE_PREVIEW=true --dart-define=IK_SINGLE_FONT_PREVIEW=true --dart-define=IK_ANDROID_FONT_IMPORT=true @features
```

本项目基于 Mconnect，代码采用 MIT 许可。第三方字体、图标、音效与原生依赖适用各自声明。[LICENSE](LICENSE) · [NOTICE](NOTICE.md)
