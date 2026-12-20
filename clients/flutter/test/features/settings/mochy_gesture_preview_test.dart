import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/settings/mochy_customisation_previews.dart';

void main() {
  testWidgets('gesture preview uses the real Music dock button and one action at a time', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              child: MochyGesturePreview(
                leftAction: 'next',
                rightAction: 'previous',
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    expect(find.text('PocketLink track'), findsNothing);
    expect(find.text('Next'), findsNothing);
    expect(find.text('Previous'), findsNothing);

    await tester.pump(const Duration(milliseconds: 720));
    expect(find.text('Next'), findsOneWidget);
    expect(find.text('Previous'), findsNothing);

    await tester.pump(const Duration(milliseconds: 960));
    expect(find.text('Next'), findsNothing);
    expect(find.text('Previous'), findsOneWidget);
  });

  testWidgets('disabled gesture preview stays centered without action labels', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 220,
              child: MochyGesturePreview(
                leftAction: 'next',
                rightAction: 'previous',
                enabled: false,
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(seconds: 3));
    expect(find.byIcon(Icons.music_note_rounded), findsOneWidget);
    expect(find.text('Next'), findsNothing);
    expect(find.text('Previous'), findsNothing);
  });
}
