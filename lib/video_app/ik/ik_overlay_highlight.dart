import '../../lyrics/lyrics_progress.dart';
import '../../lyrics/models/lyrics_line.dart';
import 'ik_estimated_word_preview.dart';
import 'ik_lyrics_frame.dart';
import 'ik_playback_clock.dart';

class IkOverlayWordTimingCache {
  LyricsLine? _source;
  Duration? _nextTimestamp, _trackDuration;
  LyricsLine? _estimated;

  LyricsLine estimate(
    LyricsLine line, {
    Duration? nextTimestamp,
    Duration? trackDuration,
  }) {
    if (!identical(line, _source) ||
        nextTimestamp != _nextTimestamp ||
        trackDuration != _trackDuration) {
      _source = line;
      _nextTimestamp = nextTimestamp;
      _trackDuration = trackDuration;
      _estimated = ikEstimatedWordTimingLine(
        line,
        nextTimestamp: nextTimestamp,
        trackDuration: trackDuration,
      );
    }
    return _estimated!;
  }

  double smoothFraction(double fraction) {
    final line = _estimated;
    if (line == null || fraction <= 0 || fraction >= 1) {
      return fraction.clamp(0.0, 1.0);
    }
    final units = fraction * line.text.length;
    var start = 0;
    for (final word in line.words ?? const <WordTiming>[]) {
      final end = start + word.word.length;
      if (units <= end && end > start) {
        final part = (units - start) / (end - start);
        return (start + (end - start) * part * part * (3 - 2 * part)) /
            line.text.length;
      }
      start = end;
    }
    return fraction;
  }
}

/// 原生浮窗按这组「相对毫秒、已唱比例」绘帧。最后一个点就是本次采样的有效边界。
List<double> ikOverlayHighlightTimeline(
  IkLyricsFrame frame,
  IkPlaybackClockSource source, {
  double Function(double)? mapFraction,
  LyricsLine? timingLine,
}) {
  final lines = frame.document?.lines;
  if (!frame.ready ||
      lines == null ||
      frame.index < 0 ||
      frame.index >= lines.length) {
    return const [0, 0];
  }
  final line = timingLine ?? lines[frame.index];
  if (!line.hasWordTiming) return const [0, 1];
  final next = frame.index + 1 < lines.length
      ? lines[frame.index + 1].timestamp
      : null;
  final sample = source.snapshot;
  final now = source.elapsed;
  var position = frame.position;
  final sameSession =
      frame.sessionKey ==
      (sample.songKey, sample.mediaGeneration, sample.seekGeneration);
  if (sameSession) {
    position = applyLyricsOffset(sample.positionAt(now), frame.offset);
  }
  double progress(Duration at) {
    final fraction = playedFraction(line, at, nextTimestamp: next);
    return mapFraction?.call(fraction) ?? fraction;
  }

  final timeline = <double>[0, progress(position)];
  if (!sameSession || !frame.motionEnabled || !sample.motionEnabledAt(now)) {
    return timeline;
  }
  final speed = sample.speed!;
  final validUntil =
      sample.observedAt + IkPlaybackClockSnapshot.extrapolationLimit;
  final last = applyLyricsOffset(sample.positionAt(validUntil), frame.offset);
  final stop = next != null && next < last ? next : last;
  final startUs = position.inMicroseconds;
  final endUs = stop.inMicroseconds;
  if (endUs <= startUs) return timeline;

  final boundaries = <int>{endUs};
  for (final word in line.words ?? const <WordTiming>[]) {
    final start = word.start.inMicroseconds;
    final end = (word.start + word.duration).inMicroseconds;
    if (start > startUs && start < endUs) boundaries.add(start);
    if (end > startUs && end < endUs) boundaries.add(end);
  }
  // 字宽映射带曲线，在本次采样窗口内补点，同时保留准确的词首和词尾。
  if (mapFraction != null) {
    final step = (16000 * speed).round().clamp(1, endUs - startUs);
    for (var t = startUs + step; t < endUs; t += step) {
      boundaries.add(t);
    }
  }
  for (final t in boundaries.toList()..sort()) {
    timeline.add((t - startUs) / (1000 * speed));
    timeline.add(progress(Duration(microseconds: t)));
  }
  return timeline;
}
