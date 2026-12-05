import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/player/data/ik_isolated_playback_clock_backend.dart';
import 'package:mconnect/features/player/data/ik_playback_clock_backend.dart';
import 'package:mconnect/video_app/ik/ik_playback_clock.dart';

const _url = 'https://example.test/clock.mp3';
const _position = Duration(milliseconds: 10100);
const _reading = IkPlaybackClockBatchResult(
  entryId: '1',
  position: _position,
  duration: Duration(seconds: 30),
  speed: 1.5,
  paused: false,
  buffering: false,
  seeking: false,
  completed: false,
  idle: false,
  coreIdle: false,
);

void main() {
  test('整批代理重建本机身份并传递全部状态，拒绝外部与旧entry身份', () async {
    var calls = 0;
    var result = _reading;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 21,
      runBatch: (request) async {
        calls++;
        expect(request.handle, 21);
        if (request.expectedUrl != null) expect(request.expectedUrl, _url);
        return result;
      },
    );
    addTearDown(backend.dispose);
    final identity = (await backend.readPlaybackClockIdentity(_url))!;
    expect(identical(identity.owner, backend), isTrue);
    final reading = (await backend.readPlaybackClock(identity))!;
    expect(reading.identity, same(identity));
    expect(reading.position, _position);
    expect(reading.duration, const Duration(seconds: 30));
    expect(reading.speed, 1.5);
    expect(reading.paused, isFalse);
    expect(reading.buffering, isFalse);
    expect(reading.seeking, isFalse);
    expect(reading.completed, isFalse);
    expect(reading.idle, isFalse);
    expect(reading.coreIdle, isFalse);
    expect(
      await backend.readPlaybackClock(
        IkPlaybackClockIdentity(owner: Object(), entryId: '1'),
      ),
      isNull,
    );
    expect(calls, 2);
    result = const IkPlaybackClockBatchResult(
      entryId: '2',
      position: _position,
    );
    expect(await backend.readPlaybackClock(identity), isNull);
    final replacement = (await backend.readPlaybackClockIdentity(_url))!;
    expect(replacement, isNot(identity));
    final unknown = (await backend.readPlaybackClock(replacement))!;
    expect(unknown.speed, isNull);
    expect(unknown.paused, isNull);
    expect(unknown.buffering, isNull);
  });

  test('并发批次串行，失败回执后可继续采样', () async {
    final first = Completer<IkPlaybackClockBatchResult?>();
    final second = Completer<IkPlaybackClockBatchResult?>();
    var calls = 0;
    var active = 0;
    var maximum = 0;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 1,
      runBatch: (_) async {
        calls++;
        active++;
        if (active > maximum) maximum = active;
        try {
          return await (calls == 1 ? first.future : second.future);
        } finally {
          active--;
        }
      },
    );
    addTearDown(backend.dispose);
    final firstRead = backend.readPlaybackClockIdentity(_url);
    final firstFailure = expectLater(firstRead, throwsStateError);
    final secondRead = backend.readPlaybackClockIdentity(_url);
    await pumpEventQueue();
    expect(calls, 1);
    first.completeError(StateError('native_read_failed'));
    await firstFailure;
    await pumpEventQueue();
    expect(calls, 2);
    second.complete(_reading);
    expect(await secondRead, isNotNull);
    expect(maximum, 1);
  });

  test('慢identity返回时媒体代次已切换，拒绝旧身份并用新批次恢复', () async {
    final pending = Completer<IkPlaybackClockBatchResult?>();
    var requests = 0;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 1,
      runBatch: (_) async {
        requests++;
        if (requests == 1) return pending.future;
        return const IkPlaybackClockBatchResult(
          entryId: '2',
          position: Duration(seconds: 3),
        );
      },
    );
    final clock = IkPlaybackClockController(sampleInterval: Duration.zero);
    final binding = clock.attach(backend);
    final subscription = clock.snapshots.listen((_) {});
    addTearDown(() async {
      await subscription.cancel();
      await clock.dispose();
      await backend.dispose();
    });
    var generation = binding.beginMedia(
      songKey: 'qq:first',
      url: _url,
      isCurrent: () => true,
    );
    binding.loaded(generation);
    await pumpEventQueue();
    expect(requests, 1);
    generation = binding.beginMedia(
      songKey: 'qq:second',
      url: _url,
      isCurrent: () => true,
    );
    binding.loaded(generation);
    pending.complete(_reading);
    await pumpEventQueue();
    expect(clock.snapshot.songKey, 'qq:second');
    expect(clock.snapshot.position, Duration.zero);
    await clock.sampleNow();
    expect(clock.snapshot.songKey, 'qq:second');
    expect(clock.snapshot.position, const Duration(seconds: 3));
    expect(requests, 3);
  });

  test('销毁等待handle租约，阻止初始化完成后再创建client', () async {
    final handle = Completer<int>();
    var calls = 0;
    var released = false;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () => handle.future,
      runBatch: (_) async {
        calls++;
        return _reading;
      },
    );
    final reading = backend.readPlaybackClockIdentity(_url);
    await pumpEventQueue();
    final disposal = backend.dispose().then((_) => released = true);
    await pumpEventQueue();
    expect(released, isFalse);
    handle.complete(1);
    expect(await reading, isNull);
    await disposal;
    expect(released, isTrue);
    expect(calls, 0);
    expect(await backend.readPlaybackClockIdentity(_url), isNull);
  });

  for (final fail in [false, true]) {
    test('销毁等待后台finally并拒晚到结果，读取失败=$fail', () async {
      final pending = Completer<IkPlaybackClockBatchResult?>();
      final events = <String>[];
      var calls = 0;
      final backend = IkIsolatedPlaybackClockBackend(
        getHandle: () async => 1,
        runBatch: (_) async {
          calls++;
          events.add('client-created');
          try {
            return await pending.future;
          } finally {
            events.add('client-destroyed');
          }
        },
      );
      final reading = backend.readPlaybackClockIdentity(_url);
      final assertion = expectLater(
        reading,
        fail ? throwsStateError : completion(isNull),
      );
      final queued = backend.readPlaybackClockIdentity(_url);
      await pumpEventQueue();
      final disposal = backend.dispose().then(
        (_) => events.add('player-disposed'),
      );
      await pumpEventQueue();
      expect(events, ['client-created']);
      expect(await backend.readPlaybackClockIdentity(_url), isNull);
      if (fail) {
        pending.completeError(StateError('native_read_failed'));
      } else {
        pending.complete(_reading);
      }
      await assertion;
      expect(await queued, isNull);
      await disposal;
      await backend.dispose();
      expect(calls, 1);
      expect(events, ['client-created', 'client-destroyed', 'player-disposed']);
    });
  }

  test('250毫秒以上的位置批次丢弃，慢身份及下一新采样可恢复', () async {
    var delay = true;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 1,
      runBatch: (_) async {
        if (delay) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        return _reading;
      },
    );
    addTearDown(backend.dispose);
    final identity = (await backend.readPlaybackClockIdentity(_url))!;
    expect(await backend.readPlaybackClock(identity), isNull);
    delay = false;
    expect((await backend.readPlaybackClock(identity))?.position, _position);
  });

  test('无效handle及空原生结果不会构造身份', () async {
    var handle = 0;
    var calls = 0;
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => handle,
      runBatch: (_) async {
        calls++;
        return null;
      },
    );
    addTearDown(backend.dispose);
    expect(await backend.readPlaybackClockIdentity(_url), isNull);
    expect(calls, 0);
    handle = 1;
    expect(await backend.readPlaybackClockIdentity(_url), isNull);
    expect(calls, 1);
  });

  test('后台动态库加载失败能回传并释放租约', () async {
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 1,
      libraryPath: 'ik-missing-clock-test-library.dll',
    );
    await expectLater(
      backend.readPlaybackClockIdentity(_url),
      throwsA(anything),
    );
    await backend.dispose();
    expect(await backend.readPlaybackClockIdentity(_url), isNull);
  });

  test('后台同步FFI等待一秒期间前台20毫秒心跳继续', () async {
    var beats = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 20),
      (_) => beats++,
    );
    final backend = IkIsolatedPlaybackClockBackend(
      getHandle: () async => 1,
      runBatch: _slowNativeBatch,
    );
    addTearDown(timer.cancel);
    addTearDown(backend.dispose);
    final identity = await backend.readPlaybackClockIdentity(_url);
    expect(identity, isNotNull);
    expect(beats, greaterThanOrEqualTo(20));
  }, skip: !Platform.isWindows);
}

Future<IkPlaybackClockBatchResult?> _slowNativeBatch(
  IkPlaybackClockBatchRequest request,
) => Isolate.run(() {
  final sleep = DynamicLibrary.open('kernel32.dll')
      .lookupFunction<Void Function(Uint32), void Function(int)>('Sleep');
  sleep(1100);
  return _reading;
});
