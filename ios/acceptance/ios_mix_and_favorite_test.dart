import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ios/ios_favorite_command.dart';
import 'package:mconnect/video_app/ios/ios_playback_mix.dart';

void main() {
  group('iPhone 同时播放', () {
    late bool stored;
    late bool system;
    late bool ignoreConfigure;
    late bool failSave;
    late IosPlaybackMix mix;
    setUp(() {
      stored = false;
      system = false;
      ignoreConfigure = false;
      failSave = false;
      mix = IosPlaybackMix(
        readPreference: () => stored,
        save: (value) async {
          if (failSave) throw StateError('未保存');
          stored = value;
        },
        configure: (value) async {
          if (!ignoreConfigure) system = value;
        },
        readSystem: () async => system,
      );
    });
    test('缺省关闭，启用后持久化，重启恢复，再显式关闭', () async {
      await mix.restore();
      expect(mix.enabled, false);
      await mix.setEnabled(true);
      expect(
        (system, stored, mix.enabled, mix.issue),
        (true, true, true, null),
      );
      system = false;
      await mix.restore();
      expect(system, true);
      await mix.setEnabled(false);
      expect((system, stored), (false, false));
    });
    test('系统未应用时显示失败，拒绝写入偏好', () async {
      await mix.restore();
      ignoreConfigure = true;
      await mix.setEnabled(true);
      expect((system, stored, mix.enabled), (false, false, false));
      expect(mix.issue, isNotNull);
    });
    test('偏好写入失败恢复此前的系统状态', () async {
      await mix.restore();
      failSave = true;
      await mix.setEnabled(true);
      expect((system, stored, mix.enabled), (false, false, false));
      expect(mix.issue, contains('保存'));
    });
    test('冷启动读回失败保留偏好，可重试', () async {
      stored = true;
      ignoreConfigure = true;
      await mix.restore();
      expect((stored, mix.enabled), (true, false));
      expect(mix.issue, isNotNull);
      ignoreConfigure = false;
      await mix.restore();
      expect(
        (system, stored, mix.enabled, mix.issue),
        (true, true, true, null),
      );
    });
  });

  group('iPhone 锁屏收藏', () {
    var key = 'local:A';
    var saved = false;
    var writes = 0;
    var failWrite = false;
    late IosFavoriteCommand command;
    setUp(() {
      key = 'local:A';
      saved = false;
      writes = 0;
      failWrite = false;
      command = IosFavoriteCommand(
        currentKey: () => key,
        read: (_) async => saved,
        toggle: (_) async {
          writes++;
          if (!failWrite) saved = !saved;
        },
      );
    });
    test('只设置目标状态，同一请求可重复，负反馈取消收藏', () async {
      expect(await command.setFavorite(key, true), true);
      expect(await command.setFavorite(key, true), true);
      expect(writes, 1);
      expect(await command.setFavorite(key, false), true);
      expect((writes, saved), (2, false));
    });
    test('忽略上一首的命令，保存后读回失败不报成功', () async {
      expect(await command.setFavorite('local:B', true), false);
      expect(writes, 0);
      failWrite = true;
      expect(await command.setFavorite(key, true), false);
    });
  });
}
