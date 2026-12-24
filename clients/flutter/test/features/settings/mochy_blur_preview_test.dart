import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/settings/mochy_customisation_controls.dart';

void main() {
  Widget buildPreview({
    bool blurEnabled = true,
    bool glassEnabled = true,
    double blurStrength = 24,
    double glassStrength = 20,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 340,
          height: 184,
          child: MochyMiniScreenBlurPreview(
            blurStrength: blurStrength,
            glassStrength: glassStrength,
            blurEnabled: blurEnabled,
            glassEnabled: glassEnabled,
          ),
        ),
      ),
    );
  }

  testWidgets('preview applies progressive and glass blur independently', (tester) async {
    await tester.pumpWidget(buildPreview());
    expect(find.byType(BackdropFilter), findsNWidgets(2));

    await tester.pumpWidget(buildPreview(blurEnabled: false));
    expect(find.byType(BackdropFilter), findsOneWidget);

    await tester.pumpWidget(buildPreview(
      blurEnabled: false,
      glassEnabled: false,
    ));
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('preview accepts the full shared 0–50 strength range', (tester) async {
    await tester.pumpWidget(buildPreview(
      blurStrength: 50,
      glassStrength: 50,
    ));
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    expect(find.text('Blur 50 · Glass 50'), findsOneWidget);
  });

  testWidgets('zero blur strengths bypass both preview filters', (tester) async {
    await tester.pumpWidget(buildPreview(
      blurStrength: 0,
      glassStrength: 0,
    ));
    expect(find.byType(BackdropFilter), findsNothing);
  });
}
