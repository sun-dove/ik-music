abstract final class IkMobilePlaybackStrings {
  static const preparing = '正在准备播放…';
  static const waiting = '正在准备播放，请稍候';
  static const mute = '静音';
  static const unmute = '取消静音';
  static const audio = '音质与音效';
  static const floatingLyrics = '悬浮歌词';
  static const sourceDetails = '音源与播放详情';
  static const songActions = '歌曲操作';
  static const collapse = '收起播放页';
  static const nowPlaying = '正在播放';
  static const returnToCover = '返回封面';
  static const retryLyrics = '重新加载歌词';
  static const showLyrics = '查看歌词';
  static const showTranslation = '显示翻译';
  static const songChanged = '歌曲已切换，请关闭后查看当前歌曲';
  static String volume(double gain) => '应用音量 ${(gain * 100).round()}%';
}
