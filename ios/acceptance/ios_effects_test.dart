import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/audio_effects/presentation/providers/audio_effects_provider.dart';
import 'package:mconnect/l10n/ik_impulse_strings.dart';
import 'package:mconnect/l10n/ik_runtime_strings.dart';
import 'package:mconnect/video_app/ik/ik_audio_runtime.dart';
import 'package:mconnect/video_app/ik/ik_quick_effects_button.dart';
import 'package:mconnect/video_app/ik/ik_spatial_runtime.dart';

// 正式体验门：打开实际菜单与手机弹层，验证不可用提示和交互状态。
// 系统音效的 Android 回调只检查可达性，不调用原生插件。
void main() {
  // 正式验收目录不是 test/；平台覆盖仅用于测试，并在每个场景后还原。
  // ignore: invalid_use_of_visible_for_testing_member
  tearDown(() => PlatformUtils.setDebugOverride(null));

  for (final mobile in [false, true]) {
    testWidgets(
      mobile
          ? 'iOS 手机音效弹层显示系统面板不可用，禁用没有后端的均衡器和空间音效'
          : 'iOS 快捷音效菜单显示系统面板不可用，禁用没有后端的均衡器和空间音效',
      (tester) async {
        var settingsOpened = 0;
        final store = await _openEffects(
          tester,
          platform: AppPlatform.ios,
          mobile: mobile,
          onAudioSettings: () => settingsOpened++,
        );

        for (final label in [
          IkImpulseStrings.systemEffectsUnavailable,
          IkImpulseStrings.spatialUnsupported,
          IkRuntimeStrings.audioUnsupported,
          IkImpulseStrings.disableEqualizer,
          for (final preset in QuickEqualizerPreset.values) preset.label,
          IkImpulseStrings.myTuning(EqualizerPreset.flat.displayName),
        ]) {
          _expectDisabled(tester, label, mobile: mobile);
        }
        expect(find.text(IkImpulseStrings.systemEffects), findsNothing);
        expect(find.text(IkImpulseStrings.windowsSoundSettings), findsNothing);

        await tester.tap(find.text(QuickEqualizerPreset.warmBass.label));
        await tester.pump();
        expect(store.writes, isEmpty);
        expect(
          find.text(IkImpulseStrings.systemEffectsUnavailable),
          findsOneWidget,
        );

        await tester.tap(
          find.text(
            mobile
                ? IkImpulseStrings.audioSettings
                : IkImpulseStrings.adjustEqualizer,
          ),
        );
        await tester.pumpAndSettle();
        expect(settingsOpened, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('Android 手机音效弹层保留可点击的系统音效入口', (tester) async {
    await _openEffects(
      tester,
      platform: AppPlatform.android,
      mobile: true,
      onAudioSettings: () {},
    );
    final entry = find.ancestor(
      of: find.text(IkImpulseStrings.systemEffects),
      matching: find.byType(ListTile),
    );
    expect(entry, findsOneWidget);
    final tile = tester.widget<ListTile>(entry);
    expect(tile.enabled, isTrue);
    expect(tile.onTap, isNotNull);
    expect(find.text(IkImpulseStrings.systemEffectsUnavailable), findsNothing);
    expect(find.text(IkImpulseStrings.windowsSoundSettings), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

Future<MemoryAudioEffectsSettingsStore> _openEffects(
  WidgetTester tester, {
  required AppPlatform platform,
  required bool mobile,
  required VoidCallback onAudioSettings,
}) async {
  // ignore: invalid_use_of_visible_for_testing_member
  PlatformUtils.setDebugOverride(platform);
  tester.view.physicalSize = const Size(430, 932);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = MemoryAudioEffectsSettingsStore();
  final audio = IkAudioCoordinator(
    setFade: (_, _) {},
    applyEqualizer: (_) async => throw UnsupportedError('equalizer'),
  );
  final spatial = IkSpatialCoordinator(
    capability: () => null,
    initial: const SpatialSettings(),
    save: (_) async {},
    pollAutomatically: false,
  );
  // 由正式协调器执行无后端分支，避免直接伪造界面期望的状态。
  await audio.apply(const AudioEffectsSettings());
  await spatial.initialize();

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        audioEffectsSettingsStoreProvider.overrideWithValue(store),
        ikAudioRuntimeProvider.overrideWith((ref) => audio),
        ikSpatialRuntimeProvider.overrideWith((ref) => spatial),
      ],
      child: MaterialApp(
        theme: ThemeData(
          platform: platform == AppPlatform.ios
              ? TargetPlatform.iOS
              : TargetPlatform.android,
        ),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: mobile
                ? Builder(
                    builder: (context) => TextButton(
                      onPressed: () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        builder: (_) => ikMobileQuickEffects(
                          onAudioSettings: onAudioSettings,
                        ),
                      ),
                      child: const Text('打开音效弹层'),
                    ),
                  )
                : IkQuickEffectsButton(onAudioSettings: onAudioSettings),
          ),
        ),
      ),
    ),
  );
  await tester.tap(
    mobile
        ? find.text('打开音效弹层')
        : find.byTooltip(IkImpulseStrings.quickEffects),
  );
  await tester.pumpAndSettle();
  return store;
}

void _expectDisabled(
  WidgetTester tester,
  String label, {
  required bool mobile,
}) {
  final text = find.text(label);
  expect(text, findsOneWidget);
  final entry = find.ancestor(
    of: text,
    matching: find.byType(mobile ? ListTile : MenuItemButton),
  );
  expect(entry, findsOneWidget);
  if (mobile) {
    final tile = tester.widget<ListTile>(entry);
    expect(tile.enabled, isFalse, reason: label);
    expect(tile.onTap, isNull, reason: label);
  } else {
    expect(
      tester.widget<MenuItemButton>(entry).onPressed,
      isNull,
      reason: label,
    );
  }
}
