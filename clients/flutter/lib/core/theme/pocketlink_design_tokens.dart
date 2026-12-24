import 'package:material_ui/material_ui.dart';

/// Shared visual constants for PocketLink's restrained smoked-glass interface.
/// These values describe surfaces and geometry; user-selected accent colours
/// remain owned by AppSettings.
abstract final class PocketLinkDesignTokens {
  static const Color background = Color(0xFF000000);
  static const Color surface = Color(0xFF121214);
  static const Color surfaceElevated = Color(0xFF1C1C1E);
  static const Color surfaceRaised = Color(0xFF282830);
  static const Color surfaceSelected = Color(0xFF3A3A3E);
  static const Color searchSurface = Color(0xFF141416);
  static const Color searchFocused = Color(0xFF1E1E21);
  static const Color primaryText = Color(0xFFF5F5F7);
  static const Color secondaryText = Color(0xFF9A9BA3);
  static const Color mutedText = Color(0xFF6F7078);
  static const Color divider = Color(0x0FFFFFFF);
  static const Color outline = Color(0xFF343438);
  static const Color settingsIsland = Color(0xFF141416);
  static const Color settingsPreviewWell = Color(0xFF1E1E22);
  static const Color settingsInactiveBorder = Color(0xFF2A2A2E);

  static const double pageHorizontalPadding = 20;
  static const double settingsSearchHeight = 52;
  static const double settingsGroupRadius = 28;
  static const double settingsBubbleRadius = 20;
  static const double settingsNestedRadius = 22;
  static const double settingsIconWellSize = 32;
  static const double settingsBackButtonSize = 40;
  static const double settingsHeaderHeight = 88;
  static const double settingsIslandRadius = 24;
  static const double settingsPreviewRadius = 16;
  static const double settingsSliderRadius = 20;
  static const double settingsSectionGap = 12;
  static const double settingsPairedSliderGap = 8;
  static const double settingsActiveBorderWidth = 1.5;
}
