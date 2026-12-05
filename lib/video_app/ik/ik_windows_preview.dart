import '../../core/platform/platform_utils.dart';
import '../../features/player/presentation/providers/player_provider.dart';
import 'mobile/ik_mobile_preview.dart';

/// 仅用户试用的 Windows 页面预览包传入此编译选项。
const ikWindowsPagePreview = bool.fromEnvironment('IK_WINDOWS_PAGE_PREVIEW');

bool get ikWindowsPagePreviewEnabled =>
    ikWindowsPagePreview && PlatformUtils.isWindows;

extension IkDesktopTransport on PlayerNotifier {
  Future<void> previousFromControl() =>
      ikWindowsPagePreviewEnabled || ikAndroidPagePreviewEnabled
      ? previousQueueEntry()
      : skipToPrevious();

  Future<void> nextFromControl() =>
      ikWindowsPagePreviewEnabled || ikAndroidPagePreviewEnabled
      ? nextQueueEntry()
      : skipToNext();
}
