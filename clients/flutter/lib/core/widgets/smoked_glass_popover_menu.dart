import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'glass_primitives.dart';
import '../navigation/pocketlink_navigation.dart';
import '../theme/glass_theme.dart';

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
    final route = _SmokedGlassPopoverRoute<T>(
      anchor: anchor,
      gap: gap,
      items: items,
      itemHeight: itemHeight,
      menuVerticalPadding: menuVerticalPadding,
      itemHorizontalPadding: itemHorizontalPadding,
      trailingWidth: trailingWidth,
      titleMenu: titleMenu,
    );
    final navigator =
        Navigator.maybeOf(context, rootNavigator: true) ??
        PocketLinkNavigation.navigatorKey.currentState;
    final overlay = navigator == null ? Overlay.maybeOf(context) : null;
    if (navigator == null && overlay == null) return;

    onOpenChanged?.call(true);
    T? result;
    try {
      if (navigator != null && navigator.mounted) {
        result = await navigator.push<T>(route);
      } else {
        // GlobalMediaOverlay is painted above the app Navigator. Insert this
        // popup into its enclosing persistent Overlay so it paints above the
        // expanded player instead of underneath that sibling layer.
        if (overlay == null || !overlay.mounted) return;
        final completer = Completer<T?>();
        late final OverlayEntry entry;
        void finish(T? value) {
          if (!completer.isCompleted) completer.complete(value);
        }

        route.onSelected = finish;
        entry = OverlayEntry(
          builder: (overlayContext) => Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => finish(null),
                  child: const SizedBox.expand(),
                ),
              ),
              Builder(
                builder: (pageContext) => route.buildPage(
                  pageContext,
                  kAlwaysCompleteAnimation,
                  kAlwaysDismissedAnimation,
                ),
              ),
            ],
          ),
        );
        overlay.insert(entry);
        try {
          result = await completer.future;
        } finally {
          entry.remove();
          entry.dispose();
        }
      }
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
        if (tooltip == null) return trigger;
        // App-level overlays can live outside the Navigator's Overlay lookup
        // boundary. Keep the trigger accessible there without building a
        // Tooltip that cannot resolve an Overlay ancestor.
        return Overlay.maybeOf(anchorContext) == null
            ? Semantics(label: tooltip, button: true, child: trigger)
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
    this.onSelected,
  });

  ValueChanged<T?>? onSelected;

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
  Duration get transitionDuration => const Duration(milliseconds: 240);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 190);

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
      curve: Curves.easeInOutCubic,
      reverseCurve: Curves.easeInOutCubic,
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
                  begin: Offset(0, openAbove ? 0.018 : -0.018),
                  end: Offset.zero,
                ).animate(curved),
                child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: menuWidth,
                      maxWidth: menuWidth,
                      maxHeight: constrainedMenuHeight,
                    ),
                    child: Builder(
                      builder: (surfaceContext) {
                        final radius = 22 *
                            GlassTheme.of(surfaceContext).cornerRadiusScale;
                        return DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(radius),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black26,
                                blurRadius: 24,
                                offset: Offset(0, 10),
                              ),
                            ],
                          ),
                          child: _OptionalGlassBackdropFilter(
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
                                            ? () {
                                                final select = onSelected;
                                                if (select != null) {
                                                  select(item.value);
                                                } else {
                                                  Navigator.of(context).pop<T>(item.value);
                                                }
                                              }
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
                        );
                      },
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
  Widget build(BuildContext context) => GlassSurface(
    tier: GlassTier.elevated,
    radius: BorderRadius.circular(22),
    child: child,
  );
}


