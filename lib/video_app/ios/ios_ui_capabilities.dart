import '../../core/platform/platform_utils.dart';

/// iOS 入口按调用点复用移动界面，不启用 Android 原生服务。
const ikIosUi = bool.fromEnvironment('IK_IOS_UI');

bool get ikIosUiEnabled => ikIosUi && PlatformUtils.isIos;
