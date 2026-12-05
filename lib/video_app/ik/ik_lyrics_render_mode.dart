import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'ik_estimated_word_preview.dart';

enum IkLyricsRenderMode { line, timed, estimated }

const _settingKey = 'ik_lyrics_render_mode';

class IkLyricsRenderModeNotifier extends StateNotifier<IkLyricsRenderMode> {
  IkLyricsRenderModeNotifier({
    IkLyricsRenderMode initial = IkLyricsRenderMode.timed,
    Future<void> Function(IkLyricsRenderMode)? persist,
  }) : _persist = persist ?? _save,
       super(initial);

  final Future<void> Function(IkLyricsRenderMode) _persist;
  Future<void> _pending = Future<void>.value();

  static Future<void> _save(IkLyricsRenderMode mode) async {
    final box = await Hive.openBox('settings');
    await box.put(_settingKey, mode.name);
  }

  Future<void> setMode(IkLyricsRenderMode mode) {
    final operation = _pending.then((_) async {
      await _persist(mode);
      if (mounted) state = mode;
    });
    _pending = operation.catchError((Object _) {});
    return operation;
  }
}

final ikLyricsRenderModeProvider =
    StateNotifierProvider<IkLyricsRenderModeNotifier, IkLyricsRenderMode>((
      ref,
    ) {
      final saved = Hive.isBoxOpen('settings')
          ? Hive.box('settings').get(_settingKey)
          : null;
      for (final mode in IkLyricsRenderMode.values) {
        if (saved == mode.name) {
          return IkLyricsRenderModeNotifier(initial: mode);
        }
      }
      final estimated = ref.watch(ikEstimatedWordPreviewProvider);
      return IkLyricsRenderModeNotifier(
        initial: estimated
            ? IkLyricsRenderMode.estimated
            : IkLyricsRenderMode.timed,
      );
    });
