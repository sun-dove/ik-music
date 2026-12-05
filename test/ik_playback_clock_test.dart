import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/ik_playback_clock_backend.dart';
import 'package:mconnect/features/player/data/media_kit_windows_audio_controller.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('LYRIC CLOCK T01 实际精细接缝保留全部五个亚秒样本', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    final positions = <int>[];
    for (final milliseconds in [10000, 10100, 10350, 10900, 11000]) {
      harness.backend.position = Duration(milliseconds: milliseconds);
      await harness.clock.sampleNow();
      positions.add(harness.clock.snapshot.position.inMilliseconds);
    }
    expect(positions, [10000, 10100, 10350, 10900, 11000]);
    expect(harness.clock.snapshot.songKey, 'qq:first');
  });

  for (final speed in [1.0, 1.5, 2.0]) {
    test('LYRIC CLOCK T02 $speed倍速只外推250毫秒单调窗口', () {
      final snapshot = IkPlaybackClockSnapshot(
        songKey: 'qq:first',
        position: const Duration(seconds: 10),
        observedAt: const Duration(seconds: 5),
        duration: const Duration(seconds: 30),
        speed: speed,
        paused: false,
        buffering: false,
        status: IkPlaybackClockStatus.sampled,
      );
      for (final elapsed in [0, 100, 249, 250, 251, 10000]) {
        final bounded = elapsed > 250 ? 250 : elapsed;
        expect(
          snapshot.positionAt(Duration(milliseconds: 5000 + elapsed)),
          Duration(microseconds: 10000000 + (bounded * 1000 * speed).round()),
        );
        expect(
          snapshot.motionEnabledAt(Duration(milliseconds: 5000 + elapsed)),
          elapsed < 250,
        );
      }
      expect(
        snapshot.positionAt(const Duration(seconds: 4)),
        const Duration(seconds: 10),
      );
      expect(snapshot.motionEnabledAt(const Duration(seconds: 4)), isFalse);
    });
  }

  test('LYRIC CLOCK T02 暂停缓冲未知速度未知状态都不自由跑表', () {
    final snapshots = [
      for (final speed in [null, 0.0, -1.0, double.nan, double.infinity])
        IkPlaybackClockSnapshot(
          songKey: 'qq:first',
          position: const Duration(seconds: 10),
          speed: speed,
          paused: false,
          buffering: false,
          status: IkPlaybackClockStatus.sampled,
        ),
      for (final status in IkPlaybackClockStatus.values)
        if (status != IkPlaybackClockStatus.sampled)
          IkPlaybackClockSnapshot(
            songKey: 'qq:first',
            position: const Duration(seconds: 10),
            speed: 1,
            paused: false,
            buffering: false,
            status: status,
          ),
      const IkPlaybackClockSnapshot(
        songKey: 'qq:first',
        position: Duration(seconds: 10),
        speed: 1,
        buffering: false,
        status: IkPlaybackClockStatus.sampled,
      ),
      const IkPlaybackClockSnapshot(
        songKey: 'qq:first',
        position: Duration(seconds: 10),
        speed: 1,
        paused: false,
        status: IkPlaybackClockStatus.sampled,
      ),
    ];
    for (final snapshot in snapshots) {
      expect(
        snapshot.positionAt(const Duration(seconds: 50)),
        const Duration(seconds: 10),
      );
      expect(snapshot.motionEnabledAt(Duration.zero), isFalse);
    }
    const tail = IkPlaybackClockSnapshot(
      songKey: 'qq:first',
      position: Duration(milliseconds: 29900),
      duration: Duration(seconds: 30),
      paused: false,
      buffering: false,
      speed: 2,
      status: IkPlaybackClockStatus.sampled,
    );
    expect(
      tail.positionAt(const Duration(seconds: 1)),
      const Duration(seconds: 30),
    );
    expect(tail.motionEnabledAt(const Duration(milliseconds: 50)), isFalse);
  });

  test('LYRIC CLOCK T02 暂停与缓冲期间立即冻结恢复只用新锚点', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    harness.backend.position = const Duration(seconds: 10);
    await harness.clock.sampleNow();
    harness.now = const Duration(milliseconds: 100);
    final pause = harness.binding.beginPause()!;
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.paused);
    harness.now = const Duration(seconds: 5);
    await harness.clock.sampleNow();
    expect(
      harness.clock.snapshot.positionAt(harness.now),
      const Duration(milliseconds: 10100),
    );
    harness.backend.paused = true;
    harness.binding.finishPause(pause);
    await pumpEventQueue();
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isFalse);
    harness.backend.paused = false;
    harness.backend.buffering = true;
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.buffering);
    harness.now = const Duration(seconds: 9);
    expect(
      harness.clock.snapshot.positionAt(harness.now),
      const Duration(seconds: 10),
    );
    harness.backend.buffering = false;
    harness.backend.position = const Duration(milliseconds: 10100);
    await harness.clock.sampleNow();
    expect(
      harness.clock.snapshot.positionAt(harness.now),
      const Duration(milliseconds: 10100),
    );
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isTrue);
  });

  test('LYRIC CLOCK T03 同URL重载必须取得新entry身份不接旧样本', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    harness.backend.position = const Duration(seconds: 10);
    await harness.clock.sampleNow();
    final previous = harness.clock.snapshot.mediaGeneration;
    await harness.load(entryId: '1', songKey: 'qq:first');
    expect(harness.clock.snapshot.mediaGeneration, greaterThan(previous));
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.unavailable);
    expect(harness.clock.snapshot.position, Duration.zero);
    harness.backend.entryId = '2';
    harness.backend.position = const Duration(milliseconds: 100);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.sampled);
    expect(harness.clock.snapshot.position, const Duration(milliseconds: 100));
  });

  test('LYRIC CLOCK T02 暂停命令失败后同媒体新实际样本仍能恢复', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    harness.backend.position = const Duration(seconds: 10);
    await harness.clock.sampleNow();
    final request = harness.binding.beginPause()!;
    harness.binding.finishPause(request, succeeded: false);
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isFalse);
    await pumpEventQueue();
    harness.backend.position = const Duration(seconds: 20);
    harness.now = const Duration(seconds: 9);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.position, const Duration(seconds: 20));
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.sampled);
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isTrue);
  });

  test('LYRIC CLOCK T03 换曲换平台和控制器重建都拒晚到读数', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    final pending = Completer<IkPlaybackClockReading?>();
    final oldReading = harness.backend.reading();
    harness.backend.pending = pending;
    final sampling = harness.clock.sampleNow();
    await pumpEventQueue();
    final generation = harness.binding.beginMedia(
      songKey: 'netease:first',
      url: _url,
      isCurrent: () => true,
    );
    harness.backend.entryId = '2';
    harness.binding.loaded(generation);
    pending.complete(oldReading);
    await sampling;
    expect(harness.clock.snapshot.songKey, 'netease:first');
    expect(harness.clock.snapshot.position, Duration.zero);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.sampled);
    final oldBinding = harness.binding;
    final replacement = _Backend()..entryId = '3';
    harness.binding = harness.clock.attach(replacement);
    final replacementGeneration = harness.binding.beginMedia(
      songKey: 'qq:replacement',
      url: _url,
      isCurrent: () => true,
    );
    harness.binding.loaded(replacementGeneration);
    await pumpEventQueue();
    oldBinding.dispose();
    expect(harness.clock.snapshot.songKey, 'qq:replacement');
    expect(harness.clock.snapshot.status, IkPlaybackClockStatus.sampled);
  });

  for (final target in [
    const Duration(seconds: 20),
    const Duration(seconds: 2),
  ]) {
    test('LYRIC CLOCK T03 跳转到${target.inSeconds}秒不把目标当已播事实', () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      await harness.load();
      harness.backend.position = const Duration(seconds: 10);
      await harness.clock.sampleNow();
      final request = harness.binding.beginSeek(target)!;
      expect(harness.clock.snapshot.position, const Duration(seconds: 10));
      expect(harness.clock.snapshot.pendingSeek, isTrue);
      harness.binding.finishSeek(request, succeeded: true);
      await pumpEventQueue();
      expect(harness.clock.snapshot.pendingSeek, isTrue);
      harness.backend.position = target;
      harness.backend.seeking = true;
      await harness.clock.sampleNow();
      expect(harness.clock.snapshot.position, const Duration(seconds: 10));
      harness.backend.seeking = false;
      await harness.clock.sampleNow();
      expect(harness.clock.snapshot.position, target);
      expect(harness.clock.snapshot.pendingSeek, isFalse);
      expect(harness.clock.snapshot.seekGeneration, 1);
    });
  }

  test('LYRIC CLOCK T03 连续seek与失败回执不能解除新seek等待', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    final first = harness.binding.beginSeek(const Duration(seconds: 20))!;
    final second = harness.binding.beginSeek(const Duration(seconds: 2))!;
    harness.binding.finishSeek(first, succeeded: false);
    harness.backend.position = const Duration(seconds: 20);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.position, Duration.zero);
    expect(harness.clock.snapshot.seekGeneration, 2);
    harness.binding.finishSeek(second, succeeded: true);
    await pumpEventQueue();
    expect(harness.clock.snapshot.pendingSeek, isTrue);
    harness.backend.position = const Duration(seconds: 2);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.pendingSeek, isFalse);
  });

  test('LYRIC CLOCK T03 两倍速seek已见原生seeking完成后接受迟到实际位置', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    harness.backend.speed = 2;
    await harness.load();
    harness.backend.position = const Duration(seconds: 10);
    await harness.clock.sampleNow();
    final request = harness.binding.beginSeek(const Duration(seconds: 20))!;
    harness.backend.seeking = true;
    harness.binding.finishSeek(request, succeeded: true);
    await pumpEventQueue();
    expect(harness.clock.snapshot.pendingSeek, isTrue);
    expect(harness.clock.snapshot.position, const Duration(seconds: 10));
    harness.now = const Duration(milliseconds: 300);
    harness.backend.seeking = false;
    harness.backend.position = const Duration(milliseconds: 20600);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.pendingSeek, isFalse);
    expect(
      harness.clock.snapshot.position,
      const Duration(milliseconds: 20600),
    );
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isTrue);
  });

  test('LYRIC CLOCK T03 未见原生seek开始不按经过时间猜测旧位置为成功', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    harness.backend.speed = 2;
    await harness.load();
    harness.backend.position = const Duration(seconds: 20);
    await harness.clock.sampleNow();
    final request = harness.binding.beginSeek(const Duration(seconds: 2))!;
    harness.binding.finishSeek(request, succeeded: true);
    await pumpEventQueue();
    harness.now = const Duration(seconds: 30);
    await harness.clock.sampleNow();
    expect(harness.clock.snapshot.pendingSeek, isTrue);
    expect(harness.clock.snapshot.position, const Duration(seconds: 20));
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isFalse);
  });

  test('LYRIC CLOCK T03 旧后端读取未返回不阻塞替换后的新控制器', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    final pending = Completer<IkPlaybackClockReading?>();
    final previous = harness.backend.reading();
    harness.backend.pending = pending;
    final sampling = harness.clock.sampleNow();
    await pumpEventQueue();
    final replacement = _Backend()
      ..entryId = '3'
      ..position = const Duration(seconds: 3);
    harness.binding = harness.clock.attach(replacement);
    final generation = harness.binding.beginMedia(
      songKey: 'qq:replacement',
      url: _url,
      isCurrent: () => true,
    );
    harness.binding.loaded(generation);
    await pumpEventQueue();
    expect(harness.clock.snapshot.songKey, 'qq:replacement');
    expect(harness.clock.snapshot.position, const Duration(seconds: 3));
    pending.complete(previous);
    await sampling;
    expect(harness.clock.snapshot.position, const Duration(seconds: 3));
  });

  test('LYRIC CLOCK T03 当前有效token失效不能发布在途样本', () async {
    final harness = _Harness();
    addTearDown(harness.dispose);
    await harness.load();
    final pending = Completer<IkPlaybackClockReading?>();
    final reading = harness.backend.reading();
    harness.backend.pending = pending;
    final sequence = harness.clock.snapshot.sequence;
    final sampling = harness.clock.sampleNow();
    await pumpEventQueue();
    harness.current = false;
    pending.complete(reading);
    await sampling;
    expect(harness.clock.snapshot.sequence, sequence);
    harness.clock.invalidateMedia();
    expect(harness.clock.snapshot.songKey, isNull);
    expect(harness.clock.snapshot.motionEnabledAt(harness.now), isFalse);
  });

  test('LYRIC CLOCK T04 无订阅不启动采样取消订阅停止计时', () async {
    final backend = _Backend();
    final clock = IkPlaybackClockController(
      sampleInterval: const Duration(milliseconds: 5),
    );
    StreamSubscription<IkPlaybackClockSnapshot>? subscription;
    try {
      final binding = clock.attach(backend);
      final generation = binding.beginMedia(
        songKey: 'qq:first',
        url: _url,
        isCurrent: () => true,
      );
      binding.loaded(generation);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.reads, 0);
      final sampledTwice = Completer<void>();
      subscription = clock.snapshots.listen((snapshot) {
        if (snapshot.status == IkPlaybackClockStatus.sampled &&
            backend.reads >= 2 &&
            !sampledTwice.isCompleted) {
          sampledTwice.complete();
        }
      });
      await sampledTwice.future.timeout(const Duration(seconds: 2));
      expect(backend.reads, greaterThanOrEqualTo(2));
      await subscription.cancel();
      subscription = null;
      final stoppedAt = backend.reads;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(backend.reads, stoppedAt);
      await clock.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.reads, stoppedAt);
    } finally {
      await subscription?.cancel();
      await clock.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('LYRIC CLOCK T04 旧后端不实现可选能力也不创建额外播放器', () async {
    var created = 0;
    final controller = MediaKitWindowsAudioController(
      backendFactory: () {
        created++;
        throw StateError('只读时钟不应为了观测创建后端');
      },
    );
    addTearDown(controller.dispose);
    expect(await controller.readPlaybackClockIdentity(_url), isNull);
    expect(created, 0);
  });

  test('LYRIC CLOCK T03 原生property读数检查身份与状态首尾一致', () async {
    final properties = _properties();
    final reader = IkNativePlaybackClockReader(
      (property) async => properties[property] ?? '',
    );
    final identity = await reader.readPlaybackClockIdentity(_url);
    expect(identity, isNotNull);
    final reading = await reader.readPlaybackClock(identity!);
    expect(reading?.position, const Duration(milliseconds: 10100));
    expect(reading?.speed, 1.5);
    expect(reading?.paused, isFalse);
    properties['playlist/0/id'] = '2';
    expect(await reader.readPlaybackClock(identity), isNull);
    final nextIdentity = await reader.readPlaybackClockIdentity(_url);
    expect(nextIdentity, isNot(identity));
    properties['playlist/0/filename'] = 'https://example.test/other.mp3';
    expect(await reader.readPlaybackClockIdentity(_url), isNull);
  });

  test('LYRIC CLOCK T03 原生快照读取中发生换媒体或缓冲拒混合读数', () async {
    for (final changed in ['playlist/0/id', 'paused-for-cache']) {
      final properties = _properties();
      var mutate = false;
      final reader = IkNativePlaybackClockReader((property) async {
        if (mutate && property == 'time-pos') {
          properties[changed] = changed == 'playlist/0/id' ? '2' : 'yes';
        }
        return properties[property] ?? '';
      });
      final identity = await reader.readPlaybackClockIdentity(_url);
      mutate = true;
      expect(await reader.readPlaybackClock(identity!), isNull);
    }
  });

  test('LYRIC CLOCK T03 原生未知属性不得伪装为已知速度与缓冲', () async {
    final properties = _properties()
      ..remove('speed')
      ..remove('paused-for-cache')
      ..remove('seeking');
    final reader = IkNativePlaybackClockReader(
      (property) async => properties[property] ?? '',
    );
    final identity = await reader.readPlaybackClockIdentity(_url);
    final reading = await reader.readPlaybackClock(identity!);
    expect(reading?.position, const Duration(milliseconds: 10100));
    expect(reading?.speed, isNull);
    expect(reading?.buffering, isNull);
    expect(reading?.seeking, isNull);
  });

  test('LYRIC CLOCK T03 可选原生属性抛错仍保留实际样本但不猜状态', () async {
    final properties = _properties();
    final reader = IkNativePlaybackClockReader((property) async {
      if ([
        'duration',
        'speed',
        'paused-for-cache',
        'seeking',
      ].contains(property)) {
        throw UnsupportedError(property);
      }
      return properties[property] ?? '';
    });
    final identity = await reader.readPlaybackClockIdentity(_url);
    final reading = await reader.readPlaybackClock(identity!);
    expect(reading?.position, const Duration(milliseconds: 10100));
    expect(reading?.duration, isNull);
    expect(reading?.speed, isNull);
    expect(reading?.buffering, isNull);
    expect(reading?.seeking, isNull);
  });

  test('LYRIC CLOCK T03 本地file URI与Windows长路径只作内部等值校验', () async {
    final properties = _properties()
      ..['playlist/0/filename'] = r'\\?\D:\Music\clock.mp3';
    final reader = IkNativePlaybackClockReader(
      (property) async => properties[property] ?? '',
    );
    expect(
      await reader.readPlaybackClockIdentity('file:///D:/Music/clock.mp3'),
      isNotNull,
    );
    expect(
      await reader.readPlaybackClockIdentity('file:///D:/Music/other.mp3'),
      isNull,
    );
  });
}

