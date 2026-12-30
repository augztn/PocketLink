import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart' show timeDilation;
import 'package:provider/provider.dart';

import 'features/files/file_browser_state_store.dart';
import 'features/media/media_browser_state_store.dart';

import 'core/settings/app_settings.dart';
import 'core/theme/pocketlink_design_tokens.dart';
import 'core/theme/glass_theme.dart';
import 'core/logging/diagnostic_observer.dart';
import 'core/widgets/persistent_overlay_host.dart';
import 'core/navigation/pocketlink_navigation.dart';
import 'core/navigation/pocketlink_page_transitions.dart';
import 'features/media/global_media_overlay.dart';
import 'features/connection/connection_screen.dart';

class PocketLinkApp extends StatefulWidget {
  const PocketLinkApp({super.key});

  @override
  State<PocketLinkApp> createState() => _PocketLinkAppState();
}

class _PocketLinkAppState extends State<PocketLinkApp> {
  final _settings = AppSettings.instance;

  @override
  void initState() {
    super.initState();
    _settings.addListener(_settingsChanged);
    _settings.load();
  }

  void _settingsChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _settings.removeListener(_settingsChanged);
    super.dispose();
  }

  ThemeData _theme({required Brightness brightness, bool amoled = false}) {
    final isDark = brightness == Brightness.dark;
    final seed = ColorScheme.fromSeed(
      seedColor: Color(_settings.accentColorValue),
      brightness: brightness,
    );
    final scheme = isDark
        ? seed.copyWith(
            primary: seed.primary,
            onPrimary: seed.onPrimary,
            primaryContainer: seed.primaryContainer,
            onPrimaryContainer: seed.onPrimaryContainer,
            secondary: const Color(0xFF2DD4BF),
            onSecondary: const Color(0xFF002024),
            secondaryContainer: const Color(0xFF12343A),
            onSecondaryContainer: const Color(0xFF9AF0FA),
            tertiary: const Color(0xFF8D72E8),
            onTertiary: Colors.white,
            tertiaryContainer: const Color(0xFF2D2452),
            onTertiaryContainer: const Color(0xFFE9DDFF),
            surface: PocketLinkDesignTokens.background,
            onSurface: const Color(0xFFF3F5FA),
            onSurfaceVariant: const Color(0xFFA0A7BA),
            surfaceContainerLowest: PocketLinkDesignTokens.background,
            surfaceContainerLow: PocketLinkDesignTokens.surfaceElevated,
            surfaceContainer: PocketLinkDesignTokens.surface,
            surfaceContainerHigh: const Color(0xFF22252C),
            surfaceContainerHighest: const Color(0xFF2A2D36),
            outline: const Color(0xFF343844),
            outlineVariant: PocketLinkDesignTokens.outline,
            error: const Color(0xFFFF6B6B),
          )
        : seed.copyWith(
            primary: seed.primary,
            onPrimary: seed.onPrimary,
            primaryContainer: seed.primaryContainer,
            onPrimaryContainer: seed.onPrimaryContainer,
            secondary: const Color(0xFF0E8FA0),
            onSecondary: Colors.white,
            secondaryContainer: const Color(0xFFD4F2F6),
            onSecondaryContainer: const Color(0xFF00363D),
            tertiary: const Color(0xFF6D4AFF),
            onTertiary: Colors.white,
            tertiaryContainer: const Color(0xFFEDE8FF),
            onTertiaryContainer: const Color(0xFF28127A),
            surface: Colors.white,
            onSurface: const Color(0xFF131726),
            onSurfaceVariant: const Color(0xFF525A74),
            error: const Color(0xFFDC2626),
            onError: Colors.white,
            surfaceContainerLowest: Colors.white,
            surfaceContainerLow: Colors.white,
            surfaceContainer: const Color(0xFFEBEFF8),
            surfaceContainerHigh: const Color(0xFFE1E6F3),
            surfaceContainerHighest: const Color(0xFFD5DCEB),
            outline: const Color(0xFF6A738D),
            outlineVariant: const Color(0xFFD6DCEC),
          );
    final effectiveScheme = amoled && isDark
        ? scheme.copyWith(
            surface: PocketLinkDesignTokens.background,
            surfaceContainerLowest: PocketLinkDesignTokens.background,
            surfaceContainerLow: PocketLinkDesignTokens.surface,
            surfaceContainer: PocketLinkDesignTokens.surfaceElevated,
            surfaceContainerHigh: const Color(0xFF18191E),
            surfaceContainerHighest: const Color(0xFF22242B),
          )
        : scheme;

    final baseTextTheme = ThemeData(
      brightness: brightness,
      useMaterial3: true,
    ).textTheme;

    return ThemeData(
      colorScheme: effectiveScheme,
      scaffoldBackgroundColor: isDark
          ? Colors.black
          : const Color(0xFFF8FAFC),
      textTheme: baseTextTheme.apply(
        fontFamily: _settings.customFontFamily,
        bodyColor: effectiveScheme.onSurface,
        displayColor: effectiveScheme.onSurface,
      ),
      fontFamily: _settings.customFontFamily,
      useMaterial3: true,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PocketLinkPageTransitionsBuilder(),
          TargetPlatform.iOS: PocketLinkPageTransitionsBuilder(),
          TargetPlatform.linux: PocketLinkPageTransitionsBuilder(),
          TargetPlatform.macOS: PocketLinkPageTransitionsBuilder(),
          TargetPlatform.windows: PocketLinkPageTransitionsBuilder(),
        },
      ),
      visualDensity: VisualDensity.standard,
      appBarTheme: AppBarTheme(
        backgroundColor: effectiveScheme.surface,
        foregroundColor: effectiveScheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleTextStyle: baseTextTheme.titleLarge?.copyWith(
          color: effectiveScheme.onSurface,
          fontSize: 22,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.45,
        ),
      ),
      cardTheme: CardThemeData(
        color: effectiveScheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22 * _settings.glassCornerRadiusScale),
          side: BorderSide(
            color: effectiveScheme.outlineVariant.withValues(alpha: 0.48),
          ),
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: effectiveScheme.onSurfaceVariant,
        textColor: effectiveScheme.onSurface,
        minLeadingWidth: 32,
        horizontalTitleGap: 14,
        contentPadding: const EdgeInsets.symmetric(horizontal: 18),
      ),
      switchTheme: SwitchThemeData(
        trackOutlineColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.transparent
              : effectiveScheme.outlineVariant,
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: effectiveScheme.primary,
        inactiveTrackColor: effectiveScheme.surfaceContainerHighest,
        trackHeight: 3,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: effectiveScheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(28 * _settings.glassCornerRadiusScale),
        ),
      ),
      dividerColor: effectiveScheme.outlineVariant.withValues(alpha: 0.7),
      inputDecorationTheme: InputDecorationTheme(
        constraints: const BoxConstraints(minHeight: 52),
        filled: true,
        fillColor: effectiveScheme.surfaceContainerLow,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(18),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: effectiveScheme.outlineVariant.withValues(alpha: 0.55),
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: effectiveScheme.primary,
            width: 1.4,
          ),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: effectiveScheme.surfaceContainerLow,
        modalBackgroundColor: effectiveScheme.surfaceContainerLow,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28 * _settings.glassCornerRadiusScale)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: effectiveScheme.surfaceContainerHigh,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16 * _settings.glassCornerRadiusScale),
          side: BorderSide(color: effectiveScheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
    ).copyWith(
      extensions: [
        GlassTheme.fromSettings(
          cornerRadiusScale: _settings.glassCornerRadiusScale,
          blurSigma: _settings.batterySaverEnabled ? 0 : _settings.glassBlurStrength,
          blurEnabled: _settings.useLiquidGlass && !_settings.batterySaverEnabled,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final mode = _settings.themeMode;
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => FileBrowserStateStore()),
        ChangeNotifierProvider(create: (_) => MediaBrowserStateStore()),
        ChangeNotifierProvider<AppSettings>.value(value: _settings),
      ],
      child: MaterialApp(
      title: 'PocketLink',
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      debugShowCheckedModeBanner: false,
      navigatorKey: PocketLinkNavigation.navigatorKey,
      navigatorObservers: [
        DiagnosticNavigatorObserver.instance,
        PocketLinkNavigation.observer,
      ],
      themeMode: mode,
      theme: _theme(brightness: Brightness.light),
      darkTheme: _theme(brightness: Brightness.dark, amoled: _settings.amoled),
      home: const ConnectionScreen(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final reduceMotion = media.disableAnimations ||
            !_settings.animationsEnabled || _settings.batterySaverEnabled;
        // Scheduler time dilation affects every Flutter ticker in PocketLink,
        // not only Discover or route transitions. Playback itself is untouched.
        timeDilation = reduceMotion ? 0.01 : _settings.animationTimeDilation;
        final isLight = Theme.of(context).brightness == Brightness.light;
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: isLight ? Brightness.dark : Brightness.light,
            statusBarBrightness: isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarDividerColor: Colors.transparent,
            systemNavigationBarIconBrightness:
                isLight ? Brightness.dark : Brightness.light,
            systemStatusBarContrastEnforced: false,
            systemNavigationBarContrastEnforced: false,
          ),
          child: MediaQuery(
            data: media.copyWith(disableAnimations: reduceMotion),
            child: MaterialUiCompatibilityBridge(
              child: PersistentOverlayHost(
                child: GlobalMediaOverlay(
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
      },
      ),
    );
  }
}
