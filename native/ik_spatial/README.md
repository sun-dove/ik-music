# 音频构建与重新链接

原始数据由 Bill Gardner 和 Keith Martin（MIT Media Lab，1994）测量；`data/MIT-KEMAR-LICENSE`保留官方许可原文，要求研究/商业应用署名。 固定原始数据保存在 `data/mit-kemar-diffuse.zip`，生成器 `generate_hrtf.py` 校验摘要并生成 `ik_hrtf_data.h`。脉冲样本和 FFTConvolver 的许可保存在 `../ik_impulse/NOTICE.md` 及 `../ik_impulse/fftconvolver/COPYING.txt`。

## Windows 音频库

在仓库根目录的 Ubuntu 24.04 或 WSL 环境执行。

```sh
sudo apt-get update
sudo apt-get install -y --no-install-recommends build-essential patch xz-utils python3 ca-certificates gcc-mingw-w64-x86-64-posix g++-mingw-w64-x86-64-posix meson ninja-build pkg-config nasm autoconf automake libtool
python3 native/ik_spatial/download_sources.py --directory "$PWD/build/audio-upstream"
bash native/ik_spatial/build_windows.sh "$PWD/build/audio-spatial" "$PWD/build/audio-upstream"
bash native/ik_impulse/build_windows.sh "$PWD/build/audio-impulse" "$PWD/build/audio-spatial"
```

产物为 `build/audio-impulse/mpv/libmpv-2.dll`，许可集合为同次构建的 `build/audio-impulse/licenses`。mpv 固定提交为 `652a1dd907`，使用 FFmpeg 6.0、FreeType 2.13.2、FriBidi 1.0.13、HarfBuzz 8.3.0 和 libass 0.17.1。源地址与 SHA-256 保存在 `download_sources.py`，编译与链接参数保存在两份 `build_windows.sh`。

分发该 DLL 时，将同次 `licenses` 目录和可重建的对应源归档一起提供。源归档应包含 `build/audio-upstream` 的固定上游源包、`native/` 的修改源码与构建脚本、`LICENSE` 和 `NOTICE.md`，命名为 `LukMusic-audio-sources.tar.gz`。可修改源码后执行相同命令重建，将新的 `libmpv-2.dll` 放到应用 EXE 同目录完成替换。

## Windows 宿主与打包

在 PowerShell 中生成音源宿主，将输出目录全部文件复制到应用的 `data/lx-host`。

```powershell
./scripts/build_windows_lx_host.ps1 -OutputDirectory build/lx-host -DependencyDirectory build/windows-dependencies -OutputName LukMusicSourceHost.exe
```

将上述音频 DLL 放到 `build/windows/x64/runner/Release`，用 `scripts/copy_ik_audio_licenses.ps1` 的 `LicenseDirectory`、`BundleDirectory`、`SpatialAudioSha256` 参数复制同次构建许可，并将根目录 `LICENSE`、`NOTICE.md` 一同放入发行目录。将 `scripts/ik_install_migration.ps1` 复制为随包工具 `LukMusic-install-migration.ps1`。将 `windows/runner/resources/lukmusic.ico` 复制为发行目录中的 `lukmusic.ico`，供安装器快捷方式使用。

VPF 兼容入口还需构建 worker 并放在 EXE 同目录。以下命令在 Visual Studio Developer PowerShell 中执行，所用环境变量由 Visual Studio 提供。

```powershell
./native/ik_impulse/windows/build_kugou_worker.ps1 -MsvcRoot $env:VCToolsInstallDir -SdkRoot $env:WindowsSdkDir -SdkVersion $env:WindowsSDKVersion.TrimEnd('\') -OutputDirectory build/audio-worker -OutputName lukmusic_audio_worker.exe
```

worker 使用用户本机安装的兼容酷狗引擎。安装器由 Inno Setup 编译 `installer/yueyin.iss`，使用 `/DMyAppSourceDir=发行目录` 指定完整文件目录。

## Android 音效与字体

在根目录完成 `flutter pub get` 后准备隔离副本，其中 `FLUTTER_ROOT` 指向 Flutter SDK。

```powershell
$androidBuild = Join-Path (Get-Location) 'build/android-release'
./scripts/prepare_ik_build.ps1 -FlutterSdk $env:FLUTTER_ROOT -Platform android -OutputDirectory $androidBuild -EnableSpatialAudio
python native/ik_impulse/prepare_android.py --package-dir (Join-Path $androidBuild '.ik-packages/just_audio')
```

在副本 `pubspec.yaml` 中删除 `- path: assets/lyrics-fonts/` 及紧随其后的 `platforms: [android]`，保留苹方资源。随后进入副本执行 `flutter pub get --offline` 和根 README 的 Android 构建命令，其中 `IK_SINGLE_FONT_PREVIEW=true` 启用单字体界面。Android JNI 与 Media3 节点由两个准备脚本接入，版本依赖保存在 `pubspec.lock`。
