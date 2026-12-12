import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:progressive_background_blur/progressive_background_blur.dart'
    as shader_blur;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pocketlink_client/core/settings/app_settings.dart';
import 'package:pocketlink_client/core/theme/glass_theme.dart';
import 'package:pocketlink_client/core/widgets/feathered_glass_header.dart';
import 'package:pocketlink_client/core/widgets/liquid_glass_pill.dart';
import 'package:pocketlink_client/core/widgets/pocketlink_app_bar.dart';
import 'package:pocketlink_client/core/widgets/progressive_blur.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.instance.reloadPreferences();
    await AppSettings.instance.setUseLiquidGlass(true);
    await AppSettings.instance.setProgressiveBlurEnabled(true);
  });

  testWidgets('header uses one continuous shader backdrop blur', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: FeatheredGlassHeaderBackground()),
      ),
    );

    expect(find.byType(ProgressiveBlur), findsOneWidget);
    expect(find.byType(shader_blur.ProgressiveBlur), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(BackdropGroup), findsNothing);
    expect(find.byType(ShaderMask), findsNothing);
    final blur = tester.widget<shader_blur.ProgressiveBlur>(
      find.byType(shader_blur.ProgressiveBlur),
    );
    expect(blur.sigmaStart, 75);
    expect(blur.sigmaEnd, 0);
  });

  testWidgets('header blur follows the shared 0–50 strength setting',
      (tester) async {
    await AppSettings.instance.setBlurStrength(40);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: FeatheredGlassHeaderBackground()),
      ),
    );

    final blur = tester.widget<shader_blur.ProgressiveBlur>(
      find.byType(shader_blur.ProgressiveBlur),
    );
    expect(blur.sigmaStart, 120);
  });

  testWidgets('continuous blur reverses direction without adding layers',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 100,
            child: ProgressiveBlur(strongestAtBottom: true),
          ),
        ),
      ),
    );

    final blur = tester.widget<shader_blur.ProgressiveBlur>(
      find.byType(shader_blur.ProgressiveBlur),
    );
    expect(blur.begin, Alignment.bottomCenter);
    expect(blur.end, Alignment.topCenter);
    expect(blur.sigmaStart, 72);
    expect(blur.sigmaEnd, 0);
    expect(find.byType(Positioned), findsNothing);
  });

  testWidgets('shader blur converts logical sigma to physical pixels', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(devicePixelRatio: 3),
          child: const Scaffold(
            body: SizedBox(
              height: 100,
              child: ProgressiveBlur(),
            ),
          ),
        ),
      ),
    );

    final blur = tester.widget<shader_blur.ProgressiveBlur>(
      find.byType(shader_blur.ProgressiveBlur),
    );
    expect(blur.sigmaStart, 72);
    expect(blur.sigmaEnd, 0);
  });

  testWidgets('header fills only the status bar and compact toolbar',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.only(top: 24)),
          child: const Scaffold(body: FeatheredGlassHeaderBackground()),
        ),
      ),
    );
    final bounds = find.byWidgetPredicate(
      (widget) => widget is SizedBox && widget.height == 80,
    );
    expect(tester.getSize(bounds).height, 80);
  });


  testWidgets('shared app bar keeps title row compact over one feathered blur',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            devicePixelRatio: 3,
            padding: EdgeInsets.only(top: 24),
          ),
          child: Scaffold(
            appBar: const PocketLinkAppBar(
              title: Text('Files'),
              showMoreMenu: false,
            ),
            extendBodyBehindAppBar: true,
            body: ListView(
              padding: const EdgeInsets.only(top: 94),
              children: const [
                SizedBox(height: 1200, child: Text('Scrollable content')),
              ],
            ),
          ),
        ),
      ),
    );

    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.bottom, isNull);
    expect(appBar.preferredSize.height, kToolbarHeight);
    expect(find.text('Files'), findsOneWidget);

    final blurFinder = find.byType(ProgressiveBlur);
    expect(blurFinder, findsOneWidget);
    final blur = tester.widget<ProgressiveBlur>(blurFinder);
    expect(blur.maxSigma, 25);
    expect(blur.endSigma, 0);

    final shader = tester.widget<shader_blur.ProgressiveBlur>(
      find.byType(shader_blur.ProgressiveBlur),
    );
    expect(shader.sigmaStart, 75);
    expect(shader.sigmaEnd, 0);
    // The AppBar clips the decorative header to the status bar + toolbar;
    // the 112dp tail remains a layout measurement only, not a painted shelf.
    expect(tester.getSize(blurFinder).height, 80);
    expect(tester.getSize(find.byType(AppBar)).height, 80);
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pumpAndSettle();
    expect(find.text('Files'), findsOneWidget);
  });


  testWidgets('dark header has a readable default acrylic scrim',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: const Scaffold(body: FeatheredGlassHeaderBackground()),
      ),
    );

    final gradients = tester.widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((decoration) => decoration.gradient)
        .whereType<LinearGradient>();
    expect(
      gradients.any((gradient) =>
          gradient.colors.first == const Color(0xF2000000) &&
          gradient.colors.last == Colors.transparent),
      isTrue,
    );
  });

  testWidgets('legacy per-screen tint cannot override the shared scrim',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: const Scaffold(
          body: FeatheredGlassHeaderBackground(
            darkTint: [
              Color(0xD9000000),
              Color(0x66000000),
              Colors.transparent,
            ],
          ),
        ),
      ),
    );

    final gradients = tester.widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((decoration) => decoration.gradient)
        .whereType<LinearGradient>();
    expect(
      gradients.any((gradient) =>
          gradient.colors.length == 5 &&
          gradient.colors.first == const Color(0xF2000000) &&
          gradient.colors.last == Colors.transparent &&
          gradient.colors.length == gradient.stops!.length),
      isTrue,
    );
  });

  testWidgets('progressive blur setting disables shader while retaining header scrim',
      (tester) async {
    await tester.runAsync(
      () => AppSettings.instance.setProgressiveBlurEnabled(false),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: const Scaffold(body: FeatheredGlassHeaderBackground()),
      ),
    );

    expect(find.byType(ProgressiveBlur), findsNothing);
    expect(find.byType(shader_blur.ProgressiveBlur), findsNothing);
    final gradients = tester.widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((box) => box.decoration)
        .whereType<BoxDecoration>()
        .map((decoration) => decoration.gradient)
        .whereType<LinearGradient>();
    expect(
      gradients.any((gradient) =>
          gradient.colors.first == const Color(0xF2000000) &&
          gradient.colors.last == Colors.transparent),
      isTrue,
    );
    await tester.runAsync(
      () => AppSettings.instance.setProgressiveBlurEnabled(true),
    );
  });

  testWidgets('Liquid Glass UI setting controls dock and header buttons',
      (tester) async {
    await tester.runAsync(
      () => AppSettings.instance.setUseLiquidGlass(false),
    );
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          extensions: const [GlassTheme(blurEnabled: true)],
        ),
        home: Scaffold(
          body: Row(
            children: [
              const Expanded(
                child: LiquidGlassSurface(
                  radius: BorderRadius.all(Radius.circular(28)),
                  refractive: true,
                  child: Text('Dock'),
                ),
              ),
              GlassCircleButton(
                tooltip: 'Open menu',
                onPressed: () => tapped = true,
                child: const Icon(Icons.menu_rounded),
              ),
            ],
          ),
        ),
      ),
    );
    final button = find.byType(GlassCircleButton);
    expect(tester.getSize(button), const Size(48, 48));
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.tapAt(tester.getCenter(button) + const Offset(20, 0));
    expect(tapped, isTrue);

    await tester.runAsync(
      () => AppSettings.instance.setUseLiquidGlass(true),
    );
    await tester.pump();
    expect(find.byType(BackdropFilter), findsNWidgets(2));
    expect(find.byTooltip('Open menu'), findsOneWidget);
  });
}
