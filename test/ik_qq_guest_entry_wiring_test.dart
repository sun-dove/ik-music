import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final entry = File('lib/main_video.dart')
      .readAsStringSync()
      .replaceAll(RegExp(r'\s+'), '');

  test('W01 静态接线：访客恢复仅在智能官方播放器的原证据Zone内调用', () {
    final player = entry
        .split('playerProvider.overrideWith(')[1]
        .split('onProgress:')[0];
    final expected =
        '''
      resolve: (song, candidate, token) =>
          sourceSettings.smartBalanced && candidate.official
          ? runZoned(
              () => qqApi.withAuthenticatedStandardPlayback(
                song,
                candidate,
                token,
                () => qqGuestRecovery.resolveStandard(
                  song,
                  candidate,
                  token,
                  windows: PlatformUtils.isWindows,
                  smartBalanced: sourceSettings.smartBalanced,
                ),
                windows: PlatformUtils.isWindows,
                smartBalanced: sourceSettings.smartBalanced,
              ),
              zoneValues: {
                balancedEvidenceKey: <String, VideoStreamInfo>{},
              },
            )
          : sourceService.resolve(song, candidate, token),
    '''
            .replaceAll(RegExp(r'\s+'), '');
    expect(player, contains(expected));
    expect(
      RegExp(r'qqGuestRecovery\.resolveStandard\(').allMatches(entry),
      hasLength(1),
      reason: '源码契约只允许一处播放接入，不能代替EXE实播体验门',
    );
  });

  test('W02 静态接线：恢复器保留原解析并读取全部实时会话字段', () {
    final expected =
        '''
      qqGuestRecovery = IkQqGuestStandardRecovery(
        resolve: (song, candidate, token) =>
            sourceService.resolve(song, candidate, token),
        session: () {
          final state = container.read(authProvider);
          return IkQqGuestSession(
            authenticated: state.isLoggedIn(PlatformType.qq),
            complete: qqApi.hasCompleteMusicSession,
            busy:
                state.isLoading || auth.isPersonalDailyAuthChanging(PlatformType.qq),
            epoch: auth.sessionEpoch(PlatformType.qq),
            revision: qqApi.personalDailySessionChanges.value,
          );
        },
        onResolved: onResolved,
      );
    '''
            .replaceAll(RegExp(r'\s+'), '');
    expect(entry, contains(expected));
    expect(
      RegExp(r'qqGuestRecovery=IkQqGuestStandardRecovery\(').allMatches(entry),
      hasLength(1),
    );
    expect(
      entry.indexOf('qqGuestRecovery=IkQqGuestStandardRecovery('),
      lessThan(entry.indexOf('runApp(')),
    );
  });

  test('W03 静态接线：共享官方服务保留原平台解析与取消作用域', () {
    final expected =
        r'''
      final sourceService = MultiSourceService(
        platformResolver: PlatformRegistry.get,
        engine: sourceEngine,
        officialResolve: (song, candidate, token) {
          Future<String> request() =>
              PlatformRegistry.get(song.platform)
                  .getSongUrl(song.id, quality: candidate.quality);
          if (song.platform != PlatformType.qq) return request();
          if (useBalancedPlayback &&
              candidate.quality == AudioLevel.low &&
              Zone.current[balancedEvidenceKey] != null) {
            return qqApi.withPublicStandardPlayback(token, request);
          }
          return qqApi.withCancellation(token, request);
        },
        streamInfo: (song) =>
            ((Zone.current[balancedEvidenceKey] as Map<String, VideoStreamInfo>?) ??
            streamInfos)['${song.platform.name}:${song.id}'],
      );
    '''
            .replaceAll(RegExp(r'\s+'), '');
    expect(entry, contains(expected));
    expect(
      RegExp(r'finalsourceService=MultiSourceService\(').allMatches(entry),
      hasLength(1),
    );
  });

  test('W04 静态接线：下载仍走共享服务和原回退，不进入访客播放路径', () {
    final download = entry
        .split('downloadProvider.overrideWith(')[1]
        .split('playerProvider.overrideWith(')[0];
    final sourceSession =
        '''
      final session = SourceSession(
        exclusions: sourceExclusionsV3(
          song,
          quality,
          policy,
          download: true,
        ),
        candidates: buildSourceCandidatesV3(
          song,
          quality,
          policy,
          download: true,
        ),
        resolve: (candidate, token) => sourceService.resolve(
          song,
          candidate,
          token,
          purpose: CustomSourcePurpose.download,
        ),
      );
    '''
            .replaceAll(RegExp(r'\s+'), '');
    final directDownload =
        '''
      final platform = PlatformRegistry.get(song.platform);
      try {
        return await platform.getSongUrl(song.id, quality: quality);
      } on Object catch (error) {
        final result = await downloadCustomSourceFallback.resolve(
          song,
          quality,
          error,
          purpose: CustomSourcePurpose.download,
        );
        if (result == null) rethrow;
        return result.url.toString();
      }
    '''
            .replaceAll(RegExp(r'\s+'), '');
    expect(download, contains(sourceSession));
    expect(download, contains(directDownload));
    expect(download, isNot(contains('qqGuestRecovery')));
    expect(download, isNot(contains('runZoned(')));
    expect(download, isNot(contains('QuickSourceTransport.run(')));
  });

  test('W05 静态接线：旧Mconnect入口未引入访客恢复器', () {
    final original = File('lib/main.dart').readAsStringSync();
    expect(original, isNot(contains('ik_qq_guest_standard_recovery.dart')));
    expect(original, isNot(contains('IkQqGuestStandardRecovery')));
    expect(original, isNot(contains('qqGuestRecovery')));
  });
}
