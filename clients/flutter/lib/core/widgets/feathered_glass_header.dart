import 'package:material_ui/material_ui.dart';

import '../settings/app_settings.dart';
import 'pocketlink_scaffold.dart';
import 'progressive_blur.dart';
import 'liquid_glass_pill.dart';

/// Single source of truth for the top-edge blur used by every PocketLink section.
///
/// Scrim styling is shared; blur strength is configured in Appearance settings.
abstract final class PocketLinkHeaderBlurStyle {
  static const List<Color> darkScrim = [
    Color(0xF2000000),
    Color(0xE8000000),
    Color(0xC9000000),
    Color(0x66000000),
    Colors.transparent,
  ];
  static const List<double> scrimStops = [0.0, 0.16, 0.38, 0.68, 1.0];
}

/// Shared top-edge blur and legibility surface for edge-to-edge screens.
///
/// Legacy per-screen styling arguments remain accepted for source compatibility,
/// but are intentionally ignored: blur strength, direction, fade and scrim are
/// global so every section renders the same header treatment.
class FeatheredGlassHeaderBackground extends StatelessWidget {
  const FeatheredGlassHeaderBackground({
    List<Color>? darkTint,
    this.contentHeight = kToolbarHeight,
    this.topInset,
    bool? strongestAtBottom,
    bool? fadeTailOnly,
    bool? toolbarSegmentOnly,
    super.key,
  });

  final double contentHeight;
  final double? topInset;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final effectiveTopInset = topInset ?? media.padding.top;
    final headerHeight = effectiveTopInset + contentHeight;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return _HeaderHeightReporter(
      height: headerHeight,
      child: SizedBox(
        width: double.infinity,
        height: headerHeight,
        child: ClipRect(
          child: AnimatedBuilder(
            animation: AppSettings.instance,
            builder: (context, _) {
              final backdrop = isDark
                  ? const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: PocketLinkHeaderBlurStyle.darkScrim,
                          stops: PocketLinkHeaderBlurStyle.scrimStops,
                        ),
                      ),
                      child: SizedBox.expand(),
                    )
                  : const SizedBox.expand();
              final settings = AppSettings.instance;
              if (!settings.useLiquidGlass || !settings.progressiveBlurEnabled || settings.blurStrength <= 0) {
                return backdrop;
              }
              return ProgressiveBlur(
                maxSigma: settings.blurStrength,
                endSigma: 0,
                strongestAtBottom: false,
                child: backdrop,
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Reports a header's known geometry after layout, never during build.
class _HeaderHeightReporter extends StatefulWidget {
  const _HeaderHeightReporter({
    required this.height,
    required this.child,
  });

  final double height;
  final Widget child;

  @override
  State<_HeaderHeightReporter> createState() => _HeaderHeightReporterState();
}

class _HeaderHeightReporterState extends State<_HeaderHeightReporter> {
  Route<dynamic>? _reportedRoute;
  double? _reportedHeight;
  bool _reportScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleReport();
  }

  @override
  void didUpdateWidget(covariant _HeaderHeightReporter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.height - widget.height).abs() >= 0.5) {
      _scheduleReport();
    }
  }

  void _scheduleReport() {
    final route = ModalRoute.of(context);
    if (route == null || _reportScheduled ||
        (identical(_reportedRoute, route) &&
            _reportedHeight != null &&
            (_reportedHeight! - widget.height).abs() < 0.5)) {
      return;
    }

    final height = widget.height;
    _reportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reportScheduled = false;
      if (!mounted || !identical(ModalRoute.of(context), route)) return;
      if (identical(_reportedRoute, route) &&
          _reportedHeight != null &&
          (_reportedHeight! - height).abs() < 0.5) {
        return;
      }
      LayoutInsetsScope.reportRenderedHeader(context, route, height);
      _reportedRoute = route;
      _reportedHeight = height;
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Circular frosted action control for edge-to-edge headers.
class GlassCircleButton extends StatelessWidget {
  const GlassCircleButton({
    required this.tooltip,
    required this.onPressed,
    required this.child,
    this.size = 38,
    super.key,
  });

  final String tooltip;
  final VoidCallback? onPressed;
  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final foreground = isDark ? Colors.white : const Color(0xFF0F172A);

    return SizedBox.square(
      dimension: 48,
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPressed,
              customBorder: const CircleBorder(),
              splashColor: foreground.withValues(alpha: 0.08),
              highlightColor: Colors.transparent,
              child: Center(
                child: SizedBox.square(
                  dimension: size,
                  child: LiquidGlassSurface(
                    radius: BorderRadius.circular(size / 2),
                    refractive: true,
                    child: Center(
                      child: IconTheme(
                        data: IconThemeData(color: foreground, size: 18),
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
