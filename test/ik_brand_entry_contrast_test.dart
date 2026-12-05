import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/discovery/presentation/providers/recommendations_provider.dart';
import 'package:mconnect/features/download/domain/entities/download_task.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/l10n/expanded_strings.dart';
import 'package:mconnect/l10n/ik_alignment_shell_strings.dart';
import 'package:mconnect/l10n/ik_downloads_alignment_strings.dart';
import 'package:mconnect/l10n/ik_source_workspace_strings.dart';
import 'package:mconnect/l10n/ik_strings.dart';
import 'package:mconnect/l10n/ik_workspace_strings.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/artist.dart';
import 'package:mconnect/models/audio_quality.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/video_app/ik/ik_downloads_workspace.dart';
import 'package:mconnect/video_app/ik/ik_home_page.dart';
import 'package:mconnect/video_app/ik/ik_library_workspace.dart';
import 'package:mconnect/video_app/ik/ik_player_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_song_table.dart';
import 'package:mconnect/video_app/ik/ik_theme.dart';
import 'package:mconnect/video_app/ik/ik_workspace_theme.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_playback.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/multi_source/source_collection.dart';
import 'package:mconnect/video_app/ui/player_page.dart';
import 'package:mconnect/video_app/ui/source_manager_page.dart';
import 'package:mconnect/video_app/ui/video_theme.dart';

import 'support/content_page_fakes.dart' show IdleAudioController;

const _song = Song(
  id: 'brand-entry-song',
  platform: PlatformType.qq,
  name: '品牌真实入口验收歌曲',
  artists: [Artist(id: 'brand-artist', name: '品牌验收歌手')],
  duration: Duration(minutes: 3),
);

double _contrast(Color foreground, Color background) {
  final painted = Color.alphaBlend(foreground, background);
  final foregroundLight = painted.computeLuminance();
  final backgroundLight = background.computeLuminance();
  final lighter = foregroundLight > backgroundLight
      ? foregroundLight
      : backgroundLight;
  final darker = foregroundLight > backgroundLight
      ? backgroundLight
      : foregroundLight;
  return (lighter + .05) / (darker + .05);
}

Color _textColor(WidgetTester tester, Finder finder) {
  expect(finder, findsOneWidget);
  final rich = find.descendant(of: finder, matching: find.byType(RichText));
  return tester.renderObject<RenderParagraph>(rich).text.style!.color!;
}

void _expectTextContrast(WidgetTester tester, Finder finder, Color background) {
  expect(
    _contrast(_textColor(tester, finder), background),
    greaterThanOrEqualTo(4.5),
    reason: '真实正文及译文必须按实际透明叠加后的颜色达到4.5:1。',
  );
}

Future<void> _mount(
  WidgetTester tester,
  Widget child,
  ThemeData theme, {
  Size size = const Size(1200, 1000),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(theme: theme, home: child));
  await tester.pump();
}

Future<_Player> _mountMobile(
  WidgetTester tester,
  ThemeData theme, {
  IkPlayerLyricsPreferences? preferences,
  bool liked = false,
}) async {
  final player = _Player();
  final container = ProviderContainer(
    overrides: [
      playerProvider.overrideWith((ref) => player),
      likesProvider.overrideWith((ref) => _Likes(liked)),
      lyricsProvider.overrideWith(
        (ref) async => const LyricsDocument(
          format: LyricsFormat.lrc,
          lines: [
            LyricsLine(
              timestamp: Duration.zero,
              text: '正在播放的正式歌词',
              translation: '当前歌词的正式译文',
            ),
          ],
        ),
      ),
    ],
  );
  await _mount(
    tester,
    UncontrolledProviderScope(
      container: container,
      child: IkMobilePlayerPage(onAudio: () {}, lyricsPreferences: preferences),
    ),
    theme,
    size: const Size(430, 932),
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    container.dispose();
    await tester.pump();
  });
  return player;
}

Future<void> _openLyrics(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('ik-mobile-player-show-lyrics')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  expect(find.text('正在播放的正式歌词').hitTestable(), findsOneWidget);
  expect(find.text('当前歌词的正式译文').hitTestable(), findsOneWidget);
}

