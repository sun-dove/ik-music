import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/core/database/app_database.dart';
import 'package:mconnect/core/platform/platform_utils.dart';
import 'package:mconnect/features/audio_effects/presentation/providers/audio_effects_provider.dart';
import 'package:mconnect/features/auth/presentation/providers/auth_provider.dart';
import 'package:mconnect/features/download/data/download_task_store.dart';
import 'package:mconnect/features/download/presentation/providers/download_provider.dart';
import 'package:mconnect/features/floating_lyrics/presentation/providers/floating_lyrics_provider.dart';
import 'package:mconnect/features/library/data/my_playlists_repository.dart';
import 'package:mconnect/features/library/presentation/providers/history_provider.dart';
import 'package:mconnect/features/library/presentation/providers/likes_provider.dart';
import 'package:mconnect/features/library/presentation/providers/my_playlists_provider.dart';
import 'package:mconnect/features/local_music/presentation/providers/local_music_provider.dart';
import 'package:mconnect/features/player/data/playback_keep_alive_service.dart';
import 'package:mconnect/features/player/data/playback_notification_service.dart';
import 'package:mconnect/features/player/presentation/providers/lyrics_provider.dart';
import 'package:mconnect/features/player/presentation/providers/player_provider.dart';
import 'package:mconnect/features/stats/presentation/providers/listening_stats_provider.dart';
import 'package:mconnect/features/widget/widget_bridge.dart';
import 'package:mconnect/lyrics/models/lyrics_line.dart';
import 'package:mconnect/models/platform_type.dart';
import 'package:mconnect/models/playlist.dart';
import 'package:mconnect/models/recommendation_source.dart';
import 'package:mconnect/models/song.dart';
import 'package:mconnect/platform/base/platform_registry.dart';
import 'package:mconnect/video_app/built_in/managed_settings.dart';
import 'package:mconnect/video_app/custom_source/custom_source_storage.dart';
import 'package:mconnect/video_app/data/ik_public_recommendations.dart';
import 'package:mconnect/video_app/data/video_catalog.dart';
import 'package:mconnect/video_app/data/video_kugou_catalog.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_spatial_runtime.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_scope.dart';
import 'package:mconnect/video_app/lx_source/lx_source.dart';
import 'package:mconnect/video_app/video_app.dart';
import 'package:mconnect/video_app/video_preferences.dart';
import 'package:mconnect/video_app/windows/windows_music_preferences.dart';

import 'content_page_fakes.dart';

class IkDesktopAppTestEnvironment {
  static const _lyricsChannel = MethodChannel(
    'com.mconnect.mconnect/floating_lyrics',
  );
  static const _desktopChannel = MethodChannel('sun-dove.yueyin/ik-desktop');
  static const _boxNames = [
    'settings',
    'local_music',
    'listening_stats',
    'smart_playlists',
  ];
  late AppDatabase database;
  late Box<dynamic> settings;
  late TargetPlatform Function() _widgetPlatform;

  Future<void> initialize() async {
    for (final name in _boxNames) {
      await Hive.openBox<dynamic>(name, bytes: Uint8List(0));
    }
    settings = Hive.box<dynamic>('settings');
    database = AppDatabase.forTesting(NativeDatabase.memory());
    initializeApplicationDatabase(database);
    await database.customSelect('SELECT 1').get();
    _widgetPlatform = WidgetBridge.platformProbe;
  }

  Future<void> reset() async {
    PlatformUtils.setDebugOverride(AppPlatform.windows);
    WidgetBridge.platformProbe = () => TargetPlatform.windows;
    for (final name in _boxNames) {
      await Hive.box<dynamic>(name).clear();
    }
    await settings.put('video.cacheInitialized', true);
    for (final platform in PlatformType.musicServices) {
      PlatformRegistry.register(FakeContentPlatform(type: platform));
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_lyricsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_desktopChannel, (_) async => false);
  }

