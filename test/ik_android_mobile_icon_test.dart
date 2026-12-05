import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const expected = {
    'drawable/ic_launcher_background.xml':
        'f7dc9807eea36695260d406fccb7e237c0014b6e70aafdf4f783e73d5c1e8b56',
    'drawable/ic_launcher_foreground.xml':
        '59d74f907aa3ea0d1ab4ab2ddcb50b8e79948acdac922fbd430c8adb1966e0b8',
    'mipmap-anydpi-v26/ic_launcher_round.xml':
        'd552733f41cabf9a08642e1cdc4d4151a6d832b791b168fa1a5935b4b05b4de6',
    'mipmap-anydpi-v26/ic_launcher.xml':
        'd552733f41cabf9a08642e1cdc4d4151a6d832b791b168fa1a5935b4b05b4de6',
    'mipmap-hdpi/ic_launcher_round.png':
        'c91d65fecc5f594aa6011619d74c2391007f877392d244077f9777a973d64c47',
    'mipmap-hdpi/ic_launcher.png':
        'dd518411c80a11dd362bc6016775393935e94769aed75327c89ba5c8ef4eb8d5',
    'mipmap-mdpi/ic_launcher_round.png':
        '3f2e1d7a70a17cf4d72d9063af343c2f556d8570b050cc554d82f3524129ac9a',
    'mipmap-mdpi/ic_launcher.png':
        '1515f41ce6910e60fddc1b47308810c65bb37cf534b9a1e5d239d2fd4bf9569b',
    'mipmap-xhdpi/ic_launcher_round.png':
        'ed2e24c516adecda23889c072ae2a0fddf41addab5bce6957b60b7669e187002',
    'mipmap-xhdpi/ic_launcher.png':
        '96aef732940d441e9b08585a89bf1512d8ddd4df2b4b8a43b1df5105e2c983fc',
    'mipmap-xxhdpi/ic_launcher_round.png':
        '80d16efcb2e59520ceff1619b5d0dfc2858d60e37af6531e9283cf43f0c0f4f5',
    'mipmap-xxhdpi/ic_launcher.png':
        '65e0d6ced8e25e28b1702c8d3a3a0a9c79b13d1945db34f9a1bbf9a6a184b10d',
    'mipmap-xxxhdpi/ic_launcher_round.png':
        '00f3f9ea637c45c01111e0a4b6791e771c005c7b6f294883588ef9d4321b3793',
    'mipmap-xxxhdpi/ic_launcher.png':
        '4357d02ca57a7071d7a9797ea80a70cffe17b58b765784d147e085ab8b20ae7e',
  };

  for (final entry in expected.entries) {
    test('Android音符定稿 ${entry.key}', () {
      for (final root in [
        'assets/branding/dj-music/source/android/res',
        if (!entry.key.startsWith('mipmap-anydpi'))
          'android/app/src/yueyin/res',
      ]) {
        final file = File('$root/${entry.key}');
        expect(file.existsSync(), isTrue, reason: file.path);
        expect(
          sha256.convert(file.readAsBytesSync()).toString(),
          entry.value,
          reason: file.path,
        );
      }
    });
  }

  test('Android新图标只在独立IK资源集启用', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    expect(gradle, contains('if (videoAppBuild)'));
    expect(gradle, contains('res.srcDir("src/yueyin/res")'));
    final defaults = File(
      'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
    ).readAsBytesSync();
    expect(
      sha256.convert(defaults).toString(),
      isNot(expected['mipmap-mdpi/ic_launcher.png']),
    );
    final adaptive = File(
      'android/app/src/yueyin/res/mipmap-anydpi-v26/ic_launcher.xml',
    ).readAsStringSync();
    expect(adaptive, contains('@drawable/dj_music_launcher_background'));
    expect(adaptive, contains('@drawable/dj_music_launcher_foreground'));
    expect(adaptive, contains('<monochrome'));
  });

  for (final mode in ['drawable', 'drawable-night']) {
    test('Android音符自适应背景保留资源身份 $mode', () {
      final background = File(
        'android/app/src/yueyin/res/$mode/dj_music_launcher_background.xml',
      );
      expect(
        sha256.convert(background.readAsBytesSync()).toString(),
        expected['drawable/ic_launcher_background.xml'],
      );
    });
  }

  test('Android音符前景不被旧密度资源覆盖', () {
    final foreground = File(
      'android/app/src/yueyin/res/drawable/dj_music_launcher_foreground.xml',
    );
    expect(
      sha256.convert(foreground.readAsBytesSync()).toString(),
      expected['drawable/ic_launcher_foreground.xml'],
    );
    for (final name in ['ic_launcher', 'ic_launcher_round']) {
      final adaptive = File(
        'android/app/src/yueyin/res/mipmap-anydpi-v26/$name.xml',
      ).readAsStringSync();
      expect(adaptive, contains('@drawable/dj_music_launcher_foreground'));
      expect(adaptive, isNot(contains('@drawable/ic_launcher_foreground')));
    }
    final alternatives = Directory('android/app/src/yueyin/res')
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (file) => file.path
              .replaceAll('\\', '/')
              .endsWith('/dj_music_launcher_foreground.png'),
        );
    expect(alternatives, isEmpty);
  });

  for (final mode in ['drawable-v31', 'drawable-night-v31']) {
    test('Android音符启动页直接引用矢量而非位图 $mode', () {
      final splash = File(
        'android/app/src/yueyin/res/$mode/dj_music_android12_splash.xml',
      ).readAsStringSync();
      expect(splash, contains('@drawable/dj_music_launcher_foreground'));
      expect(splash, contains('android:drawable='));
      expect(splash, isNot(contains('<bitmap')));
    });
  }

  for (final mode in ['drawable', 'drawable-v21']) {
    test('Android音符旧启动页兼容矢量 $mode', () {
      final launch = File(
        'android/app/src/yueyin/res/$mode/launch_background.xml',
      ).readAsStringSync();
      expect(launch, contains('@drawable/dj_music_launcher_foreground'));
      expect(launch, isNot(contains('<bitmap')));
    });
  }

  test('Android音符启动别名不把矢量当位图解码', () {
    final splash = File(
      'android/app/src/yueyin/res/drawable/android12splash.xml',
    ).readAsStringSync();
    expect(splash, contains('@drawable/dj_music_android12_splash'));
    expect(splash, isNot(contains('<bitmap')));
  });

  for (final mode in ['drawable-night', 'drawable-night-v21']) {
    test('Android音符夜间启动不回退Mconnect图形 $mode', () {
      final own = File(
        'android/app/src/yueyin/res/$mode/launch_background.xml',
      );
      final effective = own.existsSync()
          ? own
          : File('android/app/src/main/res/$mode/launch_background.xml');
      final launch = effective.readAsStringSync();
      expect(launch, contains('@drawable/dj_music_launcher_foreground'));
      expect(launch, isNot(contains('@drawable/splash')));
      expect(launch, isNot(contains('<bitmap')));
    });
  }
}
