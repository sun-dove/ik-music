import '../../models/audio_quality.dart';
import '../../models/song.dart';
import 'multi_source_player.dart';
import 'source_candidates_v3.dart';
import 'source_coordinator.dart';

class ExpandedSourcePlayerNotifier extends MultiSourceVideoPlayerNotifier {
  ExpandedSourcePlayerNotifier({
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
  ExpandedSourcePlayerNotifier.withAudioBackend({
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
  });
  @override
  List<SourceCandidate> candidatesFor(Song song, AudioLevel quality) =>
      buildSourceCandidatesV3(song, quality, settings.value);
  @override
  List<String> exclusionsFor(Song song, AudioLevel quality) =>
      sourceExclusionsV3(song, quality, settings.value);
}
