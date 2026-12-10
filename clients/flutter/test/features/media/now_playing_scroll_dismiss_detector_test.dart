import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/now_playing_scroll_dismiss_detector.dart';

void main() {
  Widget buildSubject({
    required VoidCallback onDismiss,
    ValueChanged<double>? onUpdate,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: NowPlayingScrollDismissDetector(
          onDismissDragStart: () {},
          onDismissDragUpdate: onUpdate ?? (_) {},
          onDismissDragEnd: (_) => onDismiss(),
          child: SizedBox(
            height: 300,
            child: SingleChildScrollView(
              child: SizedBox(
                height: 700,
                child: const Text('Scrollable content'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('downward swipe at scroll origin dismisses Now Playing',
      (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(buildSubject(onDismiss: () => dismissals++));

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 160));
    await tester.pump();

    expect(dismissals, 1);
  });

  testWidgets('direction is locked after the initial 8 px of movement',
      (tester) async {
    var starts = 0;
    var ends = 0;
    final updates = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NowPlayingScrollDismissDetector(
            onDismissDragStart: () => starts++,
            onDismissDragUpdate: updates.add,
            onDismissDragEnd: (_) => ends++,
            child: const SizedBox(
              height: 300,
              child: SingleChildScrollView(
                child: SizedBox(height: 700, child: Text('Scrollable content')),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(0, 6));
    await tester.pump();
    expect(starts, 0);
    expect(updates, isEmpty);

    await gesture.moveBy(const Offset(0, 3));
    await tester.pump();
    expect(starts, 1);
    expect(updates.fold<double>(0, (sum, value) => sum + value), 9);

    await gesture.up();
    await tester.pump();
    expect(ends, 1);
  });

  testWidgets('movement below 8 px does not start dismissal on release',
      (tester) async {
    var starts = 0;
    var ends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NowPlayingScrollDismissDetector(
            onDismissDragStart: () => starts++,
            onDismissDragUpdate: (_) {},
            onDismissDragEnd: (_) => ends++,
            child: const SizedBox(
              height: 300,
              child: SingleChildScrollView(
                child: SizedBox(height: 700),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(0, 6));
    await gesture.up();
    await tester.pump();

    expect(starts, 0);
    expect(ends, 0);
  });

  testWidgets('downward drag follows the finger before release', (tester) async {
    final updates = <double>[];
    var starts = 0;
    var ends = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NowPlayingScrollDismissDetector(
            onDismissDragStart: () => starts++,
            onDismissDragUpdate: updates.add,
            onDismissDragEnd: (_) => ends++,
            child: const SizedBox(
              height: 300,
              child: SingleChildScrollView(
                child: SizedBox(height: 700, child: Text('Scrollable content')),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(0, 48));
    await tester.pump();

    expect(starts, 1);
    expect(updates, isNotEmpty);
    expect(updates.fold<double>(0, (sum, value) => sum + value), 48);
    expect(ends, 0);

    await gesture.up();
    await tester.pump();
    expect(ends, 1);
  });

  testWidgets('downward swipe while content is scrolled preserves scrolling',
      (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(buildSubject(onDismiss: () => dismissals++));

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -220));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.pixels, greaterThan(0));

    final offsetBefore = scrollable.position.pixels;
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 100));
    await tester.pumpAndSettle();

    expect(dismissals, 0);
    expect(scrollable.position.pixels, lessThan(offsetBefore));
  });

  testWidgets('gesture setting disables scroll dismissal', (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NowPlayingScrollDismissDetector(
            enabled: false,
            onDismissDragStart: () {},
            onDismissDragUpdate: (_) {},
            onDismissDragEnd: (_) => dismissals++,
            child: const SizedBox(
              height: 300,
              child: SingleChildScrollView(
                child: SizedBox(height: 700),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 180));
    await tester.pump();

    expect(dismissals, 0);
  });

  testWidgets('horizontal swipe does not dismiss Now Playing', (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(buildSubject(onDismiss: () => dismissals++));

    await tester.drag(find.byType(SingleChildScrollView), const Offset(180, 0));
    await tester.pump();

    expect(dismissals, 0);
  });

  testWidgets('diagonal swipe locks horizontal and never starts dismissal', (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(buildSubject(onDismiss: () => dismissals++));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(22, 10));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 42));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(dismissals, 0);
  });

  testWidgets('near-diagonal downward movement locks vertical dismissal',
      (tester) async {
    var starts = 0;
    var ends = 0;
    final updates = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: NowPlayingScrollDismissDetector(
            onDismissDragStart: () => starts++,
            onDismissDragUpdate: updates.add,
            onDismissDragEnd: (_) => ends++,
            child: const SizedBox(
              height: 300,
              child: SingleChildScrollView(
                child: SizedBox(height: 700),
              ),
            ),
          ),
        ),
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(10, 9));
    await tester.pump();
    expect(starts, 1);
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    expect(starts, 1);
    expect(ends, 1);
    expect(updates.fold<double>(0, (sum, value) => sum + value), 9);
  });

  testWidgets('pointer cancellation ends an active vertical dismissal', (tester) async {
    var dismissals = 0;
    await tester.pumpWidget(buildSubject(onDismiss: () => dismissals++));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(SingleChildScrollView)),
    );
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump();
    await gesture.cancel();
    await tester.pump();
    expect(dismissals, 1);
  });
}
