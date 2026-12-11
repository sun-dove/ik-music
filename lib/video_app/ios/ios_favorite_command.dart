import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/diagnostics/diagnostics_service.dart';
import '../../features/library/presentation/providers/likes_provider.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../models/song.dart';
import '../ik/ik_like_action.dart';

/// 锁屏命令带歌曲标识和目标状态，重复投递不会再次翻转收藏。
class IosFavoriteCommand {
  IosFavoriteCommand({
    required this.currentKey,
    required this.read,
    required this.toggle,
  });

  final String? Function() currentKey;
  final Future<bool> Function(String) read;
  final Future<void> Function(String) toggle;
  bool _pending = false;

  Future<bool> setFavorite(String key, bool desired) async {
    if (key != currentKey() || _pending) return false;
    _pending = true;
    try {
      final previous = await read(key);
      if (key != currentKey()) return false;
      if (previous != desired) await toggle(key);
      return key == currentKey() && await read(key) == desired;
    } finally {
      _pending = false;
    }
  }

  static void connect(ProviderContainer container) {
    const channel = MethodChannel('ik.music/ios.favorite');
    Song? song() => container.read(playerProvider).currentSong;
    String? keyOf(Song? value) =>
        value == null ? null : '${value.platform.name}:${value.id}';
    final command = IosFavoriteCommand(
      currentKey: () => keyOf(song()),
      read: (key) {
        final current = song();
        if (current == null || key != keyOf(current)) {
          throw StateError('歌曲已切换');
        }
        return container
            .read(likesProvider.notifier)
            .isLiked(current.id, current.platform);
      },
      toggle: (key) async {
        final current = song();
        if (current != null && key == keyOf(current)) {
          await container.read(ikLikeActionProvider.notifier).toggle(current);
        }
      },
    );
    var generation = 0;
    Future<void> publish() async {
      final current = ++generation;
      final key = command.currentKey();
      try {
        final liked = key != null && await command.read(key);
        if (current != generation || key != command.currentKey()) return;
        await channel.invokeMethod<void>('update', {
          'key': key,
          'liked': liked,
        });
      } catch (error, stack) {
        if (current != generation) return;
        DiagnosticsService.instance.recordError(
          'ios_favorite.update',
          error,
          stack,
        );
        try {
          await channel.invokeMethod<void>('update', {
            'key': null,
            'liked': false,
          });
        } on MissingPluginException {
          // 没有该插件的旧宿主仍可使用应用内收藏。
        } on PlatformException {
          // 上面的诊断已记录当前同步失败。
        }
      }
    }

    channel.setMethodCallHandler((call) async {
      if (call.method != 'setFavorite') throw MissingPluginException();
      final args = call.arguments;
      if (args is! Map || args['key'] is! String || args['liked'] is! bool) {
        return false;
      }
      try {
        return await command.setFavorite(
          args['key'] as String,
          args['liked'] as bool,
        );
      } finally {
        unawaited(publish());
      }
    });
    container.listen(
      playerProvider.select((s) => (keyOf(s.currentSong), s.isPlaying)),
      (_, _) => unawaited(publish()),
      fireImmediately: true,
    );
    container.listen(
      likesProvider.select((s) => s.songs),
      (_, _) => unawaited(publish()),
    );
  }
}
