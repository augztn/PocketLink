import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../settings/app_settings.dart';

class SmokedGlassPopoverMenuItem<T> {
  const SmokedGlassPopoverMenuItem({
    required this.value,
    required this.label,
    required this.icon,
    this.destructive = false,
    this.enabled = true,
    this.dividerBefore = false,
    this.trailing,
  });

  final T value;
  final String label;
  final IconData icon;
  final bool destructive;
  final bool enabled;
  final bool dividerBefore;
  final Widget? trailing;
}

/// Consistent left-anchored dropdown used by screen title selectors.
class TitleDropdownPopover<T> extends StatelessWidget {
  const TitleDropdownPopover({
    required this.items,
    required this.onSelected,
    required this.child,
    this.tooltip,
    this.onOpenChanged,
    super.key,
  });

  final List<SmokedGlassPopoverMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final Widget child;
  final String? tooltip;
  final ValueChanged<bool>? onOpenChanged;

  @override
  Widget build(BuildContext context) => SmokedGlassPopoverMenu<T>(
    items: items,
    onSelected: onSelected,
    child: child,
    tooltip: tooltip,
    onOpenChanged: onOpenChanged,
    titleMenu: true,
    itemHeight: 44,
    menuVerticalPadding: 6,
    itemHorizontalPadding: 14,
    trailingWidth: 48,
  );
}

/// Root-navigator popover with a measured anchor and reversible glass bloom.
class SmokedGlassPopoverMenu<T> extends StatelessWidget {
  const SmokedGlassPopoverMenu({
    required this.items,
    required this.onSelected,
    required this.child,
    this.tooltip,
    this.gap = 8,
    this.onOpenChanged,
    this.itemHeight = 44,
    this.menuVerticalPadding = 6,
    this.itemHorizontalPadding = 14,
    this.trailingWidth = 48,
    this.titleMenu = false,
    super.key,
  });

  final List<SmokedGlassPopoverMenuItem<T>> items;
  final ValueChanged<T> onSelected;
  final Widget child;
  final String? tooltip;
  final double gap;
  final ValueChanged<bool>? onOpenChanged;
  final double itemHeight;
  final double menuVerticalPadding;
  final double itemHorizontalPadding;
  final double trailingWidth;
  final bool titleMenu;

  Future<void> _open(BuildContext context) async {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;

    final anchor = renderObject.localToGlobal(Offset.zero) & renderObject.size;
    // Some transient/overlay hosts can build this trigger outside a
    // Navigator. Treat that as an unavailable menu instead of throwing from
    // Navigator.of's non-null assertion.
    final navigator = Navigator.maybeOf(context, rootNavigator: true);
    if (navigator == null || !navigator.mounted) return;

    onOpenChanged?.call(true);
    T? result;
    try {
      result = await navigator.push<T>(
        _SmokedGlassPopoverRoute<T>(
          anchor: anchor,
          gap: gap,
          items: items,
          itemHeight: itemHeight,
          menuVerticalPadding: menuVerticalPadding,
          itemHorizontalPadding: itemHorizontalPadding,
          trailingWidth: trailingWidth,
          titleMenu: titleMenu,
        ),
      );
    } finally {
      onOpenChanged?.call(false);
    }
    if (result != null) onSelected(result);
  }

  @override
  Widget build(BuildContext context) {
    return Builder(
      builder: (anchorContext) {
        final trigger = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _open(anchorContext),
          child: child,
        );
        return tooltip == null
            ? trigger
            : Tooltip(message: tooltip!, child: trigger);
      },
    );
  }
}

class _SmokedGlassPopoverRoute<T> extends PopupRoute<T> {
  _SmokedGlassPopoverRoute({
    required this.anchor,
    required this.gap,
    required this.items,
    required this.itemHeight,
    required this.menuVerticalPadding,
    required this.itemHorizontalPadding,
    required this.trailingWidth,
    required this.titleMenu,
  });

