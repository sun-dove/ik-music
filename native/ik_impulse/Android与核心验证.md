# Clear 共享核心与 Android 验证

## 处理参数与生命周期

本实现以 `NOTICE.md` 所记固定 Clear 样本、FFTConvolver 版本、归一化和两采样率参数生成数据。`generate_clear.py` 需要 Python 与 NumPy。原始 WAV 的 SHA-256 在生成前核对，输出文件为 `ik_clear_data.h` 和 `data/clear-profile.json`。

`ik_impulse_create` 只接受 44100 或 48000，创建失败返回空指针。`configure` 与 `process` 成功返回 0，失败返回 -1。`process` 输入输出均为双声道交错 float，可原地处理，并支持任意帧数。所属适配器在处理线程串行调用配置、reset、处理，生命周期结束后再销毁，不能在并行回调仍使用时释放。

开启动作先保持原声并填入一个主峰时长的历史，随后 150 ms 交叉过渡。`transitioning` 覆盖整个预热和渐变期，有效状态与补偿在过渡结束时更新。关闭 150 ms 后逐样本恢复原输入。seek/reset 清历史、真实帧计数与尾音，保留已准备核和目标开关。

Android 的处理器由播放器控制侧创建，默认关闭时不准备核。开启时在控制侧准备 44.1 kHz 和 48 kHz 两个核心，音频处理阶段选择已准备的状态。播放器 release 返回后释放其所属实例，旧实例 reset 或 dispose 只清除自己的状态。

Android 支持单声道、双声道 PCM16，并输出双声道。其他格式让 Media3 原样旁路，报告 `format_unsupported`。关闭请求可在该格式下直接确认旁路。EOF 补入 `IR长度 - 1` 帧零输入，并通过 `getOutput` 完整排尾。默认和关闭后不会排卷积尾。

Media3 的 configure 可先通知下一首格式，旧格式尾音在后续 flush 前仍需排出。处理器在 configure 中保存待应用格式，flush 才切换采样率和支持状态，真实设备门覆盖该顺序。

Media3 1.4.1 的 `DefaultAudioProcessorChain` 将自定义处理器排在 SilenceSkipping 与 Sonic 之前，Clear 延迟按媒体时间直接用于补偿。NDK 28.2.13676358 独立 JNI 产物四个 LOAD 段的 p_align 均为 0x4000。

## 可执行门

`ik_impulse_gate.cpp` 为正式共享核心门，`android/IkImpulseProcessorGate.java` 为正式 Android 门，均不由产品构建脚本复制入 APK。设备门通过 `app_process` 运行实际 Media3 1.4.1、Flutter MethodCodec、JNI 和核心，无需安装应用。下面命令使用本机已固定的 SDK 与依赖缓存，设备序列号按 `adb devices` 的实际结果传入。

```powershell
& 'C:\Program Files\WindowsApps\OpenAI.CodexPrimaryRuntime.v26-1201-1055-0_26.1201.1055.0_x64__3k8sg7r9htsxt\dependencies\python\python.exe' `
  native\ik_impulse\verify_android.py `
  --sdk 'D:\Applications\AndroidDev\android-sdk' `
  --jdk 'C:\Program Files\Java\latest\jdk-21' `
  --media-common-jar 'D:\Applications\AndroidDev\gradle-home\caches\8.14\transforms\76e0ded844e080ac6a5538d8ced45dc7\transformed\media3-common-1.4.1-runtime.jar' `
  --flutter-jar 'D:\Applications\AndroidDev\gradle-home\caches\modules-2\files-2.1\io.flutter\flutter_embedding_release\1.0.0-ab598368592da0064197e2bc15c7f5b0a2c6bb1f\a0afed803af1a7f8f85f17db4010e34435b93783\flutter_embedding_release-1.0.0-ab598368592da0064197e2bc15c7f5b0a2c6bb1f.jar' `
  --guava-jar 'D:\Applications\AndroidDev\gradle-home\caches\modules-2\files-2.1\com.google.guava\guava\33.0.0-android\cfbbdc54f232feedb85746aeeea0722f5244bb9a\guava-33.0.0-android.jar' `
  --serial 'a2d816f1' `
  --work-root 'C:\Users\Sun\Documents\Codex\2026-12-01\windows-c-users-sun-codex-worktrees\work'
```

脚本为每次运行创建独立临时目录，完成后清理本次临时数据和设备目录。构建日志有失败时直接报出。产品接入命令如下，要求先完成原有空间音效私有插件准备。

```powershell
python native\ik_impulse\prepare_android.py --package-dir 'C:\Users\Sun\Documents\Codex\2026-11-30\win-2\work\auto-source-build\release\.ik-packages\just_audio'
```

脚本仅允许 `.ik-packages` 中的 just_audio 0.9.46，可重复执行。新增复制 `android/src/main/ik_impulse`，追加 Java 处理器，并精确修改现有播放器链、插件通道、CMake 和 ProGuard 接缝。不会修改全局 Pub 缓存。

## 2026 年 12 月 3 日实测结果

