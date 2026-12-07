# LukMusic

<img src="assets/branding/lukmusic/app-icon.png" width="96" alt="LukMusic">

[简体中文](README.md) | English

A Flutter music player for Windows and Android, with support for QQ Music, NetEase Cloud Music, KuGou Music, local music, platform playlists, floating lyrics, and audio effects.

[Download](https://github.com/sun-dove/lukmusic/releases)

## Build

Use Flutter 3.47.5. Windows builds require the Visual Studio C++ toolchain. Android builds require JDK 17 and the Android SDK. The application entry point is `lib/main_video.dart`, and its version is defined in `lukmusic-version.json`.

Before building for Android, set the `VIDEO_MUSIC_SIGNING_PROPERTIES` environment variable to the path of a signing configuration file outside the repository. The file must contain `storeFile`, `storePassword`, `keyAlias`, and `keyPassword`. Use a PKCS12 keystore and the original signing key when updating an existing installation.

Complete the native setup to include all audio effects and create an Android package with a single bundled font. Run the Android build command in the isolated project copy created during setup. The detailed instructions are available in Chinese. [Native setup and packaging](native/ik_spatial/README.md)

Prepare the dependencies and build options for the current interface in PowerShell.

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

This project is based on Mconnect, and its code is licensed under the MIT License. Third-party fonts, icons, audio effects, and native dependencies are covered by their respective licenses and notices. [LICENSE](LICENSE) · [NOTICE](NOTICE.md)
