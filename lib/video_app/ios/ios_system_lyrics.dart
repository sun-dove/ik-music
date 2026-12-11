import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../../features/player/presentation/providers/lyrics_offset_provider.dart';
import '../../features/player/presentation/providers/lyrics_provider.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import '../../lyrics/models/lyrics_line.dart';
import '../ik/ik_impulse_runtime.dart';
import '../ik/ik_playback_clock.dart';
import '../ik/ik_player_lyrics_style.dart';
import '../ik/ik_windows_preview.dart';
import '../ik/mobile/ik_mobile_lyric_fonts.dart';

final iosSystemLyricsProvider = ChangeNotifierProvider<IosSystemLyrics>(
  (ref) => IosSystemLyrics(ref),
);

class IosSystemLyrics extends ChangeNotifier {
  IosSystemLyrics(this.ref) {
    channel.setMethodCallHandler(_incoming);
    _ready = _initialize();
    ref.listen(playerProvider, (_, next) {
      final previous = _player;
      _player = next;
      final changed =
          previous == null ||
          previous.currentSong != next.currentSong ||
          previous.isPlaying != next.isPlaying ||
          previous.isTransitioning != next.isTransitioning ||
          previous.playbackSpeed != next.playbackSpeed ||
          previous.error != next.error;
      if (changed || (_listening && _clock == null)) {
        unawaited(_sync(force: changed));
      }
    }, fireImmediately: true);
  }

  final Ref ref;
  static const channel = MethodChannel('ik.music/ios.systemLyrics');
  final _owner = DateTime.now().microsecondsSinceEpoch.toString();
  final _elapsed = Stopwatch()..start();
  late final Future<void> _ready;
  PlayerState? _player;
  bool _connected = false, _closed = false, _listening = false;
  bool pipSupported = false, pipPrepared = false, pipActive = false;
  bool lockAllowed = false, lockActive = false, busy = false;
  String pipPhase = 'idle';
  String message = '';
  VoidCallback? openPlayer;
  int _revision = 0;
  String? _sentKey;
  LyricsDocument? _sentDocument;
  String? _sentStatus;
  IkPlaybackClockSource? _clock;
  StreamSubscription<IkPlaybackClockSnapshot>? _clockSubscription;
  final _listeners = <ProviderSubscription<dynamic>>[];
  Object? _clockIdentity;
  Duration? _lastTick;
  StreamSubscription<BoxEvent>? _appearanceChanges;
  Map<String, Object?>? _appearance, _sentAppearance;

  Future<void> _initialize() async {
    try {
      final result = await channel.invokeMapMethod<String, dynamic>('ready', {
        'owner': _owner,
      });
      if (_closed || result == null) return;
      _connected = true;
      _state(result);
      await _sync(force: true);
    } on MissingPluginException {
      _error('此安装包未包含 iPhone 系统歌词组件');
    } on PlatformException catch (e) {
      _error(e.message ?? '无法连接系统歌词');
    }
  }

  void _error(String value) {
    if (_closed) return;
    message = value;
    notifyListeners();
  }

  Future<dynamic> _incoming(MethodCall call) async {
    if (_closed) return false;
    final data = Map<String, dynamic>.from(call.arguments as Map);
    if (call.method == 'state') {
      _state(data);
      return true;
    }
    if (call.method != 'command') return false;
    if (data['action'] == 'open') {
      openPlayer?.call();
      return openPlayer != null;
    }
    final state = ref.read(playerProvider);
    final song = state.currentSong;
    if (song == null || data['key'] != lyricsOffsetSongKey(song)) return false;
    final player = ref.read(playerProvider.notifier);
    switch (data['action']) {
      case 'toggle':
        await player.togglePlay();
      case 'play':
        if (!state.isPlaying) await player.togglePlay();
      case 'pause':
        if (state.isPlaying) await player.pause();
      case 'previous':
        await player.previousFromControl();
      case 'next':
        await player.nextFromControl();
      case 'seek':
        final seconds = data['position'];
        if (seconds is! num || !seconds.isFinite) return false;
        await player.seek(Duration(microseconds: (seconds * 1000000).round()));
      default:
        return false;
    }
    return true;
  }

  void _state(Map<dynamic, dynamic> data) {
    if (_closed) return;
    pipSupported = data['pipSupported'] == true;
    pipPrepared = data['pipPrepared'] == true;
    pipActive = data['pipActive'] == true;
    pipPhase =
        data['pipPhase'] as String? ??
        (pipActive
            ? 'active'
            : pipPrepared
            ? 'preparing'
            : 'idle');
    lockAllowed = data['lockAllowed'] == true;
    lockActive = data['lockActive'] == true;
    message = data['message'] as String? ?? '';
    _listen(pipPrepared || lockActive || busy);
    notifyListeners();
  }

