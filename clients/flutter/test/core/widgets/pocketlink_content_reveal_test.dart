import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:pocketlink_client/core/widgets/pocketlink_content_reveal.dart';

void main() {
  testWidgets('reveals a screen once per reveal id', (tester) async {
    const id = 'content-reveal-test-once';
    await tester.pumpWidget(
      const MaterialApp(
        home: PocketLinkContentReveal(
          revealId: id,
          child: SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await tester.pumpWidget(
      const MaterialApp(
        home: PocketLinkContentReveal(
          revealId: id,
          child: SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();

    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(PocketLinkContentReveal),
        matching: find.byType(Opacity),
      ).first,
    );
    expect(opacity.opacity, 1);
  });

  testWidgets('respects the platform reduced-motion preference',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: PocketLinkContentReveal(
            revealId: 'content-reveal-test-reduced-motion',
            child: SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pump();

    final opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(PocketLinkContentReveal),
        matching: find.byType(Opacity),
      ).first,
    );
    expect(opacity.opacity, 1);
  });
}
