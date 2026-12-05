# Windows Clear· 试听运行时构建与验证

本目录在既有 mpv 0.36 音频运行时中新增 `ikimpulse`。libavfilter 6.0 负责格式协商，输入转为 44.1 kHz 或 48 kHz 双声道 float，卷积核心与 Android 共用。旧 `ik_spatial_*` ABI 保留。

## 从固定上游源码重建

源附件同时包含 `native/ik_spatial`、`native/ik_impulse` 与 `upstream` 六个固定上游归档。Ubuntu 24.04 或 WSL 的 Ubuntu 24.04 需要 MinGW-w64 x86_64 C/C++、Python 3、GNU Make、Meson、Ninja、pkg-config、autoconf、automake、libtool、tar 与 patch。

以下命令先校验固定上游归档、构建原有音频依赖，再使用独立目录构建 Clear 版本。`download_sources.py` 包含每个归档的固定 URL 与 SHA-256，已提供同名归档时直接校验。两个构建目录必须不同。

```bash
python3 native/ik_spatial/download_sources.py --directory ./upstream --verify-only
bash native/ik_spatial/build_windows.sh "$PWD/audio-spatial-build" "$PWD/upstream"
bash native/ik_impulse/build_windows.sh "$PWD/audio-clear-build" "$PWD/audio-spatial-build"
```

输出位于 `audio-clear-build/mpv/libmpv-2.dll`。运行库静态链接 C++ 支持库，产品无需增加 libstdc++ DLL。归档中保留完整 Clear 核、原始 WAV、生成程序、FFTConvolver 修改及许可证。重生成核时 Python 需要 NumPy，执行 `python3 native/ik_impulse/generate_clear.py`。常规重建直接使用已经生成并记录哈希的核。

## 新增接口

`ik_impulse_abi_version()` 返回 32 位整数 1。以下函数均为 `int64_t function(int64_t request)`，无匹配处理实例时返回 0。

- `ik_impulse_report_frames` 返回当前请求实际经过滤镜的帧数。
- `ik_impulse_report_enabled` 返回完成平滑后的启用状态。
- `ik_impulse_report_transitioning` 返回暖机或平滑期间状态。
- `ik_impulse_report_sample_rate` 返回当前实例的处理采样率。
- `ik_impulse_report_delay_microseconds` 返回已经生效的主响应延后。
- `ik_impulse_report_error` 返回 0 无错误、1 创建失败、2 处理失败。

滤镜标签为 `@ikimpulse`，节点为 `ikimpulse=enabled=1:request=代次`。运行时命令通过 `af-command ikimpulse enabled 0或1` 与 `af-command ikimpulse request 代次` 发往同一节点。

mpv 0.36 调用 FFmpeg 6 的 `avfilter_graph_send_command(all)` 时，末尾 sink 的 ENOSYS 可能覆盖先前节点成功结果，因此这一调用可能返回 -12。应用以匹配请求的处理帧及状态作为完成依据。命令不会更新 mpv 保存的 `af` 字符串。适配器按最初请求记录已接受配置，同一来源请求的图内部重建会恢复最近开关与代次。应用在切歌、主动 seek、变速及组合滤镜重建前重放当前完整链。

## 倍速与歌词

真实链日志表明 `ikimpulse` 位于用户滤镜链，默认保调倍速 `userspeed` 位于其后。关闭保调的确定性 PCM 测量中，1 倍、1.25 倍和 2 倍输出延后分别约 124.896、99.917 和 62.438 ms，折回媒体时间均约 124.896 ms。Windows 歌词媒体时间补偿直接使用原生返回值。

## 可执行验收

在 Windows、Python 与 NumPy 环境中执行以下命令。输出目录用于 PCM 验收素材，验收完成后可删除素材并保留 JSON 结果。

```powershell
python -B native/ik_impulse/verify_windows.py --dll "完整路径/libmpv-2.dll" --output-dir "独立验收目录/clear"
python -B native/ik_spatial/verify_mpv.py --dll "完整路径/libmpv-2.dll" --output-dir "独立验收目录/hrtf"
python -B native/ik_spatial/verify_formats.py --dll "完整路径/libmpv-2.dll" --output-dir "独立验收目录/formats"
```

最后一个命令使用外部 FFmpeg 命令程序生成九类格式素材，程序仅用于验收。新门比较两个采样率完整左右响应、逐样本关闭旁路、初次暖机原声、EOF 全尾音、单声道协商、EQ/HRTF 共存、运行中开关与请求隔离、暂停续播、seek、停止重载、内部重建后关闭状态、倍速顺序及 30 秒确定性信号性能。