| 范围 | 结果 |
| --- | --- |
| 共享核心主机与 RMX1901 arm64 | 两采样率旁路、独立直接卷积、原地处理、任意分块、左右声道隔离、reset 清历史、完整尾、峰值保护、预热、开关、处理与 reset 无新增 new 分配全部通过 |
| 直接卷积精度 | 两采样率最大绝对误差均为 4.65661287e-10 |
| RMX1901 性能 | 44.1 kHz 处理 2 秒音频耗时 0.03470 秒，48 kHz 耗时 0.04031 秒，连续 256 帧块 |
| Android 真实处理器 | 44.1/48 kHz × 单/双声道，共四条完整脉冲与独立 Python PCM 参考逐样本误差均为 0 |
| EOF | 44.1 kHz 输出 57184 字节，48 kHz 输出 61984 字节，与完整核长度一致 |
| Android 开关与生命周期 | 默认关闭不准备核、关闭精确旁路、预热原声精确、150 ms 开关、清历史、旧实例释放与新实例隔离、关闭后重建全部通过 |
| Android 不支持格式 | 96 kHz、六声道、float PCM 均旁路，新请求可见具体原因，关闭请求确认恢复全部通过 |
| Android 格式切换 | configure 下一采样率后继续排出旧率完整尾音，flush 后切入新率并排出新尾音，全部通过 |
| 分配失败 | 原实现经真实注入复现 reset 空向量访问崩溃。修复后非 SSE 模式 44.1 kHz 的 699 个、48 kHz 的 759 个 new 分配点逐点失败均返回空指针，ASAN/UBSAN 无越界或泄漏。SSE 模式 237/257 个 new 分配点也通过，设备非 SSE 门复验通过 |
| 产品体验 | 本文的设备门独立验证真实音频处理器和信号，最终产品 UI、播放器组合与用户听感在交付记录中单独列出 |

冻结核心 SHA-256 为 `5b934f42e2279ff69c8aebfef746c68477b96b1cd72c2d374e96ef204437a0f8`。Android Java SHA-256 为 `ae654bdc4dea3ff04e1e37a9d868304aa4ffcad52e7afb0e05bd6510fc5890ae`。JNI SHA-256 为 `f8cca9d19d249370e7966203753ba01d8efaf0021b0d7b69fc63c7d95f1f7443`。

最终 `FFTConvolver.cpp` SHA-256 为 `85720258372de7d07a8bd911f058cf9399aefff555dc4adbab1feca3d08114f6`，`Utilities.h` 为 `08264006a16658504de85e8c05579c061c98bdd026c8466e9a86ddca066867ba`。分配失败门只在创建阶段注入错误，正式 gate 和设备验证脚本保留于源码，不复制入产品包。

## 2026 年 12 月 4 日导入扩展

`ik.music/impulse` 追加 `supportsImports`、`importFile` 与 `removeImported`。导入参数为负整数 `presetId` 和字符串 `path`，原生结果码见 Windows 构建与验证中的导入说明。导入在单线程工作队列解码、重采样和归一化，通过 MethodChannel 返回整数结果。Java 使用标准 UTF-8 字节数组向 JNI 传递路径，可处理中文与 emoji。

处理器仍在控制侧准备两采样率句柄。负 ID 句柄保留到所属播放器 release 后统一 dispose，移除注册表不会在其他线程销毁活动句柄。应用先完成关闭和切换，再解除注册。

真机 RMX1901 的实际 Media3 1.4.1、Flutter MethodCodec、JNI 与共享核心门通过。旧九款的 20 条完整 PCM 参考逐样本量化误差均为 0，新导入原始预设 35 的 44.1／48 kHz 完整 PCM 参考误差也为 0。导入门同时检查异步结果、中文和 emoji 文件名、重复导入、移除活动核继续处理、150 ms 关闭及移除后拒绝新启用。扩展版 `verify_android.py` 默认执行核心、导入和处理器门，结束后清理本次设备及主机临时目录。

## 2026 年 12 月 4 日起播交接诊断

用户将短暂停顿限定在音源找到之后。本轮增加 `--processor-only --startup-only` 测量入口，逐一选择现有九款预设，每款重建处理器三次，并检查实际启用、预设编号与 PCM 处理结果。它运行于独立 `app_process`，不会安装或修改悦音应用。

RMX1901 的 27 次构造中，八款常用预设暖态约 0.9–2.2 毫秒，首次 Clear 为 9.75 毫秒，最长的然音为 15.27–16.42 毫秒。最大含配置、首块处理和释放的耗时为 30.39 毫秒。这组记录用于区分卷积准备成本和其他起播阶段，不能据此证明所有设备均无卡顿。

旧版安卓以《窝囊废》和《窝囊废（女烟嗓版）》两首在线歌曲实测。成功地址交给播放器到 `setUrl` 完成分别为 901 和 441 毫秒。两个样本此前均遇到一个被系统明文 HTTP 策略拒绝的地址，随后自动换源成功。读取到的 AudioTrack 日志未报告欠载。

第二个样本同时采集 Android atrace，并以其墙钟同步事件对齐。成功地址加载区间内最长连续 raster 提交间隔为 54.72 毫秒，前一失败地址的释放与重建区间为 104.24 毫秒。Release 跟踪未提供 Dart 帧构建区间，帧提交间隔不能直接归因到某个 Dart 方法或音频中断。本轮没有在安卓复现 Windows 侧同类一秒级冻结，保留现有安卓播放和 DSP 路径。

Android 沙箱通过 AndroidX JavaScriptSandbox 工作，歌词时钟从 just_audio 播放位置流校准。两条路径与 Windows 的 mpv 同步属性读取分别核对。正式测量门和本节保留。原始系统跟踪和两份临时日志的精确路径清理被自动审批以 `blocked by policy` 拒绝，删除未执行，已停止重试，限制记录在本轮工作目录 `android-startup-handoff-1204/cleanup-limitation.json`。
