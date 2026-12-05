import 'package:flutter/widgets.dart' show Characters;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../lyrics/models/lyrics_line.dart';

const ikWordLyricsPreview = bool.fromEnvironment('IK_WORD_LYRICS_PREVIEW');
const _settingKey = 'ik_estimated_word_preview';

class IkEstimatedWordPreviewNotifier extends StateNotifier<bool> {
  IkEstimatedWordPreviewNotifier({
    bool initial = ikWordLyricsPreview,
    Future<void> Function(bool)? persist,
  }) : _persist = persist ?? _save,
       super(initial);

  final Future<void> Function(bool) _persist;
  Future<void> _pending = Future<void>.value();

  static Future<void> _save(bool enabled) async {
    final box = await Hive.openBox('settings');
    await box.put(_settingKey, enabled);
  }

  Future<void> setEnabled(bool enabled) {
    final operation = _pending.then((_) async {
      await _persist(enabled);
      if (mounted) state = enabled;
    });
    _pending = operation.catchError((Object _) {});
    return operation;
  }
}

final ikEstimatedWordPreviewProvider =
    StateNotifierProvider<IkEstimatedWordPreviewNotifier, bool>((ref) {
      final saved = Hive.isBoxOpen('settings')
          ? Hive.box('settings').get(_settingKey)
          : null;
      return IkEstimatedWordPreviewNotifier(
        initial: saved is bool ? saved : ikWordLyricsPreview,
      );
    });

/// 普通 LRC 的可选表现层估算。真实字词时间和原歌词对象保持原样。
LyricsLine ikEstimatedWordTimingLine(
  LyricsLine line, {
  Duration? nextTimestamp,
  Duration? trackDuration,
}) {
  if (line.hasWordTiming || line.text.trim().isEmpty) return line;
  final glyphs = Characters(line.text).toList(growable: false);
  final weights = <double>[];
  var spoken = 0;
  var lastSpoken = -1;
  const punctuation = '，。！？、；：,.!?;:…—-「」『』“”‘’（）()《》〈〉';
  for (var i = 0; i < glyphs.length; i++) {
    final glyph = glyphs[i];
    if (glyph.trim().isEmpty) {
      weights.add(.2);
    } else if (punctuation.contains(glyph)) {
      weights.add(.45);
    } else {
      weights.add(1);
      spoken++;
      lastSpoken = i;
    }
  }
  if (spoken == 0) return line;
  weights[lastSpoken] = 1.35;

  // 避免把短句一路拉到长间奏结束，末句也使用有界的显示时长。
  var durationUs = ((spoken * 520 + 700).clamp(1800, 16000) * 1000).toInt();
  if (nextTimestamp != null && nextTimestamp > line.timestamp) {
    final gap = (nextTimestamp - line.timestamp).inMicroseconds;
    if (gap < durationUs) durationUs = gap;
  }
  if (trackDuration != null && trackDuration > Duration.zero) {
    final remaining = (trackDuration - line.timestamp).inMicroseconds;
    if (remaining <= 0) return line;
    if (remaining < durationUs) durationUs = remaining;
  }
  final tailHold = (durationUs * .06).round().clamp(0, 180000);
  final sungMs = (durationUs - tailHold) ~/ 1000;
  final totalWeight = weights.fold<double>(0, (sum, weight) => sum + weight);
  var elapsedWeight = 0.0;
  var startMs = 0;
  final words = <WordTiming>[];
  for (var i = 0; i < glyphs.length; i++) {
    elapsedWeight += weights[i];
    final endMs = (sungMs * elapsedWeight / totalWeight).round();
    words.add(
      WordTiming(
        word: glyphs[i],
        start: line.timestamp + Duration(milliseconds: startMs),
        duration: Duration(milliseconds: endMs - startMs),
      ),
    );
    startMs = endMs;
  }
  return LyricsLine(
    timestamp: line.timestamp,
    text: line.text,
    translation: line.translation,
    words: words,
  );
}