  void _listen(bool active) {
    if (_listening == active) return;
    _listening = active;
    if (!active) {
      for (final listener in _listeners) {
        listener.close();
      }
      _listeners.clear();
      unawaited(_clockSubscription?.cancel());
      _clockSubscription = null;
      _clock = null;
      _sentKey = null;
      _sentDocument = null;
      _sentStatus = null;
      unawaited(_appearanceChanges?.cancel());
      _appearanceChanges = null;
      _appearance = null;
      _sentAppearance = null;
      return;
    }
    _listeners.add(
      ref.listen(lyricsProvider, (_, _) => unawaited(_sync(force: true))),
    );
    _listeners.add(
      ref.listen(lyricsOffsetProvider, (_, _) => unawaited(_sync(force: true))),
    );
    if (ikClearImpulsePreviewEnabled) {
      _listeners.add(
        ref.listen(
          ikImpulseRuntimeProvider.select((s) => s.effectiveDelay),
          (_, _) => unawaited(_sync(force: true)),
        ),
      );
    }
    _clock = ref.read(ikMobilePlaybackClockProvider);
    _clockIdentity = null;
    _lastTick = null;
    _clockSubscription = _clock?.snapshots.listen((tick) {
      final identity = (
        tick.songKey,
        tick.mediaGeneration,
        tick.seekGeneration,
        tick.status,
        tick.speed,
        tick.paused,
        tick.buffering,
      );
      final change = identity != _clockIdentity;
      final now = _elapsed.elapsed;
      if (!change &&
          _lastTick != null &&
          now - _lastTick! < const Duration(seconds: 1)) {
        return;
      }
      _clockIdentity = identity;
      _lastTick = now;
      unawaited(_sync(force: change));
    });
    if (Hive.isBoxOpen('settings')) {
      final box = Hive.box('settings');
      _readAppearance(box);
      _appearanceChanges = box.watch().listen((event) {
        if (event.key == IkPlayerLyricsPreferences.key ||
            event.key == ikMobileAppFontPreference) {
          _readAppearance(box);
          unawaited(_sync(force: true));
        }
      });
    }
  }

  void _readAppearance(Box box) {
    final preferences = IkPlayerLyricsPreferences(box);
    final style = preferences.value;
    preferences.dispose();
    final fonts = IkMobileLyricFonts(box);
    final family = fonts.resolveFamily(style.fontFamily ?? fonts.appFamily);
    final appearance = <String, Object?>{
      ...style.toJson(),
      'fontFamily': ?family,
      if (family == _appearance?['fontFamily'] &&
          _appearance?['fontFile'] != null)
        'fontFile': _appearance!['fontFile'],
    };
    _appearance = appearance;
    if (family != null &&
        family != IkMobileLyricFonts.pingFangFamily &&
        fonts.manages(family) &&
        !appearance.containsKey('fontFile')) {
      unawaited(_resolveFont(fonts, family, appearance));
    }
  }

  Future<void> _resolveFont(
    IkMobileLyricFonts fonts,
    String family,
    Map<String, Object?> appearance,
  ) async {
    try {
      final file = await fonts.nativeFile(family);
      if (_closed || !identical(_appearance, appearance)) return;
      _appearance = {...appearance, 'fontFile': file.path};
      await _sync(force: true);
    } on Object {
      if (identical(_appearance, appearance)) _error('画中画无法读取所选字体，当前使用系统字体');
    }
  }

  Future<void> _sync({required bool force}) async {
    if (!_connected || _closed) return;
    final player = ref.read(playerProvider);
    final song = player.currentSong;
    final key = song == null ? '' : lyricsOffsetSongKey(song);
    final raw = _listening && song != null ? ref.read(lyricsProvider) : null;
    final doc = raw != null && !raw.isLoading && !raw.hasError
        ? raw.valueOrNull
        : null;
    final status = player.error != null
        ? '播放失败'
        : player.isTransitioning || raw?.isLoading == true
        ? '正在载入歌词'
        : raw?.hasError == true
        ? '歌词暂不可用'
        : '暂无歌词';
    final includeLines =
        _listening &&
        (key != _sentKey ||
            !identical(doc, _sentDocument) ||
            _sentStatus != status);
    final clock = _clock;
    final tick = clock?.snapshot;
    final matching =
        tick != null &&
        tick.songKey == key &&
        tick.status != IkPlaybackClockStatus.unavailable &&
        tick.status != IkPlaybackClockStatus.waitingMedia;
    final position = matching
        ? tick.positionAt(clock!.elapsed)
        : player.position;
    final running =
        player.isPlaying &&
        !player.isTransitioning &&
        player.error == null &&
        (clock == null ||
            (matching &&
                tick.status == IkPlaybackClockStatus.sampled &&
                tick.paused == false &&
                tick.buffering == false &&
                !tick.pendingSeek));
    final offset = !_listening
        ? Duration.zero
        : ref.read(lyricsOffsetProvider) -
              (ikClearImpulsePreviewEnabled
                  ? ref.read(ikImpulseRuntimeProvider).effectiveDelay
                  : Duration.zero);
    double seconds(Duration duration) => duration.inMicroseconds / 1000000;
    final revision = ++_revision;
    final appearance = _appearance;
    final packet = <String, Object?>{
      'owner': _owner,
      'revision': revision,
      'key': key,
      'title': song?.name ?? '',
      'artist': song?.artistNames ?? '',
      'position': seconds(position),
      'playing':
          player.isPlaying && !player.isTransitioning && player.error == null,
      'duration': seconds(
        matching ? tick.duration ?? player.duration : player.duration,
      ),
      'offset': seconds(offset),
      'speed': running
          ? (matching
                ? tick.speed ?? player.playbackSpeed
                : player.playbackSpeed)
          : 0.0,
      'statusText': status,
      'discontinuity': force,
      if (appearance != null && !identical(appearance, _sentAppearance))
        'style': appearance,
      if (includeLines)
        'lines': [
          for (final line in doc?.lines ?? const <LyricsLine>[])
            {
              'time': seconds(line.timestamp),
              'text': line.text,
              'translation': line.translation ?? '',
              if (line.hasWordTiming)
                'words': [
                  for (final word in line.words!)
                    {
                      'word': word.word,
                      'start': seconds(word.start),
                      'duration': seconds(word.duration),
                    },
                ],
            },
        ],
    };
    _sentAppearance = appearance;
    if (includeLines) {
      _sentKey = key;
      _sentDocument = doc;
      _sentStatus = status;
    }
    try {
      await channel.invokeMethod<bool>('sync', packet);
    } on PlatformException catch (e) {
      if (revision == _revision) {
        _sentKey = null;
        _sentAppearance = null;
        _error(e.message ?? '歌词同步失败');
      }
    }
  }