  final Rect anchor;
  final double gap;
  final List<SmokedGlassPopoverMenuItem<T>> items;
  final double itemHeight;
  final double menuVerticalPadding;
  final double itemHorizontalPadding;
  final double trailingWidth;
  final bool titleMenu;

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'Dismiss menu';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 170);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final media = MediaQuery.of(context);
    final menuMaxWidth = mathMin(232, media.size.width - 32);
    final right = titleMenu
        ? 16.0
        : (media.size.width - anchor.right).clamp(16.0, media.size.width - menuMaxWidth - 16).toDouble();
    final menuWidth = menuMaxWidth;
    final minTop = media.padding.top + 8;
    final maxTop = mathMax(
      minTop,
      media.size.height - media.padding.bottom - 54,
    );
    final maxMenuHeight = mathMin(
      media.size.height * 0.55,
      media.size.height - minTop - media.padding.bottom - 8,
    );
    final desiredMenuHeight = items.length * itemHeight +
        items.where((item) => item.dividerBefore).length * 9 +
        menuVerticalPadding * 2;
    final availableAbove = anchor.top - gap - minTop;
    // Player action menus open upward from the lower metadata row. Title
    // selectors intentionally remain below their anchor.
    final openAbove = !titleMenu && availableAbove >= 120;
    final menuHeight = mathMin(desiredMenuHeight, maxMenuHeight);
    final top = (openAbove
            ? anchor.top - gap - mathMin(menuHeight, availableAbove)
            : anchor.bottom + (titleMenu ? 6 : gap))
        .clamp(minTop, maxTop)
        .toDouble();
    final constrainedMenuHeight = openAbove
        ? mathMin(maxMenuHeight, availableAbove)
        : mathMin(maxMenuHeight, media.size.height - top - media.padding.bottom - 8);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    final foreground = isDark ? Colors.white : const Color(0xFF172033);
    final iconColor = isDark ? const Color(0xFFD0D5DD) : const Color(0xFF475569);

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned(
            top: top,
            left: titleMenu ? 16 : null,
            right: titleMenu ? null : right,
            child: FadeTransition(
              opacity: curved,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: Offset(0, openAbove ? 0.04 : -0.04),
                  end: Offset.zero,
                ).animate(curved),
                child: ScaleTransition(
                  alignment: titleMenu
                      ? Alignment.topLeft
                      : openAbove
                          ? Alignment.bottomRight
                          : Alignment.topRight,
                  scale: Tween<double>(begin: 0.84, end: 1).animate(curved),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: menuWidth,
                      maxWidth: menuWidth,
                      maxHeight: constrainedMenuHeight,
                    ),
                    child: ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: _OptionalGlassBackdropFilter(
                  child: Stack(
                    children: [
                      DecoratedBox(
                        decoration: BoxDecoration(
                          color: isDark
                              ? const Color(0xFF141518).withValues(alpha: 0.68)
                              : Colors.white.withValues(alpha: 0.82),
                          borderRadius: BorderRadius.circular(22),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black26,
                              blurRadius: 24,
                              offset: Offset(0, 10),
                            ),
                          ],
                        ),
                        child: Material(
                          color: Colors.transparent,
                          child: SingleChildScrollView(
                            primary: false,
                            physics: const BouncingScrollPhysics(),
                            padding: EdgeInsets.symmetric(vertical: menuVerticalPadding),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final item in items) ...[
                                  if (item.dividerBefore)
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 4,
                                      ),
                                      child: Divider(
                                        height: 1,
                                        color: foreground.withValues(alpha: 0.08),
                                      ),
                                    ),
                                  SizedBox(
                                    height: itemHeight,
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: item.enabled
                                            ? () => Navigator.of(context).pop<T>(item.value)
                                            : null,
                                        borderRadius: BorderRadius.circular(12),
                                        child: Padding(
                                          padding: EdgeInsets.symmetric(
                                            horizontal: itemHorizontalPadding,
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                item.icon,
                                                size: 18,
                                                color: item.enabled
                                                    ? item.destructive
                                                        ? const Color(0xFFEF4444)
                                                        : iconColor
                                                    : iconColor.withValues(alpha: 0.38),
                                              ),
                                              const SizedBox(width: 12),
                                              Expanded(
                                                child: Text(
                                                  item.label,
                                                  maxLines: 1,
                                                  softWrap: false,
                                                  overflow: TextOverflow.fade,
                                                  style: Theme.of(context)
                                                      .textTheme.bodyMedium
                                                      ?.copyWith(
                                                        fontSize: 14.5,
                                                        fontWeight: FontWeight.w500,
                                                        color: item.enabled
                                                            ? item.destructive
                                                                ? const Color(0xFFEF4444)
                                                                : foreground
                                                            : foreground.withValues(alpha: 0.38),
                                                      ),
                                                ),
                                              ),
                                              if (item.trailing != null || titleMenu) ...[
                                                const SizedBox(width: 12),
                                                SizedBox(
                                                  width: trailingWidth,
                                                  child: Align(
                                                    alignment: Alignment.centerRight,
                                                    child: item.trailing,
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(painter: _PopoverRimPainter()),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        left: 1,
                        right: 1,
                        child: IgnorePointer(
                          child: Container(
                            height: 1,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.white.withValues(alpha: 0.01),
                                  Colors.white.withValues(alpha: 0.035),
                                  Colors.white.withValues(alpha: 0.01),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

double mathMin(double a, double b) => a < b ? a : b;
double mathMax(double a, double b) => a > b ? a : b;


class _OptionalGlassBackdropFilter extends StatelessWidget {
  const _OptionalGlassBackdropFilter({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: AppSettings.instance,
      builder: (context, _) {
        if (!AppSettings.instance.useLiquidGlass) return child;
        return BackdropFilter(
          filter: ui.ImageFilter.blur(
            sigmaX: 20,
            sigmaY: 20,
            tileMode: ui.TileMode.clamp,
          ),
          child: child,
        );
      },
    );
  }
}

class _PopoverRimPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect.deflate(0.45),
      const Radius.circular(22),
    );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.85
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0x23FFFFFF),
          Color(0x12FFFFFF),
          Color(0x0AFFFFFF),
        ],
        stops: [0, 0.55, 1],
      ).createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
