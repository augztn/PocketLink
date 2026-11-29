import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketlink_client/features/media/discover/discover_page_motion.dart';

void main() {
  testWidgets('uses fallback while multiple PageViews share a controller',
      (tester) async {
    final controller = PageController(initialPage: 4);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            Expanded(
              child: PageView(
                controller: controller,
                children: List.generate(6, (_) => const SizedBox.expand()),
              ),
            ),
            Expanded(
              child: PageView(
                controller: controller,
                children: List.generate(6, (_) => const SizedBox.expand()),
              ),
            ),
          ],
        ),
      ),
    );

    expect(controller.positions, hasLength(2));
    expect(hasSinglePageControllerClient(controller), isFalse);
    expect(safePageControllerPage(controller, 123.0), 123.0);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('reads page when exactly one PageView is attached',
      (tester) async {
    final controller = PageController(initialPage: 4);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: PageView(
          controller: controller,
          children: List.generate(6, (_) => const SizedBox.expand()),
        ),
      ),
    );

    expect(hasSinglePageControllerClient(controller), isTrue);
    expect(safePageControllerPage(controller, 123.0), 4.0);

    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });
}
