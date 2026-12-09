import '../../l10n/ik_workspace_strings.dart';
import '../../l10n/ik_strings.dart';
import '../../l10n/ik_impulse_strings.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'ik_controls.dart';
import 'ik_impulse_library.dart';
import 'ik_impulse_manager.dart';
import 'ik_impulse_runtime.dart';

class IkImpulsePresetPicker extends ConsumerStatefulWidget {
  const IkImpulsePresetPicker({super.key, this.showControls = false});

  final bool showControls;

  @override
  ConsumerState<IkImpulsePresetPicker> createState() =>
      _IkImpulsePresetPickerState();
}

class _IkImpulsePresetPickerState extends ConsumerState<IkImpulsePresetPicker> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          ref.read(ikImpulseRuntimeProvider.notifier).checkPresetSupport(),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(ikImpulseRuntimeProvider);
    final actions = ref.read(ikImpulseRuntimeProvider.notifier);
    final library = ref.watch(ikImpulseLibraryProvider);
    final preset = library.presetById(state.desired.presetId);
    final visible = library.presets;
    final hasSelection = visible.any(
      (item) => item.id == state.desired.presetId,
    );
    final showPicker = state.presetsSupported || state.desired.presetId != 0;
    final selector = !hasSelection
        ? TextButton(
            onPressed: () => showIkImpulseManager(context),
            child: Text(
              visible.isEmpty ? IkImpulseStrings.add : IkImpulseStrings.select,
            ),
          )
        : showPicker
        ? IkSelect<int>(
            key: const ValueKey('ik-impulse-preset-picker'),
            label: IkImpulseStrings.preset,
            value: state.desired.presetId,
            items: state.presetsSupported
                ? {for (final item in visible) item.id: item.name}
                : {
                    if (!library.removedBuiltInIds.contains(0))
                      0: impulsePresets.first.name,
                    if (preset != null && preset.id != 0)
                      preset.id: IkImpulseStrings.presetUnavailable(
                        preset.name,
                      ),
                  },
            dismissOnSystemBack: true,
            onChanged: actions.selectPreset,
          )
        : Text(preset!.name);
    final management = IconButton(
      key: const ValueKey('ik-impulse-manage'),
      tooltip: IkImpulseStrings.manage,
      onPressed: () => showIkImpulseManager(context),
      icon: const Icon(Icons.tune_rounded, size: 20),
    );
    if (!widget.showControls) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: selector),
          management,
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: selector),
              ),
              management,
              Switch(
                key: const ValueKey('ik-impulse-switch'),
                value: state.desired.enabled,
                onChanged:
                    hasSelection &&
                        state.status != IkImpulseStatus.applying &&
                        (state.desired.enabled || state.canEnable)
                    ? actions.setEnabled
                    : null,
              ),
            ],
          ),
          if (state.status != IkImpulseStatus.active) ...[
            const SizedBox(height: 4),
            Text(
              state.status == IkImpulseStatus.applying
                  ? IkImpulseStrings.preparing
                  : state.message.isEmpty
                  ? IkStrings.close
                  : state.message,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (state.status == IkImpulseStatus.failed)
            TextButton(
              onPressed: actions.retry,
              child: const Text(IkWorkspaceStrings.retry),
            ),
        ],
      ),
    );
  }
}
