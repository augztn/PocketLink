import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocketlink_client/core/settings/app_settings.dart';
import 'package:pocketlink_client/features/media/discover/discover_reveal_widgets.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    await AppSettings.instance.setDiscoverMotion(true);
  });

  testWidgets('shelf waits until it enters the viewport', (tester) async {
    tester.view.physicalSize = const Size(400, 300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = ScrollController();
    final seen = <String>{};
    addTearDown(controller.dispose);

    await tester.pumpWidget(MaterialApp(
      home: SizedBox(
        height: 300,
        child: CustomScrollView(
          controller: controller,
          slivers: [
            const SliverToBoxAdapter(child: SizedBox(height: 400)),
            SliverToBoxAdapter(
              child: DiscoverShelfReveal(
                revealKey: 'shelf',
                child: const SizedBox(height: 80, child: Text('Shelf')),
                scrollController: controller,
                seenKeys: seen,
                revealDelay: () => Duration.zero,
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 800)),
          ],
        ),
      ),
    ));

    await tester.pump();
    expect(seen, isEmpty);
    controller.jumpTo(400);
    await tester.pump();
    await tester.pump();
    expect(seen, contains('shelf'));
    expect(find.byType(Opacity), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 520));
    expect(find.byType(Opacity), findsNothing);
    expect(find.text('Shelf'), findsOneWidget);
  });

  testWidgets('card respects stagger delay and remembers completed keys', (tester) async {
    final seen = <String>{};
    await tester.pumpWidget(MaterialApp(
      home: DiscoverCardReveal(
        revealKey: 'card',
        child: const Text('Card'),
        seenKeys: seen,
        delay: const Duration(milliseconds: 120),
      ),
    ));

    expect(seen, contains('card'));
    expect(find.byType(Opacity), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.byType(Opacity), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 520));
    expect(find.byType(Opacity), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(
      home: DiscoverCardReveal(
        revealKey: 'card',
        child: const Text('Card'),
        seenKeys: seen,
        delay: const Duration(seconds: 1),
      ),
    ));
    expect(find.byType(Opacity), findsNothing);
  });

  testWidgets('disabling Discover motion completes an active card reveal', (tester) async {
    final seen = <String>{};
    await tester.pumpWidget(MaterialApp(
      home: DiscoverCardReveal(
        revealKey: 'motion-toggle',
        child: const Text('Card'),
        seenKeys: seen,
        delay: const Duration(seconds: 5),
      ),
    ));

    expect(find.byType(Opacity), findsOneWidget);
    await AppSettings.instance.setDiscoverMotion(false);
    await tester.pump();
    expect(seen, contains('motion-toggle'));
    expect(find.byType(Opacity), findsNothing);

    await AppSettings.instance.setDiscoverMotion(true);
  });

  testWidgets('motion disabled before mount skips the reveal animation', (tester) async {
    await AppSettings.instance.setDiscoverMotion(false);
    final seen = <String>{};
    await tester.pumpWidget(MaterialApp(
      home: DiscoverCardReveal(
        revealKey: 'no-motion',
        child: const Text('Card'),
        seenKeys: seen,
        delay: Duration.zero,
      ),
    ));

    expect(find.byType(Opacity), findsNothing);
    expect(seen, contains('no-motion'));
    await AppSettings.instance.setDiscoverMotion(true);
  });
}