const _url = 'https://example.test/clock.mp3';

Map<String, String> _properties() => {
  'playlist/count': '1',
  'playlist-playing-pos': '0',
  'playlist/0/id': '1',
  'playlist/0/filename': _url,
  'time-pos': '10.100000',
  'duration': '30.000000',
  'speed': '1.5',
  'pause': 'no',
  'paused-for-cache': 'no',
  'seeking': 'no',
  'eof-reached': 'no',
  'idle-active': 'no',
  'core-idle': 'no',
};

class _Backend implements IkPlaybackClockBackend {
  String entryId = '1';
  Duration position = Duration.zero;
  bool? paused = false;
  bool? buffering = false;
  bool? seeking = false;
  double speed = 1;
  int reads = 0;
  Completer<IkPlaybackClockReading?>? pending;

  IkPlaybackClockReading reading() => IkPlaybackClockReading(
    identity: IkPlaybackClockIdentity(owner: this, entryId: entryId),
    position: position,
    duration: const Duration(seconds: 30),
    speed: speed,
    paused: paused,
    buffering: buffering,
    seeking: seeking,
    completed: false,
    idle: false,
    coreIdle: false,
  );

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) async => IkPlaybackClockIdentity(owner: this, entryId: entryId);

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) async {
    reads++;
    final operation = pending;
    pending = null;
    if (operation != null) return operation.future;
    return reading();
  }
}

class _Harness {
  _Harness() {
    clock = IkPlaybackClockController(
      monotonicNow: () => now,
      sampleInterval: Duration.zero,
    );
    binding = clock.attach(backend);
    subscription = clock.snapshots.listen((_) {});
  }

  Duration now = Duration.zero;
  bool current = true;
  final _Backend backend = _Backend();
  late final IkPlaybackClockController clock;
  late IkPlaybackClockBinding binding;
  late final StreamSubscription<IkPlaybackClockSnapshot> subscription;

  Future<void> load({String entryId = '1', String songKey = 'qq:first'}) async {
    backend.entryId = entryId;
    final generation = binding.beginMedia(
      songKey: songKey,
      url: _url,
      isCurrent: () => current,
    );
    binding.loaded(generation);
    await pumpEventQueue();
  }

  Future<void> dispose() async {
    await subscription.cancel();
    await clock.dispose();
  }
}
