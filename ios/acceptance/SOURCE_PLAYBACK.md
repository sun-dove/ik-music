# 三端单音源播放验收

`source_playback_host.dart` 是独立的正式验收入口，适用于 Windows、Android 和 iOS。它不启动产品主页、不打开 Hive、不读取保存的账号或音源设置；仅使用本机注入的候选、真实歌曲样本、正式音源沙箱和真实音频后端。

## 验收输入

构建 target 为 `ios/acceptance/source_playback_host.dart`。公共源码和公共构建不得包含私人脚本。完成基础包构建后，在本机把以下文件注入 Flutter 资源，再进行原有签名和覆盖安装：

- `assets/bundled-sources/manifest.json` 及其 `scripts/` 内容：沿用包内音源正式清单与原始完整性验证。
- `assets/source-acceptance/samples.json`：本次完整候选摘要集合及真实歌曲样本。

Windows 资源位于 `data/flutter_assets`；Android 位于 APK 的 `assets/flutter_assets`；iOS 位于 `Payload/LukMusic.app/Frameworks/App.framework/flutter_assets`。APK 的修改必须发生在重新 zipalign、原证书签名之前；iOS 修改必须发生在原签名流程之前。验收后需覆盖安装正式产品入口的产物，保留原数据身份。

样本 JSON 的字段如下。不要把私人脚本、完整解析地址、Cookie 或登录凭据放进样本文件：

| 字段 | 约束 |
| --- | --- |
| `schemaVersion` | 固定为 `1` |
| `runId` | 本次验收身份，只含英文字母、数字、点、下划线、连字符，最长 96 字符 |
| `expectedSourceHashes` | 本次完整候选的原始 SHA256 数组，64 位小写十六进制；不能重复，必须与音源清单完全相等 |
| `songs` | 真实歌曲数组；每项必须提供下表字段 |

| 歌曲字段 | 约束 |
| --- | --- |
| `sampleId` | 与 `runId` 相同字符约束，在样本中唯一 |
| `platform` | `tx`、`wy` 或 `kg` |
| `id` | 真实 QQ songmid、网易歌曲 ID 或酷狗 hash |
| `name` | 真实歌曲名 |
| `artists` | 非空数组，各项包含字符串 `id` 和非空字符串 `name`；未知歌手 ID 可以是空字符串 |
| `durationMs` | 真实曲目时长，正整数毫秒 |
| `albumId`、`albumName` | 可选的真实专辑 ID 和名称 |

每个音源声明的平台都运行该平台的全部输入样本。选用的音质按 `128k`、`320k`、`flac`、`flac24bit` 顺序取首个声明值，并在每条报告中记录；这不是全音质覆盖。缺少某个平台样本会明确失败。完整候选检查先于脚本执行，不允许仅把成功候选作为“全部候选”报告。

Windows 默认使用程序旁的 `data/lx-host/LukMusicSourceHost.exe`。独立运行目录缺少宿主时，可以通过构建参数 `--dart-define=LUKMUSIC_SOURCE_HOST_PATH=<已核对宿主绝对路径>` 指定相同版本的正式沙箱宿主，不执行任意下载脚本。

## 执行和报告

入口首帧后自动依次验收，不需要操作产品设置。保持设备前台、允许正常音频输出。每个样本会以应用音量 0.5 播放约 1.5 秒、暂停约 0.8 秒，再继续约 1.5 秒；系统音量保持设备当前设置。内置音效、后台与锁屏行为不属于此门。

每个候选先验证长度、原始 SHA256、严格 UTF-8 及脚本头；目录明确受限的相同正文仍记录为受限，不执行初始化。其余候选使用当前平台真实沙箱初始化，再直接调用该候选的 `resolve`。QQ／酷狗复用正式元数据类与取消回调，使用访客状态。这里没有备用候选，也没有官方回退。

