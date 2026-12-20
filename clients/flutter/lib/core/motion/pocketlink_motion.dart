import 'package:material_ui/material_ui.dart';

import '../settings/app_settings.dart';

/// Shared motion timings and reduced-motion policy for PocketLink widgets.
/// AppSettings applies the user's speed globally through Flutter timeDilation;
/// these base durations therefore remain stable across all feature screens.
abstract final class PocketLinkMotion {
  static const Duration settingsExpand = Duration(milliseconds: 300);
  static const Duration settingsReveal = Duration(milliseconds: 520);
  static const Duration contentReveal = Duration(milliseconds: 520);
  static const Duration searchCollapse = Duration(milliseconds: 900);
  static const Duration shimmerCycle = Duration(seconds: 2);
  static const Duration rowStagger = Duration(milliseconds: 300);
  static const Duration highlight = Duration(milliseconds: 450);
  static const Duration playerPage = Duration(milliseconds: 420);

  static bool enabled(BuildContext context) =>
      AppSettings.instance.animationsEnabled &&
      !MediaQuery.disableAnimationsOf(context);

  static Duration duration(BuildContext context, Duration base) =>
      enabled(context) ? base : Duration.zero;
}
