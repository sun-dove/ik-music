import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final entry = File('lib/main_video.dart')
      .readAsStringSync()
      .replaceAll(RegExp(r'\s+'), '');

  test('完整播放W01 只在播放器显式启用且保持已有恢复装配', () {
    final player = entry
        .split('playerProvider.overrideWith(')[1]
        .split('voidonResolved(')[0];
    expect(player, contains('..enableIncompleteMediaRecovery()'));
    expect(
      RegExp(r'\.\.enableIncompleteMediaRecovery\(\)').allMatches(entry),
      hasLength(1),
    );
    expect(player, contains('..enableResilientBalancedRecovery()'));
    expect(player, contains('..enableOfficialStandardOnTimeout()'));
    expect(player, contains('quickLoadTimeout:constDuration(seconds:5)'));
    expect(
      entry,
      contains(
        'IkCatalogSandbox(IkSerializedWindowsLxSandbox(prewarmedSandbox))',
      ),
    );
  });

  test('完整播放W02 下载与认证取流作用域没有被新策略替换', () {
    final download = entry
        .split('downloadProvider.overrideWith(')[1]
        .split('playerProvider.overrideWith(')[0];
    expect(download, isNot(contains('enableIncompleteMediaRecovery')));
    expect(
      RegExp(r'qqApi\.withAuthenticatedStandardPlayback\(').allMatches(entry),
      hasLength(1),
    );
  });
}