  Future<void> refresh() async {
    await _ready;
    if (!_connected || _closed) return;
    try {
      final data = await channel.invokeMapMethod<String, dynamic>('state');
      if (data != null) _state(data);
    } on PlatformException catch (e) {
      _error(e.message ?? '无法读取系统歌词状态');
    }
  }

  Future<void> action(String method) async {
    await _ready;
    if (!_connected || _closed || busy) return;
    busy = true;
    message = '';
    _listen(true);
    notifyListeners();
    try {
      await _sync(force: true);
      final data = await channel.invokeMapMethod<String, dynamic>(method);
      if (data != null) _state(data);
    } on PlatformException catch (e) {
      _error(e.message ?? '系统未能完成操作');
    } finally {
      if (!_closed) {
        busy = false;
        _listen(pipPrepared || lockActive);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _closed = true;
    _listen(false);
    channel.setMethodCallHandler(null);
    super.dispose();
  }
}

class IosSystemLyricsControls extends ConsumerWidget {
  const IosSystemLyricsControls({super.key, this.onOpenPlayer});
  final VoidCallback? onOpenPlayer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lyrics = ref.watch(iosSystemLyricsProvider);
    final hasSong = ref.watch(
      playerProvider.select((s) => s.currentSong != null),
    );
    final pipDescription = switch (lyrics.pipPhase) {
      'active' => '正在其他 App 上方显示歌词',
      'starting' => '系统正在开启画中画',
      'stopping' => '系统正在关闭画中画',
      'ready' => '可在预览窗口点击“开启画中画歌词”',
      'preparing' => '正在准备系统画中画',
      _ =>
        !lyrics.pipSupported
            ? '当前设备或安装包不支持画中画'
            : hasSong
            ? '打开预览后，可启动系统画中画'
            : '选一首歌曲后即可开启',
    };
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            title: const Text('画中画歌词'),
            subtitle: Text(pipDescription),
            trailing: Icon(
              lyrics.pipPrepared
                  ? Icons.stop_circle_outlined
                  : Icons.picture_in_picture_alt,
            ),
            enabled:
                !lyrics.busy &&
                lyrics.pipPhase != 'stopping' &&
                (lyrics.pipPrepared || (hasSong && lyrics.pipSupported)),
            onTap: () => lyrics.action(
              lyrics.pipPrepared ? 'stopPicture' : 'startPicture',
            ),
          ),
          ListTile(
            title: const Text('锁屏歌词'),
            subtitle: Text(
              lyrics.lockActive
                  ? '锁屏实时活动已开启'
                  : !lyrics.lockAllowed
                  ? '当前无法使用实时活动，请检查系统设置'
                  : hasSong
                  ? '在锁屏显示当前歌词'
                  : '选一首歌曲后即可开启',
            ),
            trailing: Icon(
              lyrics.lockActive
                  ? Icons.stop_circle_outlined
                  : Icons.lock_outline,
            ),
            enabled:
                !lyrics.busy &&
                (lyrics.lockActive || (hasSong && lyrics.lockAllowed)),
            onTap: () =>
                lyrics.action(lyrics.lockActive ? 'stopLock' : 'startLock'),
          ),
          if (lyrics.message.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Semantics(liveRegion: true, child: Text(lyrics.message)),
            ),
          if (onOpenPlayer != null)
            OutlinedButton(
              onPressed: onOpenPlayer,
              child: const Text('打开正在播放'),
            ),
        ],
      ),
    );
  }
}
