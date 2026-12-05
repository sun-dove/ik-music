class IkPlaybackClockIdentity {
  const IkPlaybackClockIdentity({required this.owner, required this.entryId});

  final Object owner;
  final String entryId;

  @override
  bool operator ==(Object other) =>
      other is IkPlaybackClockIdentity &&
      identical(owner, other.owner) &&
      entryId == other.entryId;

  @override
  int get hashCode => Object.hash(identityHashCode(owner), entryId);
}

class IkPlaybackClockReading {
  const IkPlaybackClockReading({
    required this.identity,
    required this.position,
    this.duration,
    this.speed,
    this.paused,
    this.buffering,
    this.seeking,
    this.completed,
    this.idle,
    this.coreIdle,
  });

  final IkPlaybackClockIdentity identity;
  final Duration position;
  final Duration? duration;
  final double? speed;
  final bool? paused;
  final bool? buffering;
  final bool? seeking;
  final bool? completed;
  final bool? idle;
  final bool? coreIdle;
}

abstract interface class IkPlaybackClockBackend {
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  );
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  );
}

class IkNativePlaybackClockReader implements IkPlaybackClockBackend {
  IkNativePlaybackClockReader(this.readProperty);

  final Future<String> Function(String property) readProperty;

  @override
  Future<IkPlaybackClockIdentity?> readPlaybackClockIdentity(
    String expectedUrl,
  ) async {
    if (await readProperty('playlist/count') != '1') return null;
    final entryId = await readProperty('playlist/0/id');
    if (!_validId(entryId)) return null;
    final filename = await readProperty('playlist/0/filename');
    final checkedId = await readProperty('playlist/0/id');
    if (entryId != checkedId ||
        await readProperty('playlist/count') != '1' ||
        _normalizedUrl(filename) != _normalizedUrl(expectedUrl)) {
      return null;
    }
    return IkPlaybackClockIdentity(owner: this, entryId: entryId);
  }

  @override
  Future<IkPlaybackClockReading?> readPlaybackClock(
    IkPlaybackClockIdentity identity,
  ) async {
    if (!identical(identity.owner, this) ||
        await _playingEntryId() != identity.entryId) {
      return null;
    }
    final before = await _readState();
    final position = _seconds(await readProperty('time-pos'));
    final duration = _seconds(await _optionalProperty('duration'));
    final after = await _readState();
    if (position == null ||
        before != after ||
        await _playingEntryId() != identity.entryId) {
      return null;
    }
    final speed = double.tryParse(before.speed);
    return IkPlaybackClockReading(
      identity: identity,
      position: position,
      duration: duration,
      speed: speed != null && speed.isFinite && speed > 0 ? speed : null,
      paused: _flag(before.paused),
      buffering: _flag(before.buffering),
      seeking: _flag(before.seeking),
      completed: _flag(before.completed),
      idle: _flag(before.idle),
      coreIdle: _flag(before.coreIdle),
    );
  }

  Future<String?> _playingEntryId() async {
    final position = await readProperty('playlist-playing-pos');
    final index = int.tryParse(position);
    if (index == null || index < 0) return null;
    final entryId = await readProperty('playlist/$index/id');
    if (!_validId(entryId) ||
        await readProperty('playlist-playing-pos') != position) {
      return null;
    }
    return entryId;
  }

  Future<
    ({
      String paused,
      String buffering,
      String seeking,
      String completed,
      String idle,
      String coreIdle,
      String speed,
    })
  >
  _readState() async => (
    paused: await _optionalProperty('pause'),
    buffering: await _optionalProperty('paused-for-cache'),
    seeking: await _optionalProperty('seeking'),
    completed: await _optionalProperty('eof-reached'),
    idle: await _optionalProperty('idle-active'),
    coreIdle: await _optionalProperty('core-idle'),
    speed: await _optionalProperty('speed'),
  );

  Future<String> _optionalProperty(String property) async {
    try {
      return await readProperty(property);
    } catch (_) {
      return '';
    }
  }

  static bool _validId(String value) {
    final parsed = int.tryParse(value);
    return parsed != null && parsed >= 0;
  }

  static bool? _flag(String value) => switch (value) {
    'yes' => true,
    'no' => false,
    _ => null,
  };

  static Duration? _seconds(String value) {
    final seconds = double.tryParse(value);
    if (seconds == null || !seconds.isFinite || seconds < 0) return null;
    return Duration(microseconds: (seconds * 1000000).round());
  }

  static String _normalizedUrl(String value) {
    var normalized = value;
    if (normalized.startsWith('\\\\?\\UNC\\')) {
      normalized = '\\\\${normalized.substring(8)}';
    } else if (normalized.startsWith('\\\\?\\')) {
      normalized = normalized.substring(4);
    }
    final uri = Uri.tryParse(normalized);
    if (uri?.scheme == 'file') {
      try {
        normalized = uri!.toFilePath(windows: true);
      } on UnsupportedError {
        return normalized;
      }
    }
    if (RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(normalized) ||
        normalized.startsWith('\\\\')) {
      return normalized.replaceAll('/', '\\').toLowerCase();
    }
    return Uri.tryParse(normalized)?.toString() ?? normalized;
  }
}
