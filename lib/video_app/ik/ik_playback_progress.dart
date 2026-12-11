import 'package:flutter/material.dart';

import 'ik_lyrics_frame.dart';
import 'ik_playback_clock.dart';

/// 仅进度控件订阅媒体时间。保留调用方的布局、悬停提示和定位行为。
class IkPlaybackProgress extends StatefulWidget {
  const IkPlaybackProgress({
    super.key,
    required this.clock,
    required this.songKey,
    required this.fallback,
    required this.duration,
    required this.builder,
    this.onSeek,
    this.sliderKey,
    this.semanticFormatter,
  });

  final IkPlaybackClockSource? clock;
  final String? songKey;
  final Duration fallback, duration;
  final Widget Function(Duration position, Slider slider) builder;
  final ValueChanged<Duration>? onSeek;
  final Key? sliderKey;
  final String Function(double)? semanticFormatter;

  @override
  State<IkPlaybackProgress> createState() => _IkPlaybackProgressState();
}

class _IkPlaybackProgressState extends State<IkPlaybackProgress> {
  IkPlaybackClockDisplay? _display;
  bool _visible = false;
  Duration? _selected;
  int? _mediaGeneration, _seekGeneration;
  bool _dragging = false;

  void _bind() {
    _display?.dispose();
    final source = widget.clock;
    _display = _visible && widget.songKey != null && source != null
        ? IkPlaybackClockDisplay(source)
        : null;
    _display?.addListener((_) => setState(() {}), fireImmediately: false);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible =
        TickerMode.valuesOf(context).enabled &&
        Visibility.of(context) &&
        (ModalRoute.isCurrentOf(context) ?? true);
    if (visible != _visible) {
      _visible = visible;
      _bind();
    }
  }

  @override
  void didUpdateWidget(IkPlaybackProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.songKey != oldWidget.songKey ||
        widget.clock != oldWidget.clock) {
      _selected = null;
      _dragging = false;
      _bind();
    }
  }

  @override
  void dispose() {
    _display?.dispose();
    super.dispose();
  }

  void _seek(double value) {
    final target = Duration(milliseconds: value.round());
    final snapshot = widget.clock?.snapshot;
    setState(() {
      _selected = target;
      _mediaGeneration = snapshot?.mediaGeneration;
      _seekGeneration = snapshot?.seekGeneration;
    });
    widget.onSeek!(target);
  }

  @override
  Widget build(BuildContext context) {
    final display = _display?.sample;
    final snapshot = display?.snapshot;
    final current = snapshot != null && snapshot.songKey == widget.songKey;
    final pendingSelection =
        current &&
        snapshot.mediaGeneration == _mediaGeneration &&
        snapshot.seekGeneration == (_seekGeneration ?? -1) + 1 &&
        snapshot.pendingSeek;
    final useClock =
        current &&
        !snapshot.pendingSeek &&
        snapshot.status != IkPlaybackClockStatus.waitingMedia &&
        snapshot.status != IkPlaybackClockStatus.unavailable;
    final position =
        widget.clock != null &&
            _selected != null &&
            (_dragging || pendingSelection)
        ? _selected!
        : useClock
        ? snapshot.positionAt(display!.elapsed)
        : widget.fallback;
    final max = widget.duration.inMilliseconds.toDouble().clamp(
      1.0,
      double.infinity,
    );
    return widget.builder(
      position,
      Slider(
        key: widget.sliderKey,
        value: position.inMilliseconds.toDouble().clamp(0.0, max),
        max: max,
        semanticFormatterCallback: widget.semanticFormatter,
        onChangeStart: widget.onSeek == null
            ? null
            : (value) => setState(() {
                _dragging = true;
                _selected = Duration(milliseconds: value.round());
              }),
        onChanged: widget.onSeek == null ? null : _seek,
        onChangeEnd: widget.onSeek == null
            ? null
            : (_) => setState(() => _dragging = false),
      ),
    );
  }
}
