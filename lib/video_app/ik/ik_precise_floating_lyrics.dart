import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/floating_lyrics/data/floating_lyrics_models.dart';
import '../../features/floating_lyrics/data/floating_lyrics_service.dart';
import '../../features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../lyrics/lyrics_progress.dart';
import '../../lyrics/models/lyrics_line.dart';
import 'ik_desktop_lyrics_style.dart';
import 'ik_estimated_word_preview.dart';
import 'ik_floating_lyrics.dart';
import 'ik_lyrics_frame.dart';
import 'ik_lyrics_render_mode.dart';
import 'ik_overlay_highlight.dart';
import 'ik_playback_clock.dart';
import 'ik_smooth_lyrics_presentation.dart';
import 'ik_windows_preview.dart';

final ikPreciseLyricsReduceMotionProvider = Provider<bool>(
  (ref) => false,
  dependencies: const [],
);

Map<String, Object?> _request(Ref ref, FloatingLyricsSettings settings) {
  final frame = ref.read(ikLyricsFrameProvider);
  final player = ref.read(playerProvider);
  final style = ref.read(ikDesktopLyricsStyleProvider);
  final reduceMotion = ref.read(ikPreciseLyricsReduceMotionProvider);
  final payload = frame.payload(
    playing: player.isPlaying,
    hasSong: player.currentSong != null,
  );
  final request = ikSmoothLyricsRequest(
    payload,
    settings,
    style,
    lineKey: frame.lineKey,
    motionEnabled: frame.motionEnabled,
    reduceMotion: reduceMotion,
  );
  final lines = frame.document?.lines;
  if (ikWindowsPagePreviewEnabled) {
    (request['windowsPresentation']! as Map<String, Object?>)['fontControls'] =
        true;
  }
  if (ikWindowsPagePreviewEnabled &&
      lines != null &&
      frame.index >= 0 &&
      frame.index < lines.length) {
    final presentation =
        request['windowsPresentation']! as Map<String, Object?>;
    final originalLine = lines[frame.index];
    final nextTimestamp = frame.index + 1 < lines.length
        ? lines[frame.index + 1].timestamp
        : null;
    final sweep = ref.read(_wordSweepProvider);
    final mode = ikWordLyricsPreview
        ? ref.read(ikLyricsRenderModeProvider)
        : null;
    final line =
        mode == IkLyricsRenderMode.estimated &&
            frame.document?.format != LyricsFormat.unknown
        ? sweep.timing.estimate(
            originalLine,
            nextTimestamp: nextTimestamp,
            trackDuration: player.duration,
          )
        : originalLine;
    // 原生的整行着色会覆盖扫色层，使用自选颜色绘制已唱部分。
    final animateWords =
        !reduceMotion && mode != IkLyricsRenderMode.line && line.hasWordTiming;
    presentation['currentLineColorExplicit'] = !animateWords;
    if (mode != null && !animateWords) {
      request['highlightProgress'] = 1.0;
      request['highlightRate'] = 0.0;
      request['highlightTimeline'] = const <double>[0, 1];
    } else if (animateWords) {
      final resolved = style.resolve(settings);
      if (settings.textColor == resolved.currentLineColor) {
        request['textColor'] = settings.textColor
            .withValues(alpha: settings.textColor.a * .48)
            .toARGB32();
      }
      sweep.measure(line, resolved.fontFamily);
      final estimated = !identical(line, originalLine);
      final fraction = estimated
          ? playedFraction(line, frame.position, nextTimestamp: nextTimestamp)
          : payload.highlightProgress;
      final progress = sweep.at(fraction);
      final next = sweep.at(
        estimated
            ? playedFraction(
                line,
                frame.position +
                    Duration(
                      microseconds: (50000 * (frame.speed ?? 0)).round(),
                    ),
                nextTimestamp: nextTimestamp,
              )
            : payload.highlightProgress + 50 * payload.highlightRate,
      );
      request['highlightProgress'] = progress;
      request['highlightRate'] = frame.motionEnabled
          ? ((next - progress) / 50).clamp(0.0, .01)
          : 0;
      final clock = ref.read(ikPlaybackClockProvider);
      if (clock != null) {
        final timeline = ikOverlayHighlightTimeline(
          frame,
          clock,
          mapFraction: sweep.at,
          timingLine: line,
        );
        request['highlightTimeline'] = timeline;
        request['highlightProgress'] = timeline[1];
      }
    }
  }
  return request;
}

final _wordSweepProvider = Provider<_WordSweep>((_) => _WordSweep());

class _WordSweep {
  final timing = IkOverlayWordTimingCache();
  LyricsLine? _line;
  String? _family;
  final _bounds = <({double offset, double width})>[];

