import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/features/floating_lyrics/data/floating_lyrics_models.dart';
import 'package:mconnect/video_app/ik/ik_desktop_lyrics_style.dart';
import 'package:mconnect/video_app/ik/ik_smooth_lyrics_presentation.dart';

String _source(String name) =>
    File('windows/runner/$name').readAsStringSync().replaceAll('\r\n', '\n');

String _function(String source, String signature) {
  final start = source.indexOf(signature);
  expect(start, greaterThanOrEqualTo(0), reason: '必须存在真实原生接缝：$signature');
  final opening = source.indexOf('{', start);
  expect(opening, greaterThan(start));
  var depth = 1;
  for (var cursor = opening + 1; cursor < source.length; cursor++) {
    if (source[cursor] == '{') depth++;
    if (source[cursor] == '}') depth--;
    if (depth == 0) return source.substring(opening + 1, cursor);
  }
  throw StateError('原生函数边界不完整：$signature');
}

void main() {
  const settings = FloatingLyricsSettings(
    fontSize: 28,
    width: 420,
    height: 120,
    isLocked: true,
  );
  const style = IkDesktopLyricsStyle(
    fontFamily: 'Microsoft YaHei UI',
    fontSize: 31,
    currentLineColor: Color(0xff189a86),
    backgroundOpacity: .3,
  );
  const payload = FloatingLyricsPayload(
    text: '相同歌词',
    translation: '译文',
    nextText: '下一句',
    progress: .4,
    highlightProgress: .6,
    highlightRate: .001,
    isPlaying: true,
    hasSong: true,
  );

  test('T07 新请求只扩Windows呈现而不改通用字段及旧缺省', () {
    final request = ikSmoothLyricsRequest(
      payload,
      settings,
      style,
      lineKey: 'qq:one:media2:seek3:doc4:line5:10100',
      motionEnabled: true,
    );
    final presentation =
        request['windowsPresentation']! as Map<String, Object?>;
    expect(
      Map<String, Object?>.of(request)..remove('windowsPresentation'),
      payload.toJson(settings),
    );
    expect(
      Map<String, Object?>.of(presentation)
        ..remove('lineKey')
        ..remove('smoothMode')
        ..remove('motionEnabled')
        ..remove('reduceMotion'),
      style.presentation(settings),
    );
    expect(presentation['smoothMode'], isTrue);
    expect(presentation['motionEnabled'], isTrue);
    expect(presentation['reduceMotion'], isFalse);
    expect(style.presentation(settings), isNot(contains('smoothMode')));
    expect(payload.toJson(settings), isNot(contains('windowsPresentation')));
  });

  test('T07 同文字不同媒体定位及行身份逐项保留同key样式不改身份', () {
    const identities = [
      'qq:one:media2:seek3:doc4:line5:10100',
      'qq:one:media2:seek3:doc4:line6:10900',
      'qq:one:media2:seek4:doc4:line5:10100',
      'qq:one:media3:seek0:doc4:line5:10100',
      'qq:two:media4:seek0:doc5:line5:10100',
    ];
    for (final identity in identities) {
      final request = ikSmoothLyricsRequest(
        payload,
        settings,
        style,
        lineKey: identity,
        motionEnabled: true,
      );
      final presentation =
          request['windowsPresentation']! as Map<String, Object?>;
      expect(presentation['lineKey'], identity);
      expect(request['text'], payload.text);
      final changedStyle =
          ikSmoothLyricsRequest(
                payload,
                settings.copyWith(width: 600, height: 160),
                style.copyWith(fontSize: 42),
                lineKey: identity,
                motionEnabled: true,
              )['windowsPresentation']!
              as Map<String, Object?>;
      expect(changedStyle['lineKey'], identity);
      expect(changedStyle['fontSize'], 42);
    }
  });

  test('T07 缓冲冻结与暂停按钮状态分离减少动画只在新呈现生效', () {
    for (final playing in [false, true]) {
      for (final moving in [false, true]) {
        for (final reduce in [false, true]) {
          final request = ikSmoothLyricsRequest(
            payload.copyWith(isPlaying: playing),
            settings,
            style,
            lineKey: 'same-line',
            motionEnabled: moving,
            reduceMotion: reduce,
          );
          final presentation =
              request['windowsPresentation']! as Map<String, Object?>;
          expect(request['isPlaying'], playing);
          expect(presentation['motionEnabled'], moving);
          expect(presentation['reduceMotion'], reduce);
          expect(request['highlightProgress'], .6);
        }
      }
    }
  });

  test('T07 无行身份不启用平滑避免将旧内容误认新会话', () {
    final request = ikSmoothLyricsRequest(
      payload,
      settings,
      style,
      lineKey: '',
      motionEnabled: true,
    );
    final presentation =
        request['windowsPresentation']! as Map<String, Object?>;
    expect(presentation['lineKey'], isEmpty);
    expect(presentation['smoothMode'], isFalse);
  });

  test('T07 原生协议仅compact读取可选字段且缺省不启用新模式', () {
    final header = _source('compact_floating_lyrics_window.h');
    final channel = _source('floating_lyrics_channel.cpp');
    final compactStart = channel.indexOf('CompactLyricsContent content;');
    final legacyStart = channel.indexOf(
      'const std::wstring text =',
      compactStart,
    );
    expect(compactStart, greaterThanOrEqualTo(0));
    expect(legacyStart, greaterThan(compactStart));
    final compact = channel.substring(compactStart, legacyStart);
    for (final field in [
      'std::wstring line_key;',
      'bool smooth_mode = false;',
      'bool motion_enabled = true;',
      'bool reduce_motion = false;',
    ]) {
      expect(header, contains(field));
    }
    for (final assignment in [
      'content.line_key = Utf8ToWide(GetString(*presentation, "lineKey"));',
      'content.smooth_mode = GetBool(*presentation, "smoothMode", false);',
      'content.motion_enabled = GetBool(*presentation, "motionEnabled", true);',
      'content.reduce_motion = GetBool(*presentation, "reduceMotion", false);',
    ]) {
      expect(compact, contains(assignment));
    }
    final legacy = channel.substring(legacyStart);
    expect(legacy, isNot(contains('lineKey')));
    expect(legacy, isNot(contains('smoothMode')));
    expect(legacy, contains('window_.Show('));
    expect(legacy, contains('window_.Update('));
  });

  test('T07 行身份以非空lineKey显式启用同字不同句而保留旧文字比较', () {
    final source = _source('compact_floating_lyrics_window.cpp');
    final present = _function(
      source,
      'bool CompactFloatingLyricsWindow::Present(',
    );
    expect(
      present,
      contains('content.smooth_mode && !content.line_key.empty()'),
    );
    expect(present, contains('content.line_key != content_.line_key'));
    expect(present, contains('content.text != content_.text'));
    expect(present, contains('content.translation != content_.translation'));
    expect(present, contains('content.next_text != content_.next_text'));
    expect(present, contains('if (changed_line || !line_started_)'));
    expect(
      present.indexOf('content.line_key != content_.line_key'),
      lessThan(present.indexOf('content_ = content;')),
    );
    final hover = _function(
      source,
      'void CompactFloatingLyricsWindow::SetHovered(',
    );
    expect(hover, isNot(contains('line_started_ =')));
  });

  test('T07 暂停缓冲与减少动画停止运动但不改播放按钮语义', () {
    final source = _source('compact_floating_lyrics_window.cpp');
    final motion = _function(
      source,
      'bool CompactFloatingLyricsWindow::MotionEnabled()',
    );
    expect(motion, contains('content_.playing'));
    expect(motion, contains('!SmoothMode()'));
    expect(
      motion,
      contains('content_.motion_enabled && !content_.reduce_motion'),
    );
    final timer = _function(
      source,
      'void CompactFloatingLyricsWindow::UpdateTimer()',
    );
    expect(timer, contains('MotionEnabled() && needs_motion_'));
    final paint = _function(
      source,
      'bool CompactFloatingLyricsWindow::Paint()',
    );
    expect(paint, contains('const bool moving = MotionEnabled();'));
    expect(paint, contains('moving || !paused_at_ ? now : paused_at_'));
    expect(
      paint,
      contains(
        'DrawIcon(graphics, button, i, content_.playing, enabled, scale_);',
      ),
    );
    final present = _function(
      source,
      'bool CompactFloatingLyricsWindow::Present(',
    );
    expect(present, contains('const bool was_moving = MotionEnabled();'));
    expect(present, contains('was_moving && !moving'));
    expect(present, contains('!was_moving && moving && paused_at_'));
  });

  test('T07 新模式限定扫色外推并接管锚点不等待旧动画', () {
    final source = _source('compact_floating_lyrics_window.cpp');
    final progress = _function(
      source,
      'double CompactFloatingLyricsWindow::HighlightProgress(',
    );
    expect(progress, contains('SmoothMode()'));
    expect(progress, contains('std::min(elapsed, 250.0)'));
    expect(progress, contains('SmoothStep(elapsed / 80.0)'));
    final present = _function(
      source,
      'bool CompactFloatingLyricsWindow::Present(',
    );
    expect(
      present,
      contains('previous_progress - content_.highlight_progress'),
    );
    expect(present, contains('!changed_line && was_moving && moving'));
    expect(present, contains('progress_correction_ ='));
    expect(present, isNot(contains('Sleep(')));
    final paint = _function(
      source,
      'bool CompactFloatingLyricsWindow::Paint()',
    );
    expect(paint, contains('const double progress = HighlightProgress(now);'));
    expect(paint, contains('static_cast<double>(now - line_started_) / 360.0'));
  });

  test('T07 新模式长行平滑启停而缺省保留旧线性轨迹', () {
    final source = _source('compact_floating_lyrics_window.cpp');
    final easing = _function(source, 'double SmoothStep(');
    expect(easing, contains('std::clamp(value, 0.0, 1.0)'));
    expect(easing, contains('value * value * (3.0 - 2.0 * value)'));
    final paint = _function(
      source,
      'bool CompactFloatingLyricsWindow::Paint()',
    );
    expect(paint, contains('SmoothStep((phase - 0.9) / travel)'));
    expect(paint, contains('SmoothStep((phase - 1.8 - travel) / travel)'));
    expect(paint, contains('static_cast<float>(phase - 0.9) * speed'));
    expect(
      paint,
      contains('distance - static_cast<float>(phase - 1.8 - travel) * speed'),
    );
  });

  test('T07 新模式隐藏后拒迟到update而显式show允许重新开启', () {
    final source = _source('compact_floating_lyrics_window.cpp');
    final present = _function(
      source,
      'bool CompactFloatingLyricsWindow::Present(',
    );
    expect(
      present,
      contains('if (closed_by_user_ && !explicit_show) return true;'),
    );
    expect(present, contains('if (explicit_show) closed_by_user_ = false;'));
    expect(
      present,
      contains('if (smooth && smooth_hidden_ && !explicit_show) return true;'),
    );
    expect(present, contains('if (explicit_show) smooth_hidden_ = false;'));
    expect(
      present.indexOf('if (closed_by_user_ && !explicit_show) return true;'),
      lessThan(present.indexOf('content_ = content;')),
    );
    final hide = _function(source, 'void CompactFloatingLyricsWindow::Hide()');
    expect(hide, contains('if (SmoothMode()) smooth_hidden_ = true;'));
    expect(hide, isNot(contains('closed_by_user_ =')));
    expect(hide, contains('visible_ = false;'));
    expect(hide, contains('KillTimer(window_, kMotionTimer);'));
  });
}
