import 'dart:async';

import '../../l10n/expanded_strings.dart';
import '../lx_source/lx_runtime.dart';
import '../lx_source/lx_source.dart';

class IkSerializedWindowsLxSandbox implements LxSandbox {
  IkSerializedWindowsLxSandbox(this.delegate);

  final LxSandbox delegate;
  final _lanes = <String, _EvaluationLane>{};
  static int _serial = 0;

  @override
  Future<void> create(String id) {
    final previous = _lanes[id];
    final lane = _EvaluationLane('ik-serialized-${++_serial}');
    _lanes[id] = lane;
    if (previous != null) {
      previous.cancelled.complete();
      _cleanup(previous);
    }
    final operation = _create(id, lane);
    lane.ready = operation.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        lane.creationError = error;
        lane.creationStack = stack;
      },
    );
    lane.tail = lane.ready;
    return _deliver(lane, operation);
  }

  Future<void> _create(String id, _EvaluationLane lane) async {
    try {
      await delegate.create(lane.internalId);
    } catch (_) {
      if (identical(_lanes[id], lane)) _lanes.remove(id);
      _cleanup(lane);
      rethrow;
    }
    if (!identical(_lanes[id], lane)) {
      _cleanup(lane);
      throw _cancelled;
    }
  }

  @override
  Future<String> evaluate(String id, String code) {
    final lane = _lanes[id];
    if (lane == null) return Future.error(_cancelled);
    final operation = lane.tail.then((_) async {
      await lane.ready;
      final creationError = lane.creationError;
      if (creationError != null) {
        Error.throwWithStackTrace(creationError, lane.creationStack!);
      }
      if (!identical(_lanes[id], lane)) throw _cancelled;
      final result = await delegate.evaluate(lane.internalId, code);
      if (!identical(_lanes[id], lane)) throw _cancelled;
      return result;
    });
    lane.tail = operation.then<void>((_) {}, onError: (Object _) {});
    return _deliver(lane, operation);
  }

  @override
  Future<void> close(String id) {
    final lane = _lanes.remove(id);
    if (lane == null) return Future.value();
    lane.cancelled.complete();
    return Future.sync(() => delegate.close(lane.internalId));
  }

  Future<T> _deliver<T>(_EvaluationLane lane, Future<T> operation) =>
      Future.any([
        operation,
        lane.cancelled.future.then<T>((_) => throw _cancelled),
      ]);

  void _cleanup(_EvaluationLane lane) {
    Future<void>.sync(() => delegate.close(lane.internalId)).ignore();
  }

  static const _cancelled = LxSourceException(
    'cancelled',
    ExpandedStrings.cancelOperation,
  );
}

class _EvaluationLane {
  _EvaluationLane(this.internalId);

  final String internalId;
  final cancelled = Completer<void>();
  late Future<void> ready;
  late Future<void> tail;
  Object? creationError;
  StackTrace? creationStack;
}