  void resetPlatform() {
    PlatformUtils.setDebugOverride(null);
    WidgetBridge.platformProbe = _widgetPlatform;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_lyricsChannel, null);
    messenger.setMockMethodCallHandler(_desktopChannel, null);
  }

  Future<void> dispose() async {
    for (final name in _boxNames.reversed) {
      if (Hive.isBoxOpen(name)) await Hive.box<dynamic>(name).close();
    }
    await database.close();
  }

  Future<IkDesktopAppTestHarness> mount(
    WidgetTester tester, {
    bool workspace = true,
    bool redesign = true,
    bool quickExperienceRefinements = true,
    bool mobileExperience = false,
    bool compactMobileDetails = false,
    AppPlatform platform = AppPlatform.windows,
    List<Song> likesSongs = const [],
    List<Song> historySongs = const [],
    ExpandedVideoCatalog? catalog,
    List<Override> extraOverrides = const [],
    LyricsDocument? lyrics,
    RecordingDesktopPlayer? player,
    bool withSources = false,
    Size size = const Size(1280, 900),
  }) async {
    PlatformUtils.setDebugOverride(platform);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final preferences = VideoPreferences(settings);
    final sources = withSources
        ? (IkManagedSourceSettings(preferences, enableSmartBalanced: true)
            ..load())
        : null;
    final unified = WindowsMusicPreferences(preferences)..load();
    final recording = player ?? RecordingDesktopPlayer();
    final container = ProviderContainer(
      overrides: [
        ikCompactMobileDetailsProvider.overrideWithValue(compactMobileDetails),
        authProvider.overrideWith((ref) => _Auth()),
        playerProvider.overrideWith((ref) => recording),
        lyricsProvider.overrideWith((ref) async => lyrics),
        likesProvider.overrideWith((ref) => _Likes(database, likesSongs)),
        historyProvider.overrideWith((ref) => _History(database, historySongs)),
        localMusicProvider.overrideWith((ref) => _LocalMusic()),
        myPlaylistsProvider.overrideWith(
          (ref) => MyPlaylistsNotifier(repository: const _Playlists()),
        ),
        downloadProvider.overrideWith((ref) => _Downloads()),
        floatingLyricsProvider.overrideWith(
          (ref) => IkStrictFloatingLyricsNotifier(save: (_) async {}),
        ),
        audioEffectsSettingsStoreProvider.overrideWithValue(
          MemoryAudioEffectsSettingsStore(),
        ),
        listeningStatsProvider.overrideWith(
          (ref) => ListeningStatsNotifier(
            MemoryListeningStatsRepository(),
            importLegacySnapshot: false,
          ),
        ),
        ikPublicRecommendationsProvider.overrideWithValue(
          _PublicRecommendations(),
        ),
        ikSpatialRuntimeProvider.overrideWith(
          (ref) => IkSpatialCoordinator(
            capability: () => null,
            initial: const SpatialSettings(),
            save: (_) async {},
            pollAutomatically: false,
          ),
        ),
        ...extraOverrides,
      ],
    );
    var closed = false;
    Future<void> close() async {
      if (closed) return;
      closed = true;
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      sources?.dispose();
      unified.dispose();
      await tester.pump();
    }

    addTearDown(close);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: (mobileExperience ? VideoMusicApp.mobile : VideoMusicApp.new)(
          preferences: preferences,
          customSourceCredentials: MemoryCustomSourceCredentialStore(),
          catalog: catalog ?? _Catalog(),
          sourceSettings: sources,
          sourceEngine: withSources ? _UnusedSourceEngine() : null,
          unifiedPreferences: unified,
          expandedPlatforms: true,
          redesign: redesign,
          workspace: workspace,
          alignToDesign: workspace,
          pageInteractionRefinements: workspace,
          workspacePageRefinements: workspace,
          quickExperienceRefinements: quickExperienceRefinements,
        ),
      ),
    );
    await pumpIkDesktopApp(tester);
    expect(find.byType(VideoMusicApp), findsOneWidget);
    expect(tester.takeException(), isNull);
    final material = tester.widget<MaterialApp>(find.byType(MaterialApp));
    return IkDesktopAppTestHarness(
      container: container,
      player: recording,
      router: material.routerConfig is GoRouter
          ? material.routerConfig! as GoRouter
          : null,
      close: close,
    );
  }
}

