# Apple PCM 完整参考与窗口残差诊断

本扩展继续方案 A，用来解释严格内容门已观察到的差异，不修改生产 `LukMusicPcmTap.mm`、门限、原有逐位／整块 hash 判定，也不接入有状态 DSP。

当前六项重建对照仍是同样六项 XCTest。新增工作只发生在 `LukMusicPcmTapTests.swift` 的非实时测试主线程：完整 `AVAssetReader` 解码结束后、任何播放器创建前，把已有 `ContentReference` 保存为附件。后续播放、定位或断言失败也不会阻止参考附件保留。解码本身失败时不伪造参考；导出失败保留为本次执行错误，仍继续既有播放收证。

## 小型参考证据

`probe-48000.m4a` 当前完整参考为 384,000 帧、48 kHz、双声道 Float32。按左右交错的小端字节保存，共 **3,072,000 字节**，无需为此下载约 88 MB 的完整诊断包。文件来自人工合成素材，不包含真实歌曲、账号、设备标识、私人音源或请求地址。

附件名和身份如下：

- `LukMusic-PCM-reference-<sha256>.f32le`：全部原始 Float32 位值。
- `LukMusic-PCM-reference-<sha256>-manifest`：JSON 元数据。
- 每份完整世代 JSON 的 `referenceExport`：对应同一份元数据，包含附件引用。
- 标准输出 `LUKMUSIC_IOS_PCM_REFERENCE=`：只输出元数据，不把 3 MB PCM 写入日志。

元数据包含源素材文件名、长度与 SHA256，PCM 长度与 SHA256、整份参考按左右平面 UInt32 计算的既有 FNV，帧数、采样率、声道、Float32 格式、本机及导出字节序、全部参考 chunk 的帧范围、原始 PTS value／scale／flags／epoch 与 ASBD。代码明确确认旧参考 UInt32 读取所在主机是小端，并用 `littleEndian` 序列化。

同一测试进程内相同 PCM SHA256 只附一次，其他场景保存同 SHA 引用；若相同 PCM 摘要却关联不同 PTS 或素材元数据，导出失败，不能静默复用。在测试进程因异常重启时可能有重复附件，应按 SHA、长度和完整元数据去重，不能只按名字去重。每个新世代应有明确 `referenceExport`，不能只凭全局日志猜测关联。

Apple CI 仍运行原六项 `pcm-recovery-only` 对照；此改动不 dispatch CI，也没有宣称 Swift 已在 Windows 编译。拿到结果后，只需提取上述两个小附件和六场景全部十世代 JSON。若通过 ZIP Range 定点读取，逐条核对 ZIP 长度和 CRC，再核对本 manifest 的 PCM 长度／SHA256；未下载整包时不能声称整包 SHA256 已验证。也可在 Apple 主机用 `xcresulttool export attachments` 导出，再按元数据给出的名称选取这两个附件。XCTest 可能给落地附件生成内部文件名，应以 attachment manifest 的逻辑名称映射，不依赖随机文件名。

## 离线量化

正式脚本 `scripts/analyze_ios_pcm_reference.py` 使用 Python 和 NumPy。可使用 Codex 已捆绑的依赖环境，无需改全局 Python。输入可以是包含 `generations` 数组的已有完整证据文件，也可以多次提供 `--evidence`，分别指向十份世代 JSON。

```powershell
python -B scripts/analyze_ios_pcm_reference.py `
  --manifest <提取的参考manifest.json> `
  --pcm <提取的参考.f32le> `
  --evidence <六场景十世代完整证据.json> `
  --output <新的残差报告.json>
```

脚本先核对 PCM 长度／SHA256／FNV、Float32 有限值、全部参考 chunk 覆盖和精确有理数 PTS 连续性，然后核对十世代完整集合、trace 序号、进入与完成回调数、在途回调已收尾、回调和五窗口一一对应、每个窗口全部位值长度。缺项、重复、损坏或不一致会失败，不静默只取前 N 项。

每个回调保留两类诊断：

1. **按原 PTS 比较**：只有数值、epoch 为 0 且恰好映射到参考整帧的 PTS 才比较；时间无效、窗口越界分别标注。对五窗口的全部已有样本计算最大绝对残差、RMS、相对 RMS、Pearson 相关、最小二乘增益、扣除估计增益后的 RMS，以及逐位相同的样本数。左右声道分别报告，联合指标仍保留五窗口中的重复采样。
2. **完整参考搜索**：对 `[0, referenceFrames - callbackFrames]` 的每个完整回调起点，联合全部五窗口计算相关度。使用 FFT 完成全部偏移计算，重复窗口按其出现次数计权；输出考察范围、总偏移数及最高的三个候选，再对最佳候选全部窗口逐项计算残差。最高三项只是结果展示，不是只搜索三个位置。回调边缘需要参考外补零的起点不在搜索域，报告明确限定为完整回调范围；不会据此判断填零块通过或失败。

同内容、同窗口起点的重复回调可复用搜索运算，但每份世代的每个回调仍产生独立结果，不减少覆盖。全零 sink 没有唯一内容定位，记录原 PTS 状态与窗口信息，不能据高相关度把它解释为合法静音。没有捕获的回调内部样本依旧未比较，不因导出了完整参考而声称获得了完整 tap 输出。

所有输出包含 `contentGateDecision: unchanged` 和原 `issues`／`executionIssues`。高相关、近似增益或小残差都只是诊断数字，不生成通过结论，不替代原逐位匹配、首目标帧、连续块、合法静音或有状态 DSP 门。

旧运行 `48103964650` 的十份记录没有参考 SHA 绑定。若使用后续 Apple 导出的参考做旧窗口比较，必须显式增加 `--allow-unbound-historical`，报告会标 `historical_pts_only_unbound`。即使 PTS／ASBD 完全相同，也不能证明两次 Apple 解码的全部内容相同；优先使用新一轮 SHA 已绑定的十份完整记录得出结论。

## 本机确定性门与当前验证范围

```powershell
python -B scripts/analyze_ios_pcm_reference.py --self-test
```

脚本内正式自测使用固定随机合成样本，覆盖完整偏移搜索、精确逐位比较、增益差、错位、越界、静音相关未定义、错误 SHA、缺窗口、旧证据未绑定、完整十世代和缺世代。输出明确标记 `realAppleReference: not_run`。临时文件只创建于独有临时目录并自动清理。

本机已通过 Python 语法检查与 11 个诊断场景。对既有真实证据仅做结构与全部捕获位值完整性校验：10 世代、128 回调、640 窗口、34,816 个声道位值（包含五窗口之间的重复），未遗漏已捕获项。**尚未取得新增完整 Apple 参考，因此真实残差分析待下一次 Apple 构建后执行；Swift 编译也待 Apple CI。**

此文档、Swift 测试扩展及 Python 脚本均为正式验收源码；参考二进制和运行报告不进入公开源码提交。必要的正式证据单独归档，其余临时附件与缓存在任务结束时按来源和精确路径清理。
