import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/core/motion/pocketlink_motion.dart';

void main() {
  testWidgets('shared motion policy disables animation when requested by system',
      (tester) async {
    var enabled = true;
    var duration = const Duration(milliseconds: 300);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Builder(
          builder: (context) {
            enabled = PocketLinkMotion.enabled(context);
            duration = PocketLinkMotion.duration(
              context,
              PocketLinkMotion.settingsExpand,
            );
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(enabled, isFalse);
    expect(duration, Duration.zero);
  });
}
