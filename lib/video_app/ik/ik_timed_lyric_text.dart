import 'dart:async';

import 'package:flutter/material.dart';

import '../../lyrics/lyrics_progress.dart';
import '../../lyrics/models/lyrics_line.dart';
import 'ik_estimated_word_preview.dart';
import 'ik_lyric_stage_style.dart';
import 'ik_lyrics_render_mode.dart';
import 'ik_playback_clock.dart';

/// 用媒体时钟绘制逐字颜色。仅有整句时间的歌词按句高亮。
class IkTimedLyricText extends StatefulWidget {
  const IkTimedLyricText({
    super.key,
    required this.line,
    required this.position,
    this.nextTimestamp,
    required this.playing,
    this.speed = 1,
    required this.style,
    required this.sungColor,
    required this.pendingColor,
    this.textAlign = TextAlign.center,
    this.playbackClock,
    this.playbackSongKey,
    this.lyricsOffset = Duration.zero,
    this.sessionKey,
    this.estimateUntimedWords = true,
    this.wordPreview = false,
    this.trackDuration,
    this.renderMode,
    this.maxLines,
    this.overflow,
    this.active,
    this.inactiveColor,
  });

  final LyricsLine line;
  final Duration position;
  final Duration? nextTimestamp;
  final bool playing;
  final double speed;
  final TextStyle style;
  final Color sungColor, pendingColor;
  final TextAlign textAlign;
  final IkPlaybackClockSource? playbackClock;
  final String? playbackSongKey;
  final Duration lyricsOffset;
  final Object? sessionKey;
  final bool estimateUntimedWords;
  final bool wordPreview;
  final Duration? trackDuration;
  final IkLyricsRenderMode? renderMode;
  final int? maxLines;
  final TextOverflow? overflow;

  /// 完整歌词页保留每行的文字状态，缺省沿用单行调用的高亮行为。
  final bool? active;
  final Color? inactiveColor;

  @override
  State<IkTimedLyricText> createState() => _IkTimedLyricTextState();
}

