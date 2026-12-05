import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:mconnect/features/floating_lyrics/data/floating_lyrics_models.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_action.dart';
import 'package:mconnect/video_app/ik/ik_lyrics_style_panel.dart';
import 'package:mconnect/video_app/ik/mobile/ik_mobile_lyric_fonts.dart';
import 'package:path/path.dart' as p;

const _oldImport =
    'YueyinLyric_0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
const _legacyFamilies = [
  'sans-serif',
  'Microsoft YaHei UI',
  '简体黑体',
  '简体宋体',
  _oldImport,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('IK_SINGLE_FONT_PREVIEW')) {
    test('默认构建保留黑体宋体字体列表', () {
      expect(IkMobileLyricFonts(null).labels, containsPair('简体黑体', '简体黑体'));
      expect(IkMobileLyricFonts(null).labels, containsPair('简体宋体', '简体宋体'));
    });
    return;
  }
  late Directory scratch;
  late Box box;
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  setUpAll(() async {
    scratch = await Directory.systemTemp.createTemp('ik-single-font-formal-');
    Hive.init(scratch.path);
    box = await Hive.openBox('settings');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async => scratch.path);
  });
  setUp(() async => box.clear());
  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    await Hive.close();
    if (!p.isWithin(
          Directory.systemTemp.absolute.path,
          scratch.absolute.path,
        ) ||
        !p.basename(scratch.path).startsWith('ik-single-font-formal-')) {
      throw StateError('拒绝删除非本门创建的目录');
    }
    await scratch.delete(recursive: true);
  });

  test('字体列表只保留苹方，旧导入记录仍保留', () async {
    await box.put('ik.mobile.lyrics.fonts.v1', {_oldImport: '旧导入字体'});
    expect(IkMobileLyricFonts(box).labels, {'IkPingFangSC': '苹方'});
    expect(box.get('ik.mobile.lyrics.fonts.v1'), {_oldImport: '旧导入字体'});
  });

  test('旧系统、黑体、宋体和导入字体均加载同一原生苹方文件', () async {
    final fonts = IkMobileLyricFonts(box);
    final files = <String>{};
    for (final family in _legacyFamilies) {
      await fonts.ensure(family);
      final file = await fonts.nativeFile(family);
      expect(p.basename(file.path), 'PingFangSC-Regular.otf');
      expect(
        await file.readAsBytes(),
        await File(IkMobileLyricFonts.pingFangAsset).readAsBytes(),
      );
      files.add(file.path);
    }
    expect(files, hasLength(1));
    expect(fonts.isReady(IkMobileLyricFonts.pingFangFamily), isTrue);
  });

  test('原生浮窗恢复旧设置时替换字体和文件并保留字号颜色', () async {
    for (final family in _legacyFamilies) {
      final saved = FloatingLyricsSettings(
        fontFamily: family,
        nativeFontFile: 'old/font.ttf',
        fontSize: 32,
        highlightColor: const Color(0xff123456),
      );
      await box.put('floating_lyrics_settings', saved.toJson());
      final notifier = IkStrictFloatingLyricsNotifier(
        defaultFontFamily: 'IkPingFangSC',
        defaultNativeFontFile: 'current/PingFangSC-Regular.otf',
      );
      expect(notifier.state.fontFamily, 'IkPingFangSC');
      expect(notifier.state.nativeFontFile, 'current/PingFangSC-Regular.otf');
      expect(notifier.state.fontSize, 32);
      expect(notifier.state.highlightColor, const Color(0xff123456));
      expect(box.get('floating_lyrics_settings'), saved.toJson());
      notifier.dispose();
    }
  });

  for (final mobile in [false, true]) {
    testWidgets('歌词样式移除字体入口但字号颜色可操作 mobile=$mobile', (tester) async {
      double? changedSize;
      Color? changedColor;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child:
                  (mobile ? IkLyricsStylePanel.mobile : IkLyricsStylePanel.new)(
                    title: '歌词样式',
                    systemFonts: _legacyFamilies,
                    fontFamily: '简体宋体',
                    currentFontLabel: '旧字体',
                    fontSize: 22,
                    backgroundColor: Colors.white,
                    currentLineColor: Colors.teal,
                    otherLineColor: Colors.grey,
                    shadowOpacity: 0,
                    onFontFamily: (_) => fail('字体入口不应可调用'),
                    onImportFont: () => fail('字体导入入口不应可调用'),
                    onFontSize: (value) => changedSize = value,
                    onBackgroundColor: (value) => changedColor = value,
                    onCurrentLineColor: (_) {},
                    onOtherLineColor: (_) {},
                    onShadowOpacity: (_) {},
                  ),
            ),
          ),
        ),
      );
      expect(find.text('字体'), findsNothing);
      expect(find.text('导入字体'), findsNothing);
      expect(find.textContaining('旧字体'), findsNothing);
      expect(find.byKey(const ValueKey('ik-mobile-lyrics-font')), findsNothing);
      final slider = find.byType(Slider).first;
      await tester.ensureVisible(slider);
      await tester.tapAt(
        tester.getRect(slider).centerRight - const Offset(40, 0),
      );
      await tester.pumpAndSettle();
      expect(changedSize, isNotNull);
      expect(changedSize, greaterThan(22));
      final palette = find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                (widget.properties.label?.contains('#') ?? false),
          )
          .first;
      await tester.ensureVisible(palette);
      await tester.tap(palette);
      await tester.pumpAndSettle();
      expect(changedColor, isNotNull);
      expect(tester.takeException(), isNull);
    });
  }
}
