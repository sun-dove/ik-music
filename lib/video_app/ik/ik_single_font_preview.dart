const ikSingleFontPreview = bool.fromEnvironment('IK_SINGLE_FONT_PREVIEW');
const ikAndroidFontImport =
    ikSingleFontPreview && bool.fromEnvironment('IK_ANDROID_FONT_IMPORT');
const ikFixedFont = ikSingleFontPreview && !ikAndroidFontImport;
const ikSingleFontFamily = 'IkPingFangSC';
