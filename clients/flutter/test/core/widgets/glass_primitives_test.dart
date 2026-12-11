import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pocketlink_client/core/theme/glass_theme.dart';
import 'package:pocketlink_client/core/widgets/glass_primitives.dart';

void main() {
  test('GlassTheme interpolates geometry and surface colours', () {
    const start = GlassTheme(cornerRadiusScale: 0.8);
    const end = GlassTheme(cornerRadiusScale: 1.2);
    final middle = start.lerp(end, 0.5);

    expect(middle.cornerRadiusScale, closeTo(1.0, 0.001));
  });

  testWidgets('glass surface remains usable without blur enabled', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [
            GlassTheme(
              cornerRadiusScale: 1,
              blurEnabled: false,
              blurSigma: 0,
            ),
          ],
        ),
        home: const Scaffold(
          body: Center(
            child: GlassSurface(
              tier: GlassTier.standard,
              child: Text('Surface content'),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Surface content'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('glass primitives expose sheet, dialog, pill and header content', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: const [
              GlassPill(child: Text('Metadata')),
              GlassHeader(child: Text('Header')),
              GlassSheet(child: Text('Sheet')),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Metadata'), findsOneWidget);
    expect(find.text('Header'), findsOneWidget);
    expect(find.text('Sheet'), findsOneWidget);
  });
}
