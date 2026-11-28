import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/features/media/poster_cover_ring.dart';

void main() {
  group('PosterRingGeometry', () {
    test('portrait ring maps the visible lower arc from start to end', () {
      const geometry = PosterRingGeometry(
        center: Offset(39, 18),
        radius: 342,
        size: Size(300, 700),
        landscape: false,
      );
      final startAngle = geometry.startAngle;
      final endAngle = geometry.endAngle;
      final start = geometry.center +
          Offset(geometry.barRadius * math.cos(startAngle),
              geometry.barRadius * math.sin(startAngle));
      final end = geometry.center +
          Offset(geometry.barRadius * math.cos(endAngle),
              geometry.barRadius * math.sin(endAngle));

      expect(geometry.fractionAt(start), closeTo(0, 0.001));
      expect(geometry.fractionAt(end), closeTo(1, 0.001));
      expect(startAngle, greaterThan(endAngle));
    });

    test('landscape ring maps the visible right arc from top to bottom', () {
      const geometry = PosterRingGeometry(
        center: Offset(24, 180),
        radius: 572,
        size: Size(800, 360),
        landscape: true,
      );
      final startAngle = geometry.startAngle;
      final endAngle = geometry.endAngle;
      final start = geometry.center +
          Offset(geometry.barRadius * math.cos(startAngle),
              geometry.barRadius * math.sin(startAngle));
      final end = geometry.center +
          Offset(geometry.barRadius * math.cos(endAngle),
              geometry.barRadius * math.sin(endAngle));

      expect(geometry.fractionAt(start), closeTo(0, 0.001));
      expect(geometry.fractionAt(end), closeTo(1, 0.001));
      expect(startAngle, lessThan(endAngle));
    });

    test('hit testing accepts the seek arc and rejects unrelated content', () {
      const geometry = PosterRingGeometry(
        center: Offset(39, 18),
        radius: 342,
        size: Size(300, 700),
        landscape: false,
      );
      final angle = (geometry.startAngle + geometry.endAngle) / 2;
      final onRing = geometry.center +
          Offset(geometry.barRadius * math.cos(angle),
              geometry.barRadius * math.sin(angle));

      expect(geometry.hitTest(onRing), isTrue);
      expect(geometry.hitTest(const Offset(150, 650)), isFalse);
    });
    testWidgets('tapping the visible arc seeks to its progress', (tester) async {
      const size = Size(300, 700);
      const center = Offset(39, 18);
      const radius = 342.0;
      const duration = Duration(minutes: 3, seconds: 20);
      final expansion = ValueNotifier<double>(0);
      Duration? seekTarget;

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: PosterCoverRing(
                center: center,
                radius: radius,
                landscape: false,
                position: const Duration(minutes: 1),
                duration: duration,
                onSeek: (value) => seekTarget = value,
                expansion: expansion,
                isPlaying: false,
                trackIdentity: 'test-track',
              ),
            ),
          ),
        ),
      );

      final actualSize = tester.getSize(find.byType(PosterCoverRing));
      final geometry = PosterRingGeometry(
        center: center,
        radius: radius,
        size: actualSize,
        landscape: false,
      );
      final angle = (geometry.startAngle + geometry.endAngle) / 2;
      final localPoint = center +
          Offset(
            geometry.barRadius * math.cos(angle),
            geometry.barRadius * math.sin(angle),
          );
      final origin = tester.getTopLeft(find.byType(PosterCoverRing));
      await tester.tapAt(origin + localPoint);
      await tester.pump();

      expect(seekTarget, isNotNull);
      expect(seekTarget!.inSeconds, closeTo(duration.inSeconds / 2, 1));
      await tester.pumpWidget(const SizedBox.shrink());
      expansion.dispose();
    });
  });
}