class _IkTimedLyricTextState extends State<IkTimedLyricText>
    with SingleTickerProviderStateMixin {
  static const _legacyWindow = Duration(milliseconds: 1100);
  late final _ticker = AnimationController(
    vsync: this,
    duration: _legacyWindow,
    animationBehavior: AnimationBehavior.preserve,
  );
  StreamSubscription<IkPlaybackClockSnapshot>? _subscription;
  IkPlaybackClockSnapshot? _snapshot;
  late List<int> _boundaries;
  late LyricsLine _timingLine;
  Duration _legacyHeld = Duration.zero;
  Duration? _pausedPosition;
  bool _reduceMotion = false;

  bool get _estimateWords => widget.renderMode == null
      ? widget.estimateUntimedWords
      : widget.renderMode == IkLyricsRenderMode.estimated;

  bool get _showWordProgress =>
      widget.renderMode != IkLyricsRenderMode.line &&
      (widget.line.hasWordTiming || _estimateWords);

  @override
  void initState() {
    super.initState();
    _indexText();
    _updateTimingLine();
    _ticker.addListener(_checkClockExpiry);
    _attachClock();
    _syncTicker();
  }

  void _indexText() {
    final ends = [0];
    for (final glyph in widget.line.text.characters) {
      ends.add(ends.last + glyph.length);
    }
    _boundaries = ends;
  }

  void _updateTimingLine() {
    _timingLine =
        (widget.wordPreview || widget.renderMode != null) && _estimateWords
        ? ikEstimatedWordTimingLine(
            widget.line,
            nextTimestamp: widget.nextTimestamp,
            trackDuration: widget.trackDuration,
          )
        : widget.line;
  }

  bool _belongsToSong(IkPlaybackClockSnapshot snapshot) =>
      widget.playbackSongKey != null &&
      snapshot.songKey == widget.playbackSongKey;

  bool _clockCanMoveAt(Duration elapsed) {
    final clock = widget.playbackClock;
    final snapshot = _snapshot;
    return clock != null &&
        snapshot != null &&
        widget.active != false &&
        widget.playing &&
        !_reduceMotion &&
        _showWordProgress &&
        _belongsToSong(snapshot) &&
        snapshot.motionEnabledAt(elapsed);
  }

  Duration _positionAt(Duration elapsed) {
    final snapshot = _snapshot;
    if (snapshot == null ||
        !_belongsToSong(snapshot) ||
        snapshot.status == IkPlaybackClockStatus.waitingMedia ||
        (snapshot.status == IkPlaybackClockStatus.unavailable &&
            snapshot.paused == null)) {
      return widget.position;
    }
    final position = _pausedPosition ?? snapshot.positionAt(elapsed);
    return applyLyricsOffset(position, widget.lyricsOffset);
  }

  void _attachClock() {
    _subscription?.cancel();
    _subscription = null;
    _pausedPosition = null;
    _snapshot = widget.playbackClock?.snapshot;
    if (!widget.playing && _snapshot != null) {
      _pausedPosition = _snapshot!.positionAt(widget.playbackClock!.elapsed);
    }
    final stream = widget.playbackClock?.snapshots;
    if (stream != null && widget.active != false) {
      _subscription = stream.listen((snapshot) {
        if (!mounted) return;
        setState(() {
          _snapshot = snapshot;
          if (snapshot.status != IkPlaybackClockStatus.sampled) {
            _pausedPosition = null;
          }
        });
        _syncTicker();
      });
    }
  }

  void _checkClockExpiry() {
    final clock = widget.playbackClock;
    if (clock != null && !_clockCanMoveAt(clock.elapsed)) {
      _ticker.stop();
    }
  }

  void _syncTicker() {
    if (widget.playbackClock == null) {
      if (widget.active == false ||
          !widget.playing ||
          _reduceMotion ||
          !_showWordProgress) {
        _ticker.stop();
      } else if (!_ticker.isAnimating && _ticker.value < 1) {
        _ticker.forward();
      }
      return;
    }
    if (_clockCanMoveAt(widget.playbackClock!.elapsed)) {
      if (!_ticker.isAnimating) _ticker.repeat();
    } else {
      _ticker.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncTicker();
  }

  @override
  void didUpdateWidget(IkTimedLyricText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final textChanged = oldWidget.line.text != widget.line.text;
    if (textChanged) _indexText();
    if (oldWidget.line != widget.line ||
        oldWidget.nextTimestamp != widget.nextTimestamp ||
        oldWidget.trackDuration != widget.trackDuration ||
        oldWidget.renderMode != widget.renderMode ||
        oldWidget.wordPreview != widget.wordPreview ||
        oldWidget.estimateUntimedWords != widget.estimateUntimedWords) {
      _updateTimingLine();
    }
    if (oldWidget.playbackClock != widget.playbackClock ||
        oldWidget.active != widget.active) {
      _attachClock();
    } else if (widget.playbackClock == null) {
      if (oldWidget.position != widget.position ||
          textChanged ||
          oldWidget.line.timestamp != widget.line.timestamp) {
        _legacyHeld = Duration.zero;
        _ticker.reset();
        _syncTicker();
      } else if (oldWidget.playing != widget.playing ||
          oldWidget.speed != widget.speed) {
        _legacyHeld += Duration(
          microseconds:
              (_ticker.value * _legacyWindow.inMicroseconds * oldWidget.speed)
                  .round(),
        );
        _ticker.reset();
        _syncTicker();
      }
    } else if (oldWidget.playing != widget.playing) {
      _pausedPosition = widget.playing
          ? null
          : _snapshot?.positionAt(widget.playbackClock!.elapsed);
    }
    if (oldWidget.playbackSongKey != widget.playbackSongKey ||
        oldWidget.sessionKey != widget.sessionKey ||
        textChanged ||
        oldWidget.line.timestamp != widget.line.timestamp) {
      _snapshot = widget.playbackClock?.snapshot;
      _pausedPosition = null;
    }
    _syncTicker();
  }

  int _clusterAt(double units) {
    var low = 0;
    var high = _boundaries.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (_boundaries[mid] <= units) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return low;
  }

  Widget _text(bool reduceMotion, {double activation = 1}) {
    final line = _timingLine;
    final clock = widget.playbackClock;
    final position = clock == null
        ? widget.position +
              _legacyHeld +
              Duration(
                microseconds:
                    (_ticker.value *
                            _legacyWindow.inMicroseconds *
                            widget.speed)
                        .round(),
              )
        : _positionAt(clock.elapsed);
    if (!_showWordProgress) {
      if (widget.active != null) {
        return Text(
          line.text,
          style: widget.style.copyWith(
            color: Color.lerp(
              widget.inactiveColor ?? widget.pendingColor,
              widget.sungColor,
              activation,
            ),
          ),
          textAlign: widget.textAlign,
          maxLines: widget.maxLines,
          overflow: widget.overflow,
          semanticsLabel: line.text,
        );
      }
      return TweenAnimationBuilder<Color?>(
        tween: ColorTween(begin: widget.pendingColor, end: widget.sungColor),
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        builder: (context, color, _) => Text(
          line.text,
          style: widget.style.copyWith(color: color),
          textAlign: widget.textAlign,
          maxLines: widget.maxLines,
          overflow: widget.overflow,
          semanticsLabel: line.text,
        ),
      );
    }
    final fraction = playedFraction(
      line,
      position,
      nextTimestamp: widget.nextTimestamp,
    );
    final count = _boundaries.length - 1;
    final units = fraction * line.text.length;
    final clusters = fraction * count;
    final index = line.hasWordTiming ? _clusterAt(units) : clusters.floor();
    final start = _boundaries[index];
    final end = index < count ? _boundaries[index + 1] : start;
    final part = end == start
        ? 0.0
        : line.hasWordTiming
        ? (units - start) / (end - start)
        : clusters - index;
    final sungColor = Color.lerp(
      widget.inactiveColor ?? widget.pendingColor,
      widget.sungColor,
      activation,
    )!;
    final pendingColor = Color.lerp(
      widget.inactiveColor ?? widget.pendingColor,
      widget.pendingColor,
      activation,
    )!;
    final currentColor = reduceMotion
        ? pendingColor
        : Color.lerp(
            pendingColor,
            sungColor,
            widget.wordPreview || widget.renderMode != null
                ? part * part * (3 - 2 * part)
                : part,
          )!;
    return Text.rich(
      TextSpan(
        children: [
          if (start > 0)
            TextSpan(
              text: line.text.substring(0, start),
              style: TextStyle(color: sungColor),
            ),
          if (end > start)
            TextSpan(
              text: line.text.substring(start, end),
              style: TextStyle(color: currentColor),
            ),
          if (end < line.text.length)
            TextSpan(
              text: line.text.substring(end),
              style: TextStyle(color: pendingColor),
            ),
        ],
      ),
      style: widget.style,
      textAlign: widget.textAlign,
      maxLines: widget.maxLines,
      overflow: widget.overflow,
      semanticsLabel: line.text,
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return AnimatedBuilder(
      animation: _ticker,
      builder: (_, _) {
        if (widget.active == null) return _text(reduceMotion);
        return TweenAnimationBuilder<double>(
          tween: Tween<double>(
            begin: widget.active! ? 1 : 0,
            end: widget.active! ? 1 : 0,
          ),
          duration: reduceMotion
              ? Duration.zero
              : IkLyricStageStyle.lineColorTransition,
          curve: IkLyricStageStyle.lineColorCurve,
          builder: (_, activation, _) =>
              _text(reduceMotion, activation: activation),
        );
      },
    );
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _ticker.removeListener(_checkClockExpiry);
    _ticker.dispose();
    super.dispose();
  }
}
