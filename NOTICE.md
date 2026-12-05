# 来源与第三方声明

IK Music（此前名称乐音音乐、悦音音乐）基于 Mconnect 修改与扩展。

- 上游仓库：https://github.com/Hjdd14/Mconnect-Music_connect
- 对应上游提交：`9df0c0feeb148d65cebe51fea5fe8d4387e16dcc`
- 原版权声明与许可完整保留在 [LICENSE](LICENSE)。
- 新增音源运行时使用的 node-forge 1.3.1 采用其提供的 BSD 许可选项，pako 2.1.0 采用 MIT 许可；两者的完整许可分别保留在 assets/lx-runtime/forge-LICENSE 和 assets/lx-runtime/pako-LICENSE。
- 其他依赖适用各自许可证，依赖版本记录在 pubspec.lock。
- 经典流行、舞曲和爵士均衡器使用 AOSP `android-11.0.0_r1` 的 `EQNB_5BandSoftPresets` 分贝值。原版权声明及 Apache 2.0 许可证随包位于 `assets/audio-effects/AOSP-LICENSE`。[AOSP 原始预设](https://android.googlesource.com/platform/frameworks/av/+/refs/tags/android-11.0.0_r1/media/libeffects/lvm/wrapper/Bundle/EffectBundle.h)
- Windows独立音源宿主使用微软Microsoft.Web.WebView2 SDK 1.0.2903.40的Core、WinForms及x64 Loader组件，遵循微软SDK许可；构建时验证微软签名，完整Windows发行包随附该SDK的LICENSE.txt与NOTICE.txt。WebView2浏览器运行时不包含在悦音源码中。
- QQ 音乐、网易云音乐、酷狗音乐图标来自相应厂商官方 App Store 条目，仅用于标识接入平台。素材及商标归原权利人。来源与文件摘要见下表。
- 旧版音符飘带资源由用户提供。
- 当前应用图标由用户提供，运行所需图像保存在各平台资源目录及 assets/branding/dj-music/source/windows/yangyin-256.png。
- 0.6.0耳机3D空间化使用MIT KEMAR实测数据，署名与完整许可见native/ik_spatial/data/MIT-KEMAR-LICENSE。Android的Flutter许可集合保留该声明，Windows完整包另附全部音频依赖许可。
- Windows音频DLL由固定mpv、FFmpeg、FreeType、FriBidi、HarfBuzz、libass源码及本仓库HRTF修改构建。源版本、散列、构建参数在native/ik_spatial；完整发行附third-party-audio-licenses与同版本ik-audio-sources.tar.gz，可据此重建及替换DLL。不随产品捆绑FFmpeg命令行程序。
- 指定音源聚合仓库只以固定目录及SHA-256随包记录；第三方脚本在用户设备首次使用时从上游下载，仍遵守各脚本各自声明。本项目的MIT许可不扩展到第三方脚本或音乐资源。



Clear· 公开脉冲试听使用 KuGou Music 作者 Sakura 公开的同名 WAV 样本，按作者的明示授权署名转载和加工。共享卷积实现采用 HiFi-LoFi 的 MIT FFTConvolver，完整署名、样本授权原文与 MIT 许可随包位于 `assets/audio-effects/Clear-impulse-NOTICE` 和 `assets/audio-effects/FFTConvolver-LICENSE`。固定版本、核处理参数与可重建源码位于 `native/ik_impulse`。[样本仓库](https://github.com/Ssssakurrra/KuGou-viper--Sound-effect) [FFTConvolver](https://github.com/HiFi-LoFi/FFTConvolver)

## 平台图标来源

以下图标下载自厂商在中国区 App Store 发布的条目，原图保存在 `assets/platform-icons/`。

| 文件 | 发布者与应用条目 | SHA-256 |
| --- | --- | --- |
| qq-music.jpg | [Tencent Technology (Shenzhen) Company Limited](https://apps.apple.com/cn/app/id414603431) | `768b6fb8b36e0e64782c3b275ac3b6761cfe9ebfc54dc8ed586ed98c3c3431c1` |
| netease-music.jpg | [Hangzhou Netease Cloud Music Technology Co., Ltd.](https://apps.apple.com/cn/app/id590338362) | `e003afd6c851195bb09a8e7acb70ae006228c8f21ffa414ac36f8e626563fd2a` |
| kugou-music.jpg | [Guangzhou KuGou Technology CO., LTD](https://apps.apple.com/cn/app/id472208016) | `fc8119b4130614ae95debcec6ed0e104938c023537db7a39febd3773f40dbd3d` |

## 其他脉冲素材

内置脉冲素材的作品名称、作者、原始 URL 和 SHA-256 保存在 `native/ik_impulse/data/kugou/sources.json`。该清单记录作品来源，使用和再发布范围以各作品权利人的授权为准。卷积生成参数保存在 `native/ik_impulse/generate_presets.py`，原 Clear 样本授权与 FFTConvolver 许可见 `native/ik_impulse/NOTICE.md`。
