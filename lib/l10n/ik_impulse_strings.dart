class IkImpulseStrings {
  static const unsupported = '当前音频后端不支持 Clear 音效';
  static const waiting = '等待音频处理';
  static const transitioning = '音效正在平滑切换';
  static const active = 'Clear 音效已生效';
  static const switchingPreset = '正在关闭上一预设，恢复播放后完成切换';
  static const presetUnsupported = '当前音频后端暂不支持此预设，可选择 Clear';
  static String presetActive(String name) => '$name已生效';
  static String presetFailed(String name, Object error) => '$name处理失败（$error）';
  static String failed(Object error) => 'Clear 音效处理失败（$error）';
  static String bypassPending(String failure) => '$failure，正在关闭';
  static String bypassComplete(String failure) => '$failure，已关闭 Clear 音效';
  static String presetBypassComplete(String failure) => '$failure，音效已关闭';
  static String bypassFailed(String failure, Object error) =>
      '$failure，关闭失败（$error）';
}
