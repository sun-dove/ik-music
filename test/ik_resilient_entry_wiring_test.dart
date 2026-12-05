import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final entry = File('lib/main_video.dart')
      .readAsStringSync()
      .replaceAll(RegExp(r'\s+'), '');

  test('恢复W01 仅播放器显式开启新恢复，原5秒参数与串行装配保持', () {
    final player = entry
        .split('playerProvider.overrideWith(')[1]
        .split('voidonResolved(')[0];
    expect(player, contains('..enableResilientBalancedRecovery()'));
    expect(
      RegExp(r'\.\.enableResilientBalancedRecovery\(\)').allMatches(entry),
      hasLength(1),
    );
    expect(player, contains('quickResolveTimeout:constDuration(seconds:5)'));
    expect(player, contains('quickLoadTimeout:constDuration(seconds:5)'));
    expect(player, contains('quickBudget:constDuration(seconds:15)'));
    expect(player, contains('..enableOfficialStandardOnTimeout()'));
    expect(
      entry,
      contains(
        'IkCatalogSandbox(IkSerializedWindowsLxSandbox(prewarmedSandbox))',
      ),
    );
  });

  test('恢复W02 下载与官方账户作用域没有新增恢复接管', () {
    final download = entry
        .split('downloadProvider.overrideWith(')[1]
        .split('playerProvider.overrideWith(')[0];
    expect(download, isNot(contains('enableResilientBalancedRecovery')));
    expect(download, isNot(contains('resolveTimeoutFor')));
    expect(download, isNot(contains('planResilient')));
    expect(
      RegExp(r'qqApi\.withAuthenticatedStandardPlayback\(').allMatches(entry),
      hasLength(1),
    );
  });
}
