# Windows 本机耳机音效与经典 3D

本轮在现有 `ikimpulse` 滤镜增加 Windows 的 VPF 及经典 3D 负 ID 注册。旧内置脉冲、WAV／IRS 导入、Android 编译、原 ABI 继续保留。启用宏为 `IK_ENABLE_VPF`。

## 运行环境

`libmpv-2.dll` 和自写 `ik_kugou_worker.exe` 放在同一目录。适配器从 `HKCU/HKLM\Software\Kugou` 的 `KuGou8` 定位已安装引擎，仅加载本轮已验证的 20.1.61.28014 x64 `dsp.dll`。

引擎 SHA256 为 `977d6fd4a6e4af2c86bc5cc40df3d772f1531f1faa3fc06d35e8ce67a1346eb9`。版本改变或本机缺少引擎时，可用性查询返回 0，现有本地脉冲能力仍可用。工作进程逐次初始化也验证摘要。分发附件包含适配器源码及其成品。

## 构建

源码附件带有固定上游归档，先执行已有音频依赖构建，再执行扩展后的 Windows 构建脚本。

```bash
python3 native/ik_spatial/download_sources.py --directory ./upstream --verify-only
bash native/ik_spatial/build_windows.sh "$PWD/audio-spatial-build" "$PWD/upstream"
bash native/ik_impulse/build_windows.sh "$PWD/audio-vpf-build" "$PWD/audio-spatial-build"
```

Windows 工作进程使用 MSVC x64、Windows SDK 和静态 CRT 构建。

```powershell
powershell -NoProfile -File native/ik_impulse/windows/build_kugou_worker.ps1 -MsvcRoot "MSVC工具集目录" -SdkRoot "Windows SDK目录" -OutputDirectory "产物目录"
```

其源文件为 `native/ik_impulse/windows/ik_kugou_worker.cpp` 和协议头，运行时依赖系统 `kernel32`、`bcrypt`，通过绝对路径加载已安装引擎。

## 接口与注册生命周期

`ik_vpf_import_version()` 为 1。`ik_vpf_import_file(id, vpfUtf8, irsUtf8)` 接受负整数 ID 与 UTF-8 路径。`ik_kugou_import_builtin(id, 1)` 注册经典 3D。两类由 `ik_vpf_remove_imported(id)` 移除，ID 与已有 WAV 注册表共享。

返回码 0 成功，1 读取失败，2 容器或字段无效，3 ID、类型或值域不支持，4 资源限额，5 非有限样本或参数，6 ID 冲突，7 缺少显式 IRS，8 引擎初始化失败。应用验证固定复用 -2147483647，持久项从 -1 向下分配。

VPF 原始浮点参数全部保留。已启用卷积的配置必须显式传入 IRS，原文件内部的作者工作站路径不作为用户资源。IRS 经过已有完整 WAVE 解析和有限值检查，注册后保存原始字节到私有临时快照，用户删除源文件仍可播放。注册项与活跃实例共享快照，最后一个持有者释放时精确删除。

## 音频与异常处理

宿主沿用已有 150ms 过渡、峰值保护、请求代次、关闭后切换规则、状态观察和歌词补偿。工作进程按 512 帧调原引擎，提供等长任意分块 PCM。VPF 初始化显式设置 0x9002 采样率，44.1kHz、48kHz 各自校准。补偿取左右脉冲最晚主峰并计入 512 帧 FIFO。量化稳定基线之外的尾部在八秒内未收敛会拒绝初始化。

宿主通信使用重叠命名管道，处理超时 200ms、重置超时两秒。worker 异常退出或超时触发现有处理错误和原音频旁路，再次开启会创建新实例。worker 在隐藏窗口和 `KILL_ON_JOB_CLOSE` Job 中运行。

## 正式验收入口

```powershell
python -B native/ik_vpf/verify_windows.py --dll "产物目录/libmpv-2.dll" --profiles "四份VPF及IRS目录" --output-dir "独立结果目录"
python -B native/ik_impulse/verify_windows.py --dll "产物目录/libmpv-2.dll" --output-dir "独立结果目录/clear"
python -B native/ik_impulse/verify_presets_windows.py --dll "产物目录/libmpv-2.dll" --output-dir "独立结果目录/presets"
python -B native/ik_impulse/verify_imports_windows.py --dll "产物目录/libmpv-2.dll" --output-dir "独立结果目录/imports"
```

`ik_vpf_gate.cpp` 连接相同核心源码并将 worker 放在同目录，验证五项音效双采样率、逐样本分块一致、原地处理、重置、零分配、非有限输入、关闭旁路、过渡和移除活跃实例。MinGW 使用 C++17、`-DIK_ENABLE_VPF -municode`，链接 `bcrypt` 与 Windows 注册表系统库。

实际 DLL 门验证十个配置、先删除源文件再创建、并发幂等、错误分类、暂停选择恢复、seek、变速、杀死及挂起 worker 后自动旁路和恢复。宏关闭的 Clear、八预设与导入正式门覆盖共享平台原路径。原厂完整播放器的盲听等效和蓝牙设备最终延迟保留为用户试听反馈。