Future<void> pumpIkDesktopApp(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump();
}

class IkDesktopAppTestHarness {
  const IkDesktopAppTestHarness({
    required this.container,
    required this.player,
    required this.router,
    required this.close,
  });
  final ProviderContainer container;
  final RecordingDesktopPlayer player;
  final GoRouter? router;
  final Future<void> Function() close;
}

class RecordingDesktopPlayer extends PlayerNotifier {
  RecordingDesktopPlayer()
    : super(
        audioController: IdleAudioController(),
        audioControllerFactory: IdleAudioController.new,
        keepAliveController: const NoopPlaybackKeepAliveController(),
        notificationController: const NoopPlaybackNotificationController(),
        stuckWatchdogInterval: Duration.zero,
        playbackHealthCheckInterval: Duration.zero,
        playbackMemorySaveInterval: Duration.zero,
      );

  final calls = <String>[];
  final seeks = <Duration>[];
  final played = <Song>[];
  final playlistCalls = <({List<Song> songs, int startIndex})>[];

  void publish(PlayerState next) => state = next;

  void clearCalls() {
    calls.clear();
    seeks.clear();
    played.clear();
    playlistCalls.clear();
  }

  @override
  Future<void> togglePlay() async => calls.add('toggle');

  @override
  Future<void> skipToNext() async => calls.add('next');

  @override
  Future<void> skipToPrevious() async => calls.add('previous');

  @override
  Future<void> seek(Duration position) async {
    calls.add('seek');
    seeks.add(position);
  }

  @override
  Future<void> playSong(Song song) async {
    calls.add('playSong');
    played.add(song);
  }

  @override
  Future<void> playPlaylist(List<Song> songs, {int startIndex = 0}) async {
    calls.add('playPlaylist');
    played.addAll(songs);
    playlistCalls.add((songs: List.of(songs), startIndex: startIndex));
  }
}

class _Auth extends AuthNotifier {
  @override
  Future<void> init() async {}
}

class _Catalog extends ExpandedVideoCatalog {
  @override
  Future<List<String>> hotSearch() async => [];

  @override
  Future<VideoPage> search(
    PlatformType platform,
    String query, {
    int page = 1,
    int limit = 30,
  }) async => VideoPage(songs: const [], page: page, hasMore: false, total: 0);
}

class _LocalMusic extends LocalMusicNotifier {
  @override
  Future<void> initialize() async {}
}

class _Playlists extends MyPlaylistsRepository {
  const _Playlists();

  @override
  Future<List<Playlist>> getPlaylists() async => [];
}

class _Downloads extends DownloadNotifier {
  _Downloads()
    : super(
        initialState: const DownloadState(),
        taskStore: const NoopDownloadTaskStore(),
      );

  @override
  Future<int> refreshCacheUsage() async => 0;
}

class _Likes extends LikesNotifier {
  _Likes(AppDatabase database, List<Song> songs)
    : super(database.likesDao, database.songsDao) {
    state = LikesState(songs: List.of(songs));
  }

  @override
  Future<void> loadLikes() async {}

  @override
  Future<void> loadAllLikes() async {}
}

class _History extends HistoryNotifier {
  _History(AppDatabase database, List<Song> songs)
    : super(database.historyDao, database.songsDao) {
    state = HistoryState(
      entries: [
        for (final song in songs)
          HistoryEntry(song: song, listenedAt: DateTime(2026, 11, 29)),
      ],
    );
  }

  @override
  Future<void> loadHistory() async {}

  @override
  Future<void> loadAllHistory() async {}
}

class _PublicRecommendations extends Fake implements IkPublicRecommendations {
  @override
  Future<RecommendationResult> songs(PlatformType platform) async =>
      const RecommendationResult();

  @override
  Future<IkPlaylistCatalogBatch> playlists(
    PlatformType platform, {
    int offset = 0,
  }) async => IkPlaylistCatalogBatch(
    platform: platform,
    playlists: const [],
    source: '真实入口的内存目录边界',
    rawCount: 0,
    endKnown: true,
  );
}

class _UnusedSourceEngine extends Fake implements LxSourceEngine {}
