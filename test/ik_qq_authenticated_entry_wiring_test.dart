import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final entry = File('lib/main_video.dart')
      .readAsStringSync()
      .replaceAll(RegExp(r'\s+'), '');

  test('C2-W01 原播放器证据Zone内显式包同账户作用域，访客在其内部', () {
    final player = entry
        .split('playerProvider.overrideWith(')[1]
        .split('onProgress:')[0];
    expect(
      player,
      contains(
        '()=>qqApi.withAuthenticatedStandardPlayback(song,candidate,token,()=>qqGuestRecovery.resolveStandard(',
      ),
    );
    expect(
      RegExp(r'qqApi\.withAuthenticatedStandardPlayback\(').allMatches(entry),
      hasLength(1),
    );
    expect(
      player,
      contains(
        'windows:PlatformUtils.isWindows,smartBalanced:sourceSettings.smartBalanced,',
      ),
    );
  });

  test('C2-W02 同一账户Dio接新派生，快照来自实时账号与API修订', () {
    expect(
      entry,
      contains('qqApi=IkQqAuthenticatedPlaybackApi(dio:qqDio,session:(){'),
    );
    final initializer = entry
        .split('qqApi=IkQqAuthenticatedPlaybackApi(')
        .last
        .split('qqGuestRecovery=')
        .first;
    for (final field in [
      'state.isLoggedIn(PlatformType.qq)',
      'qqApi.hasCompleteMusicSession',
      'state.isLoading||auth.isPersonalDailyAuthChanging(PlatformType.qq)',
      'auth.sessionEpoch(PlatformType.qq)',
      'qqApi.personalDailySessionChanges.value',
    ]) {
      expect(initializer, contains(field));
    }
  });

  test('C2-W03 仅作用域成功后发布全局来源，局部证据先供解析读取', () {
    final callback = entry
        .split('voidonResolved(VideoStreamInfoinfo){')[1]
        .split('finalauth=')
        .first;
    expect(
      callback,
      contains(
        'evidence?[key]=info;qqApi.publishAuthenticatedResolution((){streamInfos[key]=info;',
      ),
    );
    expect(
      callback,
      contains('container.read(videoStreamInfoProvider.notifier).update('),
    );
    final download = entry
        .split('downloadProvider.overrideWith(')[1]
        .split('playerProvider.overrideWith(')[0];
    expect(download, isNot(contains('withAuthenticatedStandardPlayback')));
  });
}
