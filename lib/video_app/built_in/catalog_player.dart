import '../../models/song.dart';
import '../multi_source/expanded_source_player.dart';
import 'catalog_coordinator.dart';

/// 自动准备不打断当前歌；明确发起新播放时先发布已校验的一批。
class IkCatalogPlayerNotifier extends ExpandedSourcePlayerNotifier {
  IkCatalogPlayerNotifier({
    required this.catalogCoordinator,
    required super.settings,
    required super.router,
    required super.resolve,
    super.onProgress,
    super.legacyFallback,
    super.playbackMemoryStore,
    super.offlineFilePathResolver,
    super.isOfflineModeEnabled,
    super.userGain,
    super.preservePlaybackOnSettingsChange,
    super.quickSourceRecovery,
    super.quickResolveTimeout,
    super.quickLoadTimeout,
    super.quickBudget,
    super.balancedPlanner,
    super.smartBalancedEnabled,
  });

  /// 为独立平台入口注入播放后端，原构造器保持不变。
  IkCatalogPlayerNotifier.withAudioBackend({
    required this.catalogCoordinator,
    required super.settings,
    required super.router,
    required super.resolve,
    required super.audioControllerFactory,
    required super.notificationController,
    super.keepAliveController,
    super.onProgress,
    super.legacyFallback,
    super.playbackMemoryStore,
    super.offlineFilePathResolver,
    super.isOfflineModeEnabled,
    super.userGain,
    super.preservePlaybackOnSettingsChange,
    super.quickSourceRecovery,
    super.quickResolveTimeout,
    super.quickLoadTimeout,
    super.quickBudget,
    super.balancedPlanner,
    super.smartBalancedEnabled,
  }) : super.withAudioBackend();
  final IkSourceCatalogCoordinator catalogCoordinator;
  int _catalogRequest = 0;
  @override
  Future<void> playSong(Song song) async {
    final request = ++_catalogRequest;
    final watch = Stopwatch()..start();
    recordSourceTiming('catalog_start', {'song': song.id});
    try {
      await catalogCoordinator.commitAtPlaybackBoundary();
    } catch (_) {
      /* 保存失败沿用已确认版本播放。 */
    }
    recordSourceTiming('catalog_done', {
      'song': song.id,
      'elapsedMs': watch.elapsedMilliseconds,
    });
    if (!mounted || request != _catalogRequest) return;
    await super.playSong(song);
  }
}
