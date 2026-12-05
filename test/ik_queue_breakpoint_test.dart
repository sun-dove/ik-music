import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mconnect/video_app/ik/ik_shell.dart';

void main() {
  for (final width in [1023.0, 1024.0, 1180.0, 1280.0]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('QUEUE-1024 阈值与可达性 $width/$scale', (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var queueCalls = 0;
        await tester.pumpWidget(
          MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: IkShell(
              index: 0,
              onSelect: (_) {},
              pages: const [
                SizedBox.expand(key: ValueKey('queue-main-area')),
                SizedBox(),
                SizedBox(),
                SizedBox(),
              ],
              queue: Center(
                child: TextButton(
                  key: const ValueKey('queue-entry'),
                  onPressed: () => queueCalls++,
                  child: const Text('播放队列'),
                ),
              ),
              miniPlayer: const SizedBox(height: 62),
            ),
          ),
        );
        final queue = find.byKey(const ValueKey('queue-entry'));
        if (width >= 1024) {
          expect(queue.hitTestable(), findsOneWidget);
          await tester.tap(queue);
          expect(queueCalls, 1);
          final main = tester.getRect(
            find.byKey(const ValueKey('queue-main-area')),
          );
          final queueBounds = tester.getRect(queue);
          expect(main.width, greaterThan(500));
          expect(main.right, lessThan(queueBounds.left));
          expect(queueBounds.right, lessThanOrEqualTo(width));
        } else {
          expect(queue, findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('QUEUE-1024 没有队列不留空栏', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: IkShell(
          index: 0,
          onSelect: (_) {},
          pages: const [
            SizedBox.expand(key: ValueKey('queue-main-area')),
            SizedBox(),
            SizedBox(),
            SizedBox(),
          ],
          miniPlayer: const SizedBox(height: 62),
        ),
      ),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('queue-main-area'))).width,
      1111,
    );
    expect(tester.takeException(), isNull);
  });
}