  void measure(LyricsLine line, String family) {
    if (identical(line, _line) && family == _family) return;
    _line = line;
    _family = family;
    _bounds.clear();
    if (line.text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(
        text: line.text,
        style: TextStyle(
          fontFamily: family,
          fontWeight: FontWeight.bold,
          fontSize: 32,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    try {
      final words = line.words;
      var offset = 0;
      void addBoundary(int end) {
        final dx = painter
            .getOffsetForCaret(TextPosition(offset: end), Rect.zero)
            .dx;
        _bounds.add((
          offset: end / line.text.length,
          width: (dx / painter.width).clamp(0.0, 1.0),
        ));
        offset = end;
      }

      if (painter.width <= 0) return;
      if (words != null && words.map((word) => word.word).join() == line.text) {
        for (final word in words) {
          if (word.word.isNotEmpty) addBoundary(offset + word.word.length);
        }
      } else {
        // 只有整行时间时，沿用同一行的起止时间，以排版词边界渐亮。
        while (offset < line.text.length) {
          final end = painter.getWordBoundary(TextPosition(offset: offset)).end;
          addBoundary(
            end > offset
                ? end
                : painter.getOffsetAfter(offset) ?? line.text.length,
          );
        }
      }
    } finally {
      painter.dispose();
    }
  }

  double at(double fraction) {
    if (_bounds.isEmpty || fraction <= 0 || fraction >= 1) {
      return fraction.clamp(0.0, 1.0);
    }
    var start = (offset: 0.0, width: 0.0);
    for (final end in _bounds) {
      if (fraction <= end.offset) {
        final t = (fraction - start.offset) / (end.offset - start.offset);
        return start.width + (end.width - start.width) * t * t * (3 - 2 * t);
      }
      start = end;
    }
    return 1;
  }
}

final ikPreciseFloatingLyricsServiceProvider =
    Provider<IkPreciseFloatingLyricsService>((ref) {
      final service = IkPreciseFloatingLyricsService(
        FloatingLyricsService.withPayloadAdapter(
          (_, settings) => _request(ref, settings),
        ),
      );
      ref.onDispose(service.dispose);
      return service;
    }, dependencies: [ikPreciseLyricsReduceMotionProvider]);

class IkPreciseFloatingLyricsService {
  IkPreciseFloatingLyricsService(this._delegate) {
    _closeSubscription = _delegate.closedByUserStream.listen((_) {
      _generation++;
      _blocked = true;
      _shown = false;
    });
  }

  final FloatingLyricsService _delegate;
  static Object? _channelOwner;
  final Object _channelToken = Object();
  late final StreamSubscription<void> _closeSubscription;
  Future<void> _tail = Future<void>.value();
  int _generation = 0;
  bool _disposed = false;
  bool _blocked = false;
  bool _shown = false;

  int get generation => _generation;
  bool get isShown => _shown;
  bool get acceptsUpdates => !_disposed && !_blocked;
  Stream<void> get closedByUserStream => _delegate.closedByUserStream;
  Stream<bool> get lockChangedStream => _delegate.lockChangedStream;
  Stream<({int width, int height})> get windowResizedStream =>
      _delegate.windowResizedStream;
  Stream<({Color highlightColor, double fontSize})> get styleChangedStream =>
      _delegate.styleChangedStream;
  Stream<FloatingLyricsControl> get controlRequestedStream =>
      _delegate.controlRequestedStream;
  Stream<double> get positionChangedStream => _delegate.positionChangedStream;
  Stream<void> get settingsRequestedStream => _delegate.settingsRequestedStream;
  Stream<int> get fontStepStream => _delegate.fontStepStream;

  Future<bool> canDrawOverlays() =>
      _disposed ? Future<bool>.value(false) : _delegate.canDrawOverlays();
  Future<bool> openOverlaySettings() =>
      _disposed ? Future<bool>.value(false) : _delegate.openOverlaySettings();

  Future<bool> _enqueue(
    int generation,
    bool hidden,
    Future<bool> Function() operation,
  ) {
    final result = _tail.then((_) async {
      if (_disposed ||
          generation != _generation ||
          _blocked != hidden ||
          !identical(_channelOwner, _channelToken)) {
        return false;
      }
      final delivered = await operation();
      return !_disposed &&
          generation == _generation &&
          identical(_channelOwner, _channelToken) &&
          delivered;
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<bool> show(
    FloatingLyricsPayload payload,
    FloatingLyricsSettings settings,
  ) async {
    if (_disposed) return false;
    _channelOwner = _channelToken;
    final generation = ++_generation;
    _blocked = false;
    _shown = false;
    final delivered = await _enqueue(
      generation,
      false,
      () => _delegate.show(payload, settings),
    );
    if (!_disposed && generation == _generation) _shown = delivered;
    return delivered;
  }

  Future<bool> update(
    FloatingLyricsPayload payload,
    FloatingLyricsSettings settings,
  ) {
    if (!acceptsUpdates || !_shown) return Future<bool>.value(false);
    return _enqueue(
      _generation,
      false,
      () => _delegate.update(payload, settings),
    );
  }

  Future<bool> hide() {
    if (_disposed) return Future<bool>.value(false);
    _channelOwner ??= _channelToken;
    final generation = ++_generation;
    _blocked = true;
    _shown = false;
    return _enqueue(generation, true, _delegate.hide);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _blocked = true;
    _shown = false;
    unawaited(_closeSubscription.cancel());
    unawaited(
      _tail
          .then((_) {
            if (!identical(_channelOwner, _channelToken)) return false;
            _channelOwner = null;
            return _delegate.hide();
          })
          .catchError((Object _) => false),
    );
  }
}

final ikPreciseFloatingSyncProvider = Provider<IkPreciseFloatingSyncController>(
  (ref) {
    final controller = IkPreciseFloatingSyncController(
      ref,
      ref.watch(ikPreciseFloatingLyricsServiceProvider),
    );
    ref.onDispose(controller.dispose);
    unawaited(Future<void>.microtask(controller.sync));
    return controller;
  },
  dependencies: [
    ikPreciseFloatingLyricsServiceProvider,
    ikPreciseLyricsReduceMotionProvider,
  ],
);

class IkPreciseFloatingSyncController {
  IkPreciseFloatingSyncController(this._ref, this._service) {
    _showOnNextSync = _ref.read(floatingLyricsProvider).enabled;
    _subscriptions.add(
      _ref.listen<FloatingLyricsSettings>(floatingLyricsProvider, (
        before,
        next,
      ) {
        if (before?.enabled != next.enabled) {
          _generation++;
          _closed = false;
          _showOnNextSync = next.enabled;
          _signature = null;
        }
        unawaited(sync());
      }),
    );
    _subscriptions.add(
      _ref.listen(ikDesktopLyricsStyleProvider, (_, _) => unawaited(sync())),
    );
    _subscriptions.add(
      _ref.listen(
        ikPreciseLyricsReduceMotionProvider,
        (_, _) => unawaited(sync()),
      ),
    );
    if (ikWordLyricsPreview) {
      _subscriptions.add(
        _ref.listen(ikLyricsRenderModeProvider, (_, _) => unawaited(sync())),
      );
    }
    _subscriptions.add(
      _ref.listen(
        playerProvider.select((state) => (state.isPlaying, state.currentSong)),
        (_, _) => unawaited(_requestSync()),
      ),
    );
    _nativeSubscriptions.addAll([
      if (ikWindowsPagePreviewEnabled)
        _service.fontStepStream.listen(
          (step) => _persist(
            () => _ref
                .read(ikDesktopLyricsStyleProvider.notifier)
                .stepFontSize(step, _ref.read(floatingLyricsProvider).fontSize),
          ),
        ),
      _service.closedByUserStream.listen((_) => unawaited(_closedByUser())),
      _service.windowResizedStream.listen(
        (size) => _persist(
          () => _ref
              .read(floatingLyricsProvider.notifier)
              .setWindowSize(
                width: size.width.toDouble(),
                height: size.height.toDouble(),
              ),
        ),
      ),
      _service.lockChangedStream.listen(
        (locked) => _persist(
          () => _ref.read(floatingLyricsProvider.notifier).setLocked(locked),
        ),
      ),
      _service.styleChangedStream.listen(
        (style) => _persist(() async {
          final notifier = _ref.read(floatingLyricsProvider.notifier);
          await notifier.setHighlightColor(style.highlightColor);
          if (!_disposed) await notifier.setFontSize(style.fontSize);
        }),
      ),
      _service.positionChangedStream.listen(
        (position) => _persist(
          () =>
              _ref.read(floatingLyricsProvider.notifier).setPositionY(position),
        ),
      ),
      _service.controlRequestedStream.listen(
        (control) => _persist(() async {
          final player = _ref.read(playerProvider.notifier);
          switch (control) {
            case FloatingLyricsControl.playPause:
              await player.togglePlay();
              break;
            case FloatingLyricsControl.previous:
              await player.previousFromControl();
              break;
            case FloatingLyricsControl.next:
              await player.nextFromControl();
              break;
          }
        }),
      ),
    ]);
  }

  final Ref _ref;
  final IkPreciseFloatingLyricsService _service;
  final List<ProviderSubscription> _subscriptions = [];
  final List<StreamSubscription> _nativeSubscriptions = [];
  ProviderSubscription<IkLyricsFrame>? _frameSubscription;
  StreamSubscription<IkPlaybackClockSnapshot>? _clockSubscription;
  Future<void>? _inFlight;
  bool _queued = false;
  bool _disposed = false;
  bool _closed = false;
  bool _failed = false;
  bool _showOnNextSync = false;
  int _generation = 0;
  String? _signature;

  void _persist(Future<void> Function() operation) {
    if (_disposed) return;
    unawaited(() async {
      try {
        await operation();
      } catch (_) {
        if (!_disposed) _delivery(false);
      }
    }());
  }

  void _watchFrame(bool enabled) {
    if (!enabled) {
      unawaited(_clockSubscription?.cancel());
      _clockSubscription = null;
      _frameSubscription?.close();
      _frameSubscription = null;
    } else {
      _frameSubscription ??= _ref.listen<IkLyricsFrame>(
        ikLyricsFrameProvider,
        (_, _) => unawaited(_requestSync()),
      );
      if (ikWindowsPagePreviewEnabled) {
        _clockSubscription ??= _ref
            .read(ikPlaybackClockProvider)
            ?.snapshots
            .listen((_) {
              // Flutter 窗口最小化时不再绘帧；原生浮窗仍需消费音频采样。
              scheduleMicrotask(() {
                if (_frameSubscription != null) {
                  _ref.read(ikLyricsFrameProvider);
                }
              });
            });
      }
    }
  }

  void _delivery(bool success) {
    if (_disposed) return;
    _ref.read(ikFloatingFailureProvider.notifier).state = !success;
    _ref.read(ikDesktopLyricsStyleDeliveryFailedProvider.notifier).state =
        !success;
    _failed = !success;
    if (!success) _watchFrame(false);
  }

  Future<void> _closedByUser() async {
    if (_disposed) return;
    final generation = ++_generation;
    _closed = true;
    _signature = null;
    _showOnNextSync = false;
    _watchFrame(false);
    try {
      final pending = _service.hide();
      final serviceGeneration = _service.generation;
      await pending;
      if (!_disposed &&
          generation == _generation &&
          serviceGeneration == _service.generation) {
        await _ref.read(floatingLyricsProvider.notifier).setEnabled(false);
      }
    } catch (_) {
      if (!_disposed) _delivery(false);
    }
  }

  Future<void> sync() {
    if (_disposed) return Future<void>.value();
    _failed = false;
    _watchFrame(_ref.read(floatingLyricsProvider).enabled && !_closed);
    return _requestSync();
  }

  Future<void> _requestSync() {
    if (_disposed || _failed) return Future<void>.value();
    final active = _inFlight;
    if (active != null) {
      _queued = true;
      return active;
    }
    final finished = Completer<void>();
    _inFlight = finished.future;
    unawaited(() async {
      try {
        do {
          _queued = false;
          await _syncOnce();
        } while (_queued && !_disposed && !_failed);
      } catch (_) {
        _delivery(false);
      } finally {
        _inFlight = null;
        finished.complete();
      }
    }());
    return finished.future;
  }

  Future<void> _syncOnce() async {
    if (_disposed) return;
    final generation = _generation;
    final settings = _ref.read(floatingLyricsProvider);
    if (!settings.enabled) {
      _watchFrame(false);
      _signature = null;
      _showOnNextSync = false;
      final hidden = await _service.hide();
      if (!_disposed && generation == _generation) _delivery(hidden);
      return;
    }
    if (_closed || (!_service.acceptsUpdates && !_showOnNextSync)) return;
    final serviceGeneration = _service.generation;
    final allowed = await _service.canDrawOverlays();
    if (_disposed ||
        generation != _generation ||
        _closed ||
        serviceGeneration != _service.generation) {
      return;
    }
    if (!allowed) {
      _delivery(false);
      return;
    }
    final latestSettings = _ref.read(floatingLyricsProvider);
    if (!latestSettings.enabled) return;
    final signature = jsonEncode(
      _request(_ref, latestSettings)..remove('positionY'),
    );
    if (_signature == signature && _service.isShown) return;
    final frame = _ref.read(ikLyricsFrameProvider);
    final player = _ref.read(playerProvider);
    final payload = frame.payload(
      playing: player.isPlaying,
      hasSong: player.currentSong != null,
    );
    final delivered = _service.isShown
        ? await _service.update(payload, latestSettings)
        : _showOnNextSync
        ? await _service.show(payload, latestSettings)
        : false;
    if (_disposed ||
        generation != _generation ||
        _closed ||
        !_service.acceptsUpdates) {
      return;
    }
    _delivery(delivered);
    if (delivered) {
      _showOnNextSync = false;
      _signature = signature;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _queued = false;
    _watchFrame(false);
    for (final subscription in _subscriptions) {
      subscription.close();
    }
    for (final subscription in _nativeSubscriptions) {
      unawaited(subscription.cancel());
    }
  }
}
