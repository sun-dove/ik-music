import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../features/audio_effects/presentation/providers/audio_effects_provider.dart';
import '../../features/player/data/playback_keep_alive_service.dart';
import '../../features/player/data/playback_notification_service.dart';
import '../../l10n/ik_runtime_strings.dart';
import 'ik_audio_runtime.dart';
import 'ik_impulse_preset_picker.dart';
import 'ik_impulse_library.dart';
import 'ik_impulse_runtime.dart';
import 'ik_spatial_runtime.dart';

class IkQuickEffectsButton extends StatelessWidget {
  const IkQuickEffectsButton({super.key, required this.onAudioSettings});

  final VoidCallback onAudioSettings;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    useRootOverlay: true,
    menuChildren: [_EffectsMenu(onAudioSettings: onAudioSettings)],
    builder: (_, controller, _) => IconButton(
      tooltip: '快捷音效',
      onPressed: () =>
          controller.isOpen ? controller.close() : controller.open(),
      icon: const Icon(Icons.graphic_eq_rounded, size: 23),
    ),
  );
}

class _EffectsMenu extends ConsumerWidget {
  const _EffectsMenu({required this.onAudioSettings, this.mobile = false});

  final VoidCallback onAudioSettings;
  final bool mobile;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(audioEffectsSettingsProvider);
    final notifier = ref.read(audioEffectsSettingsProvider.notifier);
    final audio = ref.watch(ikAudioRuntimeProvider);
    final runtime = audio.status;
    final spatial = ref.watch(ikSpatialRuntimeProvider);
    final spatialActions = ref.read(ikSpatialRuntimeProvider.notifier);
    final impulse = ikClearImpulsePreviewEnabled
        ? ref.watch(ikImpulseRuntimeProvider)
        : null;
    final impulseActions = impulse == null
        ? null
        : ref.read(ikImpulseRuntimeProvider.notifier);
    final impulseLibrary = impulse == null
        ? null
        : ref.watch(ikImpulseLibraryProvider);
    final impulseName =
        impulseLibrary?.presetById(impulse?.desired.presetId ?? 0)?.name ??
        '音效';
    final hasImpulseSelection =
        impulseLibrary?.presets.any(
          (preset) => preset.id == impulse?.desired.presetId,
        ) ??
        false;
    final available = runtime != IkAudioStatus.unsupported;
    final applied = runtime == IkAudioStatus.applied;
    // 菜单选择后会立即卸载；先取得上层 messenger 以报告异步保存错误。
    final messenger = ScaffoldMessenger.maybeOf(context);
    void showIssue(String message) {
      if (messenger?.mounted == true) {
        messenger!.showSnackBar(SnackBar(content: Text(message)));
      }
    }

    Future<void> save(Future<void> Function() change) async {
      try {
        await change();
      } catch (_) {
        showIssue('音效未能保存，请重试');
      }
    }

    Widget action({
      Key? key,
      required String label,
      required VoidCallback? onPressed,
      Widget? leadingIcon,
      Widget? trailingIcon,
    }) => mobile
        ? ListTile(
            key: key,
            enabled: onPressed != null,
            minTileHeight: 48,
            contentPadding: const EdgeInsets.symmetric(horizontal: 12),
            leading: leadingIcon,
            title: Text(label),
            trailing: trailingIcon,
            onTap: onPressed,
          )
        : MenuItemButton(
            key: key,
            leadingIcon: leadingIcon,
            trailingIcon: trailingIcon,
            onPressed: onPressed,
            child: Text(label),
          );