Future<void> _withKnownRefinedWarning(
  WidgetTester tester,
  int expectedCount,
  Future<void> Function() run,
) async {
  final previous = FlutterError.onError;
  final warnings = <FlutterError>[];
  FlutterError.onError = (details) {
    final error = details.exception;
    if (error is FlutterError &&
        error.toString().startsWith(
          'ListTile background color or ink splashes may be invisible.\n'
          'The ListTile is wrapped in a DecoratedBox that has a background color.',
        )) {
      warnings.add(error);
    } else {
      previous!(details);
    }
  };
  try {
    await run();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(warnings, hasLength(expectedCount));
    expect(tester.takeException(), isNull);
  } finally {
    FlutterError.onError = previous;
  }
}

void main() {
  for (final dark in [false, true]) {
    final base = dark ? VideoTheme.dark : VideoTheme.light;
    final theme = IkWorkspaceTheme.aligned(base);

    testWidgets('BRAND ENTRY 当前播放共享行标题对比 $dark', (tester) async {
      var plays = 0;
      await _mount(
        tester,
        Scaffold(
          body: IkSongTableRow(
            song: _song,
            index: 0,
            playing: true,
            onPlay: () => plays++,
            onMore: () {},
          ),
        ),
        theme,
      );
      final row = tester.widget<Material>(
        find
            .descendant(
              of: find.byType(IkSongTableRow),
              matching: find.byType(Material),
            )
            .first,
      );
      final background = Color.alphaBlend(
        row.color!,
        theme.scaffoldBackgroundColor,
      );
      _expectTextContrast(tester, find.text(_song.name), background);
      expect(plays, 0);
      expect(tester.takeException(), isNull);
    });

    for (final stableTabs in [false, true]) {
      testWidgets('BRAND ENTRY 音乐库真实当前分类文字对比 $dark/$stableTabs', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          final calls = <String>[];
          await _mount(
            tester,
            Scaffold(
              body: IkLibraryWorkspace(
                alignToDesign: true,
                stableCategoryTabs: stableTabs,
                libraries: const {},
                syncing: const {},
                loggedIn: const {},
                onSync: (_) => calls.add('sync'),
                onPlay: (_, _) => calls.add('play'),
                onMore: (_) => calls.add('more'),
                onNavigate: (_) => calls.add('navigate'),
                onDownloads: () => calls.add('downloads'),
                onAccounts: () => calls.add('accounts'),
                localLikes: const [_song],
                localLoading: false,
                onRetryLocal: () => calls.add('retry'),
              ),
            ),
            theme,
            size: const Size(430, 932),
          );
          final selected = find.text(IkWorkspaceStrings.likes);
          final category = find.byKey(
            const ValueKey('ik-library-category-likes'),
          );
          expect(category, findsOneWidget);
          expect(selected.hitTestable(), findsOneWidget);
          final node = tester.getSemantics(selected);
          expect(node.flagsCollection.isSelected, Tristate.isTrue);
          expect(node.flagsCollection.isEnabled, Tristate.none);
          expect(
            find.widgetWithText(TextButton, IkWorkspaceStrings.likes),
            findsNothing,
          );
          final decoration = tester
              .widgetList<DecoratedBox>(
                find.descendant(
                  of: category,
                  matching: find.byType(DecoratedBox),
                ),
              )
              .map((box) => box.decoration)
              .whereType<BoxDecoration>()
              .firstWhere((value) => value.border is Border);
          expect(
            (decoration.border! as Border).bottom.color,
            theme.colorScheme.primary,
          );
          _expectTextContrast(tester, selected, theme.scaffoldBackgroundColor);
          expect(calls, isEmpty);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }

    for (final loading in [false, true]) {
      testWidgets('BRAND ENTRY 旧播放页图标及加载指示对比 $dark/$loading', (tester) async {
        final calls = <String>[];
        await _mount(
          tester,
          VideoPlayerPage(
            song: _song,
            position: Duration.zero,
            duration: _song.duration,
            isPlaying: false,
            isLoading: loading,
            onToggle: () => calls.add('toggle'),
            onPrevious: () => calls.add('previous'),
            onNext: () => calls.add('next'),
            onSeek: (_) => calls.add('seek'),
            onQueue: () => calls.add('queue'),
            onMode: () => calls.add('mode'),
          ),
          base,
          size: const Size(430, 932),
        );
        final button = find.byWidgetPredicate(
          (widget) =>
              widget is IconButton &&
              widget.style?.fixedSize?.resolve({}) == const Size(62, 62),
        );
        expect(button, findsOneWidget);
        final material = tester.widget<Material>(
          find.descendant(of: button, matching: find.byType(Material)).first,
        );
        final background = Color.alphaBlend(
          material.color!,
          base.scaffoldBackgroundColor,
        );
        final Color foreground;
        if (loading) {
          foreground = tester
              .widget<CircularProgressIndicator>(
                find.descendant(
                  of: button,
                  matching: find.byType(CircularProgressIndicator),
                ),
              )
              .color!;
        } else {
          final iconFinder = find.descendant(
            of: button,
            matching: find.byIcon(Icons.play_arrow_rounded),
          );
          final icon = tester.widget<Icon>(iconFinder);
          foreground =
              icon.color ?? IconTheme.of(tester.element(iconFinder)).color!;
        }
        expect(_contrast(foreground, background), greaterThanOrEqualTo(3));
        expect(calls, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('BRAND ENTRY 手机当前歌词与小号译文对比 $dark', (tester) async {
      final player = await _mountMobile(tester, IkTheme.from(base));
      await _openLyrics(tester);
      final surface = tester
          .widget<ColoredBox>(
            find.byKey(const ValueKey('ik-mobile-lyrics-surface')),
          )
          .color;
      final ratios = [
        for (final text in ['正在播放的正式歌词', '当前歌词的正式译文'])
          _contrast(_textColor(tester, find.text(text)), surface),
      ];
      expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
      expect(player.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BRAND ENTRY 手机已收藏图标对比 $dark', (tester) async {
      final player = await _mountMobile(
        tester,
        IkTheme.from(base),
        liked: true,
      );
      final iconFinder = find.descendant(
        of: find.byKey(const ValueKey('ik-mobile-player-like')),
        matching: find.byIcon(Icons.favorite),
      );
      final icon = tester.widget<Icon>(iconFinder);
      final foreground =
          icon.color ?? IconTheme.of(tester.element(iconFinder)).color!;
      expect(
        _contrast(foreground, IkTheme.from(base).scaffoldBackgroundColor),
        greaterThanOrEqualTo(3),
      );
      expect(player.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BRAND ENTRY 发现页标题标记及继续播放小字对比 $dark', (tester) async {
      final player = _Player();
      final container = ProviderContainer(
        overrides: [
          playerProvider.overrideWith((ref) => player),
          recommendationsProvider.overrideWith((ref) => _Recommendations()),
          authProvider.overrideWith((ref) => AuthNotifier()),
        ],
      );
      await _mount(
        tester,
        UncontrolledProviderScope(
          container: container,
          child: Scaffold(
            body: IkHomePage(
              workspace: true,
              alignToDesign: true,
              onNavigate: (_) {},
              onPlayer: () {},
              onPlay: (_, _) {},
              onMore: (_) {},
            ),
          ),
        ),
        theme,
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      });
      final ratios = [
        _contrast(
          _textColor(
            tester,
            find.text(IkAlignmentShellStrings.discoveryEyebrow),
          ),
          theme.scaffoldBackgroundColor,
        ),
        _contrast(
          _textColor(tester, find.text(IkStrings.continuePlaying)),
          theme.colorScheme.surface,
        ),
      ];
      expect(ratios, everyElement(greaterThanOrEqualTo(4.5)));
      expect(player.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BRAND ENTRY 下载真实操作处理中小字对比 $dark', (tester) async {
      final pending = Completer<void>();
      var pauses = 0;
      final task = DownloadTask(
        id: 'brand-download',
        song: _song,
        quality: AudioLevel.low,
        status: DownloadStatus.downloading,
        progress: .4,
        createdAt: DateTime(2026, 11, 29),
      );
      await _mount(
        tester,
        Scaffold(
          body: IkDownloadsWorkspace(
            tasks: [task],
            onDirectory: () {},
            onPause: (_) {
              pauses++;
              return pending.future;
            },
            onResume: (_) async {},
            onResolve: (_) async {},
            onCancel: (_) async {},
            onPlay: (_) async {},
            onOpenFolder: (_) async {},
            canResolve: (_) => false,
            actionLabel: (_) => '',
          ),
        ),
        theme,
      );
      addTearDown(() async {
        if (!pending.isCompleted) pending.complete();
        await tester.pump();
      });
      await tester.tap(
        find.byKey(const ValueKey('ik-download-pause-brand-download')),
      );
      await tester.pump();
      expect(pauses, 1);
      _expectTextContrast(
        tester,
        find.text(IkDownloadsAlignmentStrings.processing),
        theme.colorScheme.surface,
      );
      expect(tester.takeException(), isNull);
    });

    for (final mode in ['modern', 'organized', 'refined']) {
      testWidgets('BRAND ENTRY 音源首选小字真实布局对比 $mode/$dark', (tester) async {
        Future<void> check() async {
          await _mount(tester, _sourcePage(mode), theme);
          await tester.pumpAndSettle();
          final preferred = find.text(IkSourceWorkspaceStrings.preferred);
          await tester.ensureVisible(preferred);
          await tester.pumpAndSettle();
          _expectTextContrast(tester, preferred, theme.colorScheme.surface);
          expect(tester.takeException(), isNull);
        }

        if (mode == 'refined') {
          await _withKnownRefinedWarning(tester, 2, check);
        } else {
          await check();
        }
      });
    }

    testWidgets('BRAND ENTRY 音源已选来源标签正文对比 $dark', (tester) async {
      await _mount(tester, _sourcePage('modern'), theme);
      await tester.pumpAndSettle();
      final tab = find.byKey(const ValueKey('manager-tab-list'));
      final label = find.descendant(of: tab, matching: find.byType(Text));
      final material = tester.widget<Material>(
        find.descendant(of: tab, matching: find.byType(Material)).first,
      );
      final background = Color.alphaBlend(
        material.color!,
        theme.scaffoldBackgroundColor,
      );
      _expectTextContrast(tester, label, background);
      expect(tester.takeException(), isNull);
    });

    testWidgets('BRAND ENTRY 音源策略选中图标与正文对比 $dark', (tester) async {
      await _mount(tester, _sourcePage('modern'), theme);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('manager-tab-policy')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('manager-policy-trigger')));
      await tester.pumpAndSettle();
      final selected = find.byKey(
        const ValueKey('manager-policy-option-false'),
      );
      final material = tester.widget<Material>(
        find.descendant(of: selected, matching: find.byType(Material)).first,
      );
      final background = Color.alphaBlend(
        material.color!,
        theme.colorScheme.surface,
      );
      final iconFinder = find.descendant(
        of: selected,
        matching: find.byIcon(Icons.check_rounded),
      );
      final icon = tester.widget<Icon>(iconFinder);
      final foreground =
          icon.color ?? IconTheme.of(tester.element(iconFinder)).color!;
      expect(_contrast(foreground, background), greaterThanOrEqualTo(3));
      _expectTextContrast(
        tester,
        find.descendant(
          of: selected,
          matching: find.text(ExpandedStrings.officialFirst),
        ),
        background,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('BRAND ENTRY 旧精简音源选中平台正文对比 $dark', (tester) async {
      await _withKnownRefinedWarning(tester, 2, () async {
        await _mount(tester, _sourcePage('refined'), theme);
        await tester.pumpAndSettle();
        final selected = find.byKey(const ValueKey('manager-platform-all'));
        final material = tester.widget<Material>(
          find.descendant(of: selected, matching: find.byType(Material)).first,
        );
        final background = Color.alphaBlend(
          material.color!,
          theme.colorScheme.surface,
        );
        _expectTextContrast(
          tester,
          find.descendant(of: selected, matching: find.byType(Text)),
          background,
        );
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('BRAND ENTRY 旧精简音源真实草稿提示正文对比 $dark', (tester) async {
      await _withKnownRefinedWarning(tester, 4, () async {
        await _mount(tester, _sourcePage('refined'), theme);
        await tester.pumpAndSettle();
        final toggle = find.byKey(
          const ValueKey('manager-enabled-brand-source'),
        );
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        final dirty = find.text(ExpandedStrings.dirty);
        await tester.ensureVisible(dirty);
        await tester.pumpAndSettle();
        _expectTextContrast(tester, dirty, theme.scaffoldBackgroundColor);
        expect(tester.takeException(), isNull);
      });
    });

    testWidgets('BRAND ENTRY 音源维护提示图标对比 $dark', (tester) async {
      await _mount(tester, _sourcePage('modern', notice: '正式维护提示'), theme);
      await tester.pumpAndSettle();
      final iconFinder = find.byIcon(Icons.sync_rounded);
      expect(iconFinder, findsOneWidget);
      final icon = tester.widget<Icon>(iconFinder);
      final foreground =
          icon.color ?? IconTheme.of(tester.element(iconFinder)).color!;
      final material = tester.widget<Material>(
        find.ancestor(of: iconFinder, matching: find.byType(Material)).first,
      );
      final background = Color.alphaBlend(
        material.color!,
        theme.scaffoldBackgroundColor,
      );
      expect(_contrast(foreground, background), greaterThanOrEqualTo(3));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('BRAND ENTRY 手机自选歌词色背景保持不被默认品牌覆盖', (tester) async {
    const custom = IkPlayerLyricsStyle(
      currentLineColor: Color(0xffffc107),
      backgroundColor: Color(0xff1b1530),
    );
    final preferences = IkPlayerLyricsPreferences(_StyleBox(custom.toJson()));
    addTearDown(preferences.dispose);
    await _mountMobile(
      tester,
      IkTheme.from(VideoTheme.light),
      preferences: preferences,
    );
    await _openLyrics(tester);
    expect(_textColor(tester, find.text('正在播放的正式歌词')), custom.currentLineColor);
    expect(
      tester
          .widget<ColoredBox>(
            find.byKey(const ValueKey('ik-mobile-lyrics-surface')),
          )
          .color,
      custom.backgroundColor,
    );
    expect(
      _textColor(tester, find.text('当前歌词的正式译文')),
      custom.currentLineColor!.withValues(alpha: .72),
    );
    expect(tester.takeException(), isNull);
  });
}

Widget _sourcePage(String mode, {String? notice}) => SourceManagerPage(
  initial: SourceCollection(
    entries: [
      SourceEntry(
        'brand-source',
        LxSourceConfig(
          name: '品牌对比正式音源',
          version: '1',
          origin: Uri.parse('https://example.invalid/brand-source.js'),
          script: 'fixture',
          sha256: 'fixture',
          enabled: true,
          sources: const {
            'tx': ['128k'],
          },
        ),
      ),
    ],
    preferredId: 'brand-source',
  ),
  modernPolicyMenu: true,
  modernWorkspace: mode == 'modern',
  organizedLayout: mode == 'organized',
  refinedLayout: true,
  maintenanceNotice: notice,
  onImport: (_, _) async => throw StateError('对比度门不得导入或请求网络'),
  onInspect: (_, _) async {},
  onSave: (_) async {},
  onHttp: () {},
);

class _Player extends PlayerNotifier {
  _Player()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
        stuckWatchdogInterval: Duration.zero,
      ) {
    state = const PlayerState(
      currentSong: _song,
      playlist: [_song],
      position: Duration(seconds: 3),
      duration: Duration(minutes: 3),
    );
  }

  final calls = <String>[];

  @override
  Future<void> togglePlay() async => calls.add('toggle');

  @override
  Future<void> seek(Duration position) async => calls.add('seek');
}

class _Recommendations extends RecommendationsNotifier {
  @override
  Future<void> loadRecommendations() async {}
}

class _LikesDao extends Fake implements LikesDao {}

class _SongsDao extends Fake implements SongsDao {}

class _Likes extends LikesNotifier {
  _Likes(bool liked) : super(_LikesDao(), _SongsDao()) {
    state = LikesState(songs: liked ? [_song] : []);
  }

  @override
  Future<void> loadLikes() async {}
}

class _StyleBox extends Fake implements Box<dynamic> {
  _StyleBox(this.value);
  final Map<String, Object?> value;

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) => value;
}