媒体校验只接受现有 HTTPS／公网 DNS 边界；按同样边界逐跳处理最多五次重定向，最多读取 8192 字节识别音频容器。未知容器、HTTP 媒体或网页／错误体均不能算通过。随后由正式音频后端加载，检查原生就绪、正时长、样本时长误差不超过 5%（最少容许 3 秒）、当前媒体身份、位置推进、暂停稳定及继续推进。没有进行全曲下载或全曲播放。

标准输出使用 `LUKMUSIC_SOURCE_PLAYBACK_START`、`ENTRY`、`SUMMARY`；终态 `GATE=COMPLETE` 仅表示候选覆盖完整，绝不表示所有源通过。JSON 报告包含同样的安全字段：

- iOS：应用 Documents 下 `lukmusic-source-acceptance/<runId>-ios.json`，可沿现有 USB 文档访问流程读取。
- Android：应用专属外部 files 目录下同名子目录和 `<runId>-android.json`。
- Windows：用户 Documents 下同名子目录和 `<runId>-windows.json`。

报告区分 `integrity`、`initialization`、`resolution`、`audioLoad`、媒体身份与控制结果。`transportPassed` 只能说明这次样本的单源取流、容器、时长及播放控制通过。`nativePcmEvidence` 和 `humanListening` 保持 `unknown`：容器签名、播放器状态和时间推进都不能替代真实 PCM 输出或人工听感。真实有声必须另留设备、样本和听感证据。上游当次通过也不保证所有曲目或未来仍可用。

## 确定性门

`source_playback_gate_test.dart` 是正式验收源码，验证完整候选集合、缺失样本、逐项报告、目录限制、同候选绑定、失败不回退、报告不泄漏 URL／脚本，以及不能把传输通过升级成 PCM／听感证据。运行：

```powershell
flutter test --no-pub ios/acceptance/source_playback_gate_test.dart
```

这些确定性用例不连接外部音源、不运行私人脚本，不能替代三端真实设备报告。设备验收生成的本轮 JSON、安装用候选和临时包由执行方确认结果并归档必要正式证据后清理；不得删除用户原有数据。

## 2026-12-09：MP4 音频识别缺陷票据

Android 的 `sources-0.6.6-18-20261209-diag2` 完整报告中，轻量音源的 QQ 样本返回 `mp42` 主品牌、`M4A ` 兼容品牌，且已有音轨、没有视频轨的前缀诊断；旧验收仅识别 `M4A `/`M4B ` 主品牌，因此把该项记为未知容器。现有报告未保存原字节或完整盒结构，确定性复现使用这些实际诊断字段构造的派生样例，不能称为原始媒体样本。

本修复仅扩展独立验收的 `sourcePlaybackAudioContainer`，直接调用方只有 `source_playback_host.dart` 的媒体探测、`sourcePlaybackMediaHeader` 和本目录验收门；三端共用此入口。正式播放、用户设置、既有公开产品契约和 HTTPS／公网 DNS 规则均不变。继续维护的授权已覆盖该缺陷，主任务已确认本次窄修范围。

新增场景要求主品牌为 `mp42`，完整 `ftyp` 带 `M4A ` 兼容品牌，并在最多 8192 字节内逐层校验完整的 `moov/trak/mdia/hdlr` 元数据。每条轨道必须有唯一音频 handler；视频、未知 handler、缺失 handler、重复结构、损坏或截断元数据均拒绝。媒体载荷 `mdat` 可以超出前缀，但它前面的元数据必须完整。旧 `M4A `/`M4B ` 识别保留原行为。容器识别通过后仍须通过原生加载、媒体身份、时长、暂停和恢复门，不能自动推定有声。

回滚仅撤回这一分支和对应验收用例，不修改候选脚本、既有报告或正式产品数据。修复后需重新构建独立验收包，保留原报告，以新运行身份复验实际媒体；若真实元数据超出前缀或原生后端失败，该项仍应如实失败。