    Widget entry(String label, bool selected, Future<void> Function() change) =>
        action(
          label: label,
          onPressed: available ? () => save(change) : null,
          leadingIcon: SizedBox.square(
            dimension: 18,
            child: selected && applied
                ? Icon(
                    Icons.check_rounded,
                    size: 18,
                    color: Theme.of(context).colorScheme.primary,
                  )
                : null,
          ),
        );

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        action(
          key: const ValueKey('ik-quick-headphones'),
          leadingIcon: const Icon(Icons.headphones_rounded, size: 18),
          trailingIcon: spatial.status == IkSpatialStatus.active
              ? const Icon(Icons.check_rounded, size: 18)
              : null,
          onPressed: switch (spatial.status) {
            IkSpatialStatus.failed => spatialActions.retry,
            IkSpatialStatus.applying || IkSpatialStatus.unsupported => null,
            _ when spatial.canEnable => () => spatialActions.setEnabled(
              !spatial.desired.enabled,
            ),
            _ => null,
          },
          label: switch (spatial.status) {
            IkSpatialStatus.failed => '耳机 3D 环绕 · 重试',
            IkSpatialStatus.unsupported => '耳机 3D 环绕 · 不支持',
            IkSpatialStatus.waiting => '耳机 3D 环绕 · 等待播放',
            IkSpatialStatus.applying => '耳机 3D 环绕 · 切换中',
            _ => '耳机 3D 环绕',
          },
        ),
        if (impulse != null) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: const IkImpulsePresetPicker(),
          ),
          action(
            key: const ValueKey('ik-quick-impulse'),
            leadingIcon: const Icon(Icons.waves_rounded, size: 18),
            trailingIcon: impulse.status == IkImpulseStatus.active
                ? const Icon(Icons.check_rounded, size: 18)
                : null,
            onPressed:
                !hasImpulseSelection ||
                    impulse.status == IkImpulseStatus.applying
                ? null
                : impulse.desired.enabled || impulse.canEnable
                ? () => impulseActions!.setEnabled(!impulse.desired.enabled)
                : null,
            label: switch (impulse.status) {
              IkImpulseStatus.failed =>
                impulse.desired.enabled
                    ? '$impulseName · 关闭'
                    : '$impulseName · 重试',
              IkImpulseStatus.unsupported => '$impulseName · 不支持',
              IkImpulseStatus.waiting => '$impulseName · 等待播放',
              IkImpulseStatus.applying => '$impulseName · 切换中',
              _ => impulseName,
            },
          ),
        ],
        const Divider(height: 8),
        if (mobile &&
            settings.equalizerEnabled &&
            available &&
            runtime != IkAudioStatus.failed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(
                audio.message,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
        entry(
          '关闭均衡器',
          !settings.equalizerEnabled,
          () => notifier.setEqualizerEnabled(false),
        ),
        for (final preset in QuickEqualizerPreset.values)
          entry(
            preset.label,
            settings.equalizerEnabled && settings.selectedQuickPreset == preset,
            () => notifier.setQuickEqualizerPreset(preset),
          ),
        if (settings.beforeQuickPreset != null)
          entry('恢复原调音', false, () => notifier.setQuickEqualizerPreset(null))
        else
          entry(
            '我的调音 · ${settings.equalizerPreset.displayName}',
            settings.equalizerEnabled,
            () => notifier.setEqualizerEnabled(true),
          ),
        if (!available || runtime == IkAudioStatus.failed)
          action(
            onPressed: available
                ? ref.read(ikAudioRuntimeProvider.notifier).retry
                : null,
            leadingIcon: const Icon(Icons.info_outline_rounded, size: 18),
            label: available
                ? IkRuntimeStrings.audioApplyFailed
                : IkRuntimeStrings.audioUnsupported,
          ),
        const Divider(height: 8),
        action(
          leadingIcon: const Icon(Icons.tune_rounded, size: 18),
          onPressed: onAudioSettings,
          label: mobile ? '播放与音效设置' : '调节均衡器…',
        ),
        if (mobile)
          action(
            leadingIcon: const Icon(Icons.speaker_rounded, size: 18),
            onPressed: () async {
              try {
                final opened = await MethodChannelPlaybackKeepAliveController
                    .instance
                    .openSystemAudioEffects(
                      sessionId: AudioServicePlayerController
                          .instance
                          .activeAndroidAudioSessionId,
                    );
                if (!opened) showIssue('此设备未提供系统音效面板');
              } catch (_) {
                showIssue('未能打开系统音效面板，请重试');
              }
            },
            label: '系统音效',
          )
        else
          action(
            leadingIcon: const Icon(Icons.speaker_rounded, size: 18),
            onPressed: () async {
              try {
                final opened = await launchUrl(
                  Uri.parse('ms-settings:sound'),
                  mode: LaunchMode.externalApplication,
                );
                if (opened) return;
              } catch (_) {
                // 部分 Windows 版本或系统策略会拒绝打开声音设置。
              }
              showIssue('未能打开 Windows 声音设置');
            },
            label: 'Windows 声音设置',
          ),
      ],
    );
    if (!mobile) return content;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: content,
    );
  }
}

Widget ikMobileQuickEffects({required VoidCallback onAudioSettings}) =>
    _EffectsMenu(mobile: true, onAudioSettings: onAudioSettings);
