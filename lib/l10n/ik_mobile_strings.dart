import 'ik_workspace_strings.dart';

abstract final class IkMobileStrings {
  static const accounts = '平台账号';
  static const sources = '音源管理';
  static const lyrics = '悬浮歌词';
  static const backup = '备份与恢复';
  static const sourceCatalog = '音源目录';
  static const sourceHint = '管理来源与播放优先级';
  static const audioHint = '音质、均衡器与睡眠定时';
  static const appearanceHint = '主题、字体与背景';
  static const lyricsHint = '显示方式与权限';
  static const accountsHint = '连接与同步你的音乐库';
  static const downloadsHint = '下载位置与离线缓存';
  static const backupHint = '保留你的配置与音乐库';
  static const sourceCatalogHint = '检查与准备已有目录来源';
  static const daily = '每日推荐';
  static const dailyHint = '遇见今天的好声音';
  static const listen = '打开聆听';
  static const newSongs = '新歌';
  static const toplists = '排行榜';
  static const sections = {
    'audio': IkWorkspaceStrings.audio,
    'appearance': IkWorkspaceStrings.appearance,
    'lyrics': lyrics,
    'sources': sourceCatalog,
    'downloads': IkWorkspaceStrings.downloads,
    'accounts': accounts,
    'backup': backup,
  };
  static String actionFailed(Object error) => '操作失败：$error';
}
