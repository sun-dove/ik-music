import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/player/presentation/providers/player_provider.dart';
import 'ik_windows_preview.dart';

class IkPlaybackShortcuts extends ConsumerWidget {
  const IkPlaybackShortcuts({
    super.key,
    required this.child,
    this.enabled = false,
  });

  final Widget child;
  final bool enabled;

  static const _keys = [
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.arrowRight,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.keyN,
    LogicalKeyboardKey.keyP,
  ];

  KeyEventResult _handle(WidgetRef ref, KeyEvent event) {
    final keyboard = HardwareKeyboard.instance;
    if (!_keys.contains(event.logicalKey) ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final focusedContext = FocusManager.instance.primaryFocus?.context;
    if (focusedContext == null ||
        focusedContext.widget is EditableText ||
        focusedContext.findAncestorWidgetOfExactType<EditableText>() != null ||
        MenuController.maybeOf(focusedContext)?.isOpen == true) {
      return KeyEventResult.ignored;
    }
    final route = ModalRoute.of(focusedContext);
    if (route is PopupRoute || route?.isCurrent == false) {
      return KeyEventResult.ignored;
    }
    if ((event.logicalKey == LogicalKeyboardKey.space ||
            event.logicalKey == LogicalKeyboardKey.arrowRight ||
            event.logicalKey == LogicalKeyboardKey.arrowLeft) &&
        (Actions.maybeFind<ActivateIntent>(focusedContext) != null ||
            Actions.maybeFind<ButtonActivateIntent>(focusedContext) != null)) {
      return KeyEventResult.ignored;
    }
    final state = ref.read(playerProvider);
    if (state.currentSong == null) return KeyEventResult.ignored;
    final seeking =
        event.logicalKey == LogicalKeyboardKey.arrowRight ||
        event.logicalKey == LogicalKeyboardKey.arrowLeft;
    if ((state.isTransitioning &&
            (seeking || event.logicalKey == LogicalKeyboardKey.space)) ||
        (seeking && state.duration <= Duration.zero)) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final player = ref.read(playerProvider.notifier);
    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
        unawaited(player.togglePlay());
      case LogicalKeyboardKey.keyN:
        unawaited(player.nextFromControl());
      case LogicalKeyboardKey.keyP:
        unawaited(player.previousFromControl());
      case LogicalKeyboardKey.arrowRight:
      case LogicalKeyboardKey.arrowLeft:
        final forward = event.logicalKey == LogicalKeyboardKey.arrowRight;
        final target = state.position + Duration(seconds: forward ? 10 : -10);
        unawaited(
          player.seek(
            Duration(
              microseconds: target.inMicroseconds
                  .clamp(0, state.duration.inMicroseconds)
                  .toInt(),
            ),
          ),
        );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => enabled
      ? Focus(
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          onKeyEvent: (_, event) => _handle(ref, event),
          child: child,
        )
      : child;
}
