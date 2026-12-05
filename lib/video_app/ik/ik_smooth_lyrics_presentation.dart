import '../../features/floating_lyrics/data/floating_lyrics_models.dart';
import 'ik_desktop_lyrics_style.dart';

Map<String, Object?> ikSmoothLyricsRequest(
  FloatingLyricsPayload payload,
  FloatingLyricsSettings settings,
  IkDesktopLyricsStyle style, {
  required String lineKey,
  required bool motionEnabled,
  bool reduceMotion = false,
}) => {
  ...payload.toJson(settings),
  'windowsPresentation': {
    ...style.presentation(settings),
    'lineKey': lineKey,
    'smoothMode': lineKey.isNotEmpty,
    'motionEnabled': motionEnabled,
    'reduceMotion': reduceMotion,
  },
};
