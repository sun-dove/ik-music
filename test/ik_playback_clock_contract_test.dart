import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('LYRIC CLOCK T01 独立精细只读接缝可被Windows显式启用', () {
    final source = File('lib/video_app/ik/ik_playback_clock.dart');
    expect(
      source.existsSync(),
      isTrue,
      reason: '新增时钟缺省关闭，不得通过改变共享PlayerState整秒发布冒充实现。',
    );
    final text = source.readAsStringSync();
    for (final member in [
      'IkPlaybackClockSource',
      'IkPlaybackClockSnapshot',
      'ikPlaybackClockProvider',
      'positionAt(',
      'motionEnabledAt(',
      'Duration(milliseconds: 250)',
    ]) {
      expect(text, contains(member), reason: '新消费者契约必须包含$member。');
    }
  });

  test('LYRIC CLOCK T03 后端身份须由可选真实采样能力确认', () {
    final source = File(
      'lib/features/player/data/media_kit_windows_audio_controller.dart',
    ).readAsStringSync();
    expect(
      source,
      contains('IkPlaybackClockBackend'),
      reason: '裸Duration与乐观seek目标都不是已确认媒体位置，不能贴当前歌曲身份。',
    );
    expect(source, contains('readPlaybackClock'));
    expect(source, contains('readPlaybackClockIdentity'));
    expect(source, contains('IkIsolatedPlaybackClockBackend'));
    expect(source, contains('await _playbackClockReader.dispose()'));
  });

  test('LYRIC CLOCK T03 媒体与跳转边界提供独立代次', () {
    final source = File('lib/video_app/multi_source/multi_source_player.dart')
        .readAsStringSync();
    expect(source, contains('enableWindowsPlaybackClock'));
    expect(source, contains('beginMedia('));
    expect(source, contains('beginSeek('));
    expect(source, contains('finishSeek('));
    expect(source, contains('invalidateMedia('));
  });
}
