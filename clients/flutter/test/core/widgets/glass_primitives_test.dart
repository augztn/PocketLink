import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pocketlink_client/core/settings/app_settings.dart';
import 'package:pocketlink_client/core/theme/glass_theme.dart';
import 'package:pocketlink_client/core/widgets/glass_primitives.dart';
import 'package:pocketlink_client/core/widgets/liquid_glass_pill.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
  });

  test('GlassTheme interpolates geometry and surface colours', () {
    const start = GlassTheme(cornerRadiusScale: 0.8);
    const end = GlassTheme(cornerRadiusScale: 1.2);
    final middle = start.lerp(end, 0.5);

    expect(middle.cornerRadiusScale, closeTo(1.0, 0.001));
  });

  testWidgets('fresh-install glass defaults mount the backdrop filter', (tester) async {
    final settings = AppSettings.instance;
    expect(settings.useLiquidGlass, isTrue);
    expect(settings.glassBlurStrength, 25);
    expect(settings.glassElementBlurEnabled, isTrue);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            GlassTheme.fromSettings(
              cornerRadiusScale: settings.glassCornerRadiusScale,
              blurSigma: settings.glassBlurStrength,
              blurEnabled: settings.useLiquidGlass,
            ),
          ],
        ),
        home: const Scaffold(
          body: GlassSurface(
            tier: GlassTier.standard,
            child: Text('Default frosted surface'),
          ),
        ),
      ),
    );

    expect(find.text('Default frosted surface'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsOneWidget);
  });

  testWidgets('legacy glass entry points delegate to the shared surface', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              LiquidGlassSurface(
                radius: BorderRadius.all(Radius.circular(18)),
                child: Text('Liquid surface'),
              ),
              SmokedGlassSurface(
                radius: BorderRadius.all(Radius.circular(18)),
                child: Text('Smoked surface'),
              ),
              LiquidGlassPill(
                radius: BorderRadius.all(Radius.circular(999)),
                child: Text('Legacy pill'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.byType(GlassSurface), findsNWidgets(3));
  });

  testWidgets('glass surface applies the global corner radius scale', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [
            GlassTheme(cornerRadiusScale: 1.2, blurEnabled: false),
          ],
        ),
        home: const Scaffold(
          body: GlassSurface(
            radius: BorderRadius.all(Radius.circular(20)),
            child: Text('Scaled surface'),
          ),
        ),
      ),
    );

    final clip = tester.widget<ClipRRect>(find.byType(ClipRRect).first);
    expect(clip.borderRadius, BorderRadius.circular(24));
  });

  testWidgets('glass blur setting updates mounted shared surfaces', (tester) async {
    final settings = AppSettings.instance;
    await settings.setUseLiquidGlass(true);
    await settings.setGlassElementBlurEnabled(true);
    await settings.setGlassBlurStrength(18);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            GlassTheme.fromSettings(
              cornerRadiusScale: settings.glassCornerRadiusScale,
              blurSigma: settings.glassBlurStrength,
              blurEnabled: true,
            ),
          ],
        ),
        home: const Scaffold(
          body: GlassSurface(child: Text('Live settings surface')),
        ),
      ),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);

    await settings.setUseLiquidGlass(false);
    await tester.pump();
    expect(find.byType(BackdropFilter), findsNothing);

    await settings.setUseLiquidGlass(true);
    await tester.pump();
    expect(find.byType(BackdropFilter), findsOneWidget);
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

  testWidgets('shared blur policy applies quality and Element Blur gates', (tester) async {
    final settings = AppSettings.instance;
    await settings.setUseLiquidGlass(true);
    await settings.setGlassElementBlurEnabled(true);
    await settings.setGlassBlurQuality('low');
    await settings.setGlassBlurStrength(20);

    var subtleAllowed = true;
    var elevatedAllowed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: [
            GlassTheme.fromSettings(
              cornerRadiusScale: 1,
              blurSigma: 20,
              blurEnabled: true,
            ),
          ],
        ),
        home: AnimatedBuilder(
          animation: settings,
          builder: (context, _) {
            subtleAllowed = shouldUseGlassBlur(
              context,
              tier: GlassTier.subtle,
            );
            elevatedAllowed = shouldUseGlassBlur(
              context,
              tier: GlassTier.elevated,
            );
            return const SizedBox();
          },
        ),
      ),
    );

    expect(subtleAllowed, isFalse);
    expect(elevatedAllowed, isTrue);

    await settings.setGlassElementBlurEnabled(false);
    await tester.pump();
    expect(elevatedAllowed, isFalse);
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