处理器门保留为正式验收源文件。人工听感、实体设备输出延迟与设备蓝牙缓冲应使用产品试听结果确认。

## 多预设个人试听扩展

2026 年 12 月 3 日增加八款来源已核对的独立脉冲。`ik_impulse_create(rate)` 继续选择 Clear，`ik_impulse_create_preset(rate, presetId)` 接受 0、35、109、211、255、4371、5895、6347、5741。未知 ID 或采样率返回空指针。`ik_impulse_preset(state)` 返回实际实例 ID，空实例返回 -1。`ik_impulse_preset_count()` 导出返回 9，旧 ABI 版本继续为 1。

Windows 滤镜新增缺省为 0 的 `preset` 整数选项，`ik_impulse_report_preset(request)` 返回匹配请求的预设。调用方先关闭当前音效，等待 `enabled=0` 且 `transitioning=0`，再使用 `af-command ikimpulse preset ID` 和新请求代次选择。开启中切换返回错误 3，未知 ID 返回错误 4，已生效预设保留。关闭状态切换保留惰性初始化，下一次开启创建所选核。同一来源请求的内部图重建恢复最近接受的运行时预设。

原始文件、来源元数据和生成参数位于 `data/kugou`，`generate_presets.py` 可重生成 `ik_preset_data.h`，两个采样率的完整核及重采样尾部均保留。原 Clear 数据由原生成程序独立维护。

新增 `ik_presets_gate.cpp` 检查八款双采样率完整核、旁路、分块边界、清空、尾部、峰值保护及长核性能。`verify_presets_windows.py` 使用最终 DLL 和从原始文件独立重建的 Python 参考核，检查每个预设双采样率输出、EQ/HRTF 共存、运行时切换、拒绝非法切换、seek 内部重建、暂停恢复与然音长核性能。

```powershell
python -B native/ik_impulse/verify_presets_windows.py --dll "完整路径/libmpv-2.dll" --output-dir "独立验收目录/presets"
```

## 2026 年 12 月 4 日运行时导入

新增 `ik_impulse_import_version()` 返回 1，`ik_impulse_import_file(int presetId, const char* utf8Path)` 注册负 ID，`ik_impulse_remove_imported(int presetId)` 移除注册项。`INT_MIN` 保留。内置预设数量继续为 9，旧 ABI 版本继续为 1。负 ID 在应用目录中单调分配，当前进程内不复用。

导入支持 RIFF WAVE 及同格式 IRS 文件，单声道或双声道 PCM16／24／32、float32／64，包括相应 WAVE_FORMAT_EXTENSIBLE。采样率范围 8–192 kHz，原始核最长 10 秒，文件最大 32 MiB。解析器核对块边界、格式、样本帧完整性与有限值，拒绝静默核。生成 44.1 kHz 和 48 kHz 双核，采用 64 帧 Kaiser 窗 sinc 重采样。频响归一化保留 1 dB 余量，歌词延后沿用两声道最晚主峰的媒体时间。

返回值 0 表示成功，1 为文件读取失败，2 为格式损坏，3 为格式不支持，4 为大小或时长超限，5 为非有限值或静默，6 为内存不足，7 为 ID 非法，8 为同 ID 已注册其他内容。同 ID 同原始字节重复注册成功。注册表由 mutex 保护，创建时持有共享核，已创建卷积器拥有独立 FFT 数据，移除注册不会释放正在处理的实例。

Windows 文件路径按 UTF-8 解码为宽字符后打开。应用在工作 isolate 注册，滤镜在负 `preset` 参数下使用相同注册表。删除当前音效时先完成原有平滑关闭并切换到关闭状态，再移除注册。C 层移除不负责改变播放器请求或销毁处理实例。

```powershell
python -B native/ik_impulse/verify_imports_windows.py --dll "完整路径/libmpv-2.dll" --output-dir "独立验收目录/imports"
```

`ik_impulse_import_gate.cpp` 是正式导入门，检查 20 条文件格式及完整原率信号、8 条重采样路径、扩展格式、非法输入、大小和时长、分配失败、幂等及内容冲突、临时负 ID、移除后的活动实例与并发注册生命周期。主机 ASAN／UBSAN 与 arm64 设备执行相同门。Windows 导入门使用八个原始文件、双采样率独立参考信号及实际最终 DLL，并检查中文加 emoji 路径、负 ID 向内置预设切换和关闭。
