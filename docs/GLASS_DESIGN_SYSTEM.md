# PocketLink smoked-glass design system

## Direction

PocketLink uses a restrained, dark smoked-glass visual language. Motion is calm and functional: no elastic bounce, overshoot, wobble, exaggerated scaling, or playful “Mochi-style” transitions. Popovers use a short fade with a small directional slide; sheets and dialogs should use the same measured easing and should not spring beyond their final geometry.

## Shared implementation

- `clients/flutter/lib/core/theme/glass_theme.dart` defines the `GlassTheme` ThemeExtension.
- `clients/flutter/lib/core/widgets/glass_primitives.dart` provides `GlassSurface`, `GlassSheet`, `GlassDialog`, `GlassPill`, and `GlassHeader`.
- `liquid_glass_pill.dart` retains the legacy `LiquidGlassSurface`, `SmokedGlassSurface`, and `LiquidGlassPill` APIs as compatibility facades over `GlassSurface`.
- `feathered_glass_header.dart` and `smoked_glass_popover_menu.dart` consume the shared Appearance blur controls.

## Surface tiers

| Tier | Intended use |
| --- | --- |
| subtle | Secondary cards and low-emphasis containers |
| standard | Common controls, pills, and floating surfaces |
| elevated | Modal sheets and dialogs |
| active | Selected or currently active controls |

The shared theme owns fill, rim, top-edge highlight, radius scale, and blur intensity. Do not paint glass over content imagery, video, image previews, or semantic status surfaces.

## Appearance settings

- Enable Blur Effects: existing `useLiquidGlass` preference.
- Blur Intensity: existing `glassBlurStrength` preference (0–32).
- Corner Radius Scale: new `glassCornerRadiusScale` preference (0.75–1.25; default 1.0).

Thumbnail corner radius remains independent and keeps its existing preference key. Existing settings are preserved; the new scale is stored separately.

## Performance and motion constraints

- Do not mount a BackdropFilter when blur is disabled or intensity is zero.
- Avoid stacked live BackdropFilters. A nested glass surface should set `enableBlur: false` when an ancestor already blurs the same region.
- Keep image/video content outside glass fills and filters.
- Respect platform reduced-motion settings and PocketLink's existing animation enablement.
- Use ease-in-out transitions without scale pop, bounce, elastic curves, or overshoot.
- 60/120 FPS is a profiling target, not a guarantee. Validate on physical Android devices at both refresh rates; Flutter widget tests cannot establish frame pacing.

## Migration phases

1. Centralize theme values, surface tiers, geometry, and primitives.
2. Apply the theme to app-level surfaces, headers, popovers, and navigation.
3. Migrate mini-player, Now Playing, Discover, lyrics, and media controls.
4. Migrate Files, dialogs, action sheets, and feedback surfaces.
5. Migrate Host modules and Settings surfaces.
6. Audit remaining ad-hoc fills, radii, filters, and motion curves; run analysis, tests, and device profiling.

Credits: augztn (developer) and nightx24 (ideas and concept).
