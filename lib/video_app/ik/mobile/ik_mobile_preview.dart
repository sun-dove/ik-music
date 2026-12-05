import '../../../core/platform/platform_utils.dart';

/// 安卓页面预览沿用已有手机入口，缺省保持原有布局与操作。
const ikAndroidPagePreview = bool.fromEnvironment('IK_ANDROID_PAGE_PREVIEW');

bool get ikAndroidPagePreviewEnabled =>
    ikAndroidPagePreview && PlatformUtils.isAndroid;
