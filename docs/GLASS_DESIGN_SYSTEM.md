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
- Blur Intensity: unified `settings_shared_blur_strength` preference (0–50, default 25); legacy header and glass strength keys are synchronized for compatibility.
- Corner Radius Scale: new `glassCornerRadiusScale` preference (0.75–1.25; default 1.0).

Thumbnail corner radius remains independent and keeps its existing preference key. Existing settings are preserved; the new scale is stored separately.

## Mochy-inspired presentation controls

- Imported playlist presentation is selectable as List, Grid, Flow, or Minimal. The selected layout changes the actual imported playlist manager, not only its preview. Playlist records remain server-backed and the layout preference remains local to the app. No new Home or main Discover presentation variants are introduced by this work.
- Now Playing retains its existing independent PocketLink, Poster, and Lyrics styles. Style changes are applied live while the player is open; Lyrics style opens the existing synced-lyrics presentation, while PocketLink and Poster select their respective player layouts.
- Home and the main Discover feed retain their existing layouts; no Home or Discover presentation-style selector is added. These playlist and Now Playing choices do not alter the shared glass material, global blur enablement, progressive header blur, or blur intensity.

## Blur controls and rendering profiles

- Enable Blur Effects controls the existing global glass/header blur preference.
- Element Blur is a separate gate for shared glass surfaces; turning it off preserves their translucent fills and rim treatment without mounting their BackdropFilters.
- Progressive Blur remains the independent feathered-header effect.
- Blur Intensity controls the shared glass/header blur strength (0–50, default 25). The preview uses the same range. The current Flutter renderer passes this value as the blur sigma; this is a strength control, not a downsampled-resolution selector.
- Blur Quality is implemented as a coverage profile, not a downsampled pixel-quality control: Low skips BackdropFilter on subtle-tier surfaces; High allows blur on all eligible tiers. Flutter's current BackdropFilter path does not expose BitChord's custom downsampled backdrop capture resolution, so the UI does not claim to change render resolution.
- Lyrics inactive-line blur remains a separate lyrics-specific effect and is labelled accordingly.

## Performance and motion constraints

- Do not mount a BackdropFilter when blur is disabled or intensity is zero.
- Avoid stacked live BackdropFilters. A nested glass surface should set `enableBlur: false` when an ancestor already blurs the same region.
- Keep image/video content outside glass fills and filters.
- Respect platform reduced-motion settings and PocketLink's existing animation enablement.
- The global Now Playing container morphs from the measured Mini-Player pill or the dock's +1 button. When opened from the Mini-Player, the cover artwork independently interpolates from its measured thumbnail bounds and 12dp thumbnail radius to the edge-to-edge hero artwork; dock-origin opens use the morph card as the artwork origin. Keep the shared artwork rect in overlay coordinates and do not reintroduce whole-screen opacity during the transition.
- Use ease-in-out transitions without scale pop, bounce, elastic curves, or overshoot.
- 60/120 FPS is a profiling target, not a guarantee. Validate on physical Android devices at both refresh rates; Flutter widget tests cannot establish frame pacing.

## Rendering audit

The shared `shouldUseGlassBlur` policy in `glass_primitives.dart` is used by `GlassSurface` and the smoked-glass popover. Both paths honor the global blur preference, Element Blur, quality profile, theme blur enablement, positive intensity, and (where applicable) transition state. The popover retains its specialized clipping and rim treatment but no longer bypasses the shared gates. `GlassPill` explicitly disables backdrop blur. Keep nested sheets and controls blur-disabled when they sit over an already blurred surface.

Other filters found in the source scan are feature-specific rather than additional shared-glass implementations: inactive lyric-line blur and the settings preview's illustrative blur layers. Now Playing's default ambient artwork no longer uses a live full-screen image blur; it uses the cached artwork-derived mesh described below. The mini-player preview mounts its inner glass BackdropFilter only when preview glass strength is positive; disabled/zero strength uses the opaque fallback. Both preview layers accept the shared 0–50 control range. Preserve their separate behavior; do not fold them into the global glass controls without a distinct design decision.

The current Flutter glass path does not implement a shared/downsampled backdrop capture equivalent to BitChord's Compose pipeline. Do not claim that Low/High changes pixel resolution or that the current implementation shares one captured backdrop across surfaces. Any future grouping/downsampling change must first be checked against the repository's pinned Flutter SDK and validated for overlapping surfaces, clipping, scrolling, and platform fallback.

A source audit is not a performance measurement. Physical Android profiling is still required with blur enabled/disabled, Low/High profiles, dense scrolling, Now Playing, and sheets over glass surfaces. Record frame timing and memory on representative 60 Hz and 120 Hz devices before making performance claims.

## Now Playing artwork palette continuity

- Ambient palette extraction ranks hue families by sampled pixel coverage, with saturation as a secondary weight. It must not choose a tiny, highly saturated accent as the full-screen backdrop colour.
- The softened ambient mesh must preserve the artwork's overall colour balance; isolated vivid accents must not dominate the screen-wide field. Keep a regression test for both palette extraction and mesh output.
- Preserve genuine dominant colours, including green artwork; do not apply blanket hue exclusions.
- During track changes, retain the outgoing palette and mesh until valid incoming artwork-derived data is ready. A missing cover must not publish a null palette to the global morph surface.
- Palette extraction and mesh decoding are asynchronous and must remain guarded by the active artwork request generation so stale work cannot overwrite the current track.

## Migration status

- Foundation: implemented (`GlassTheme`, four tiers, shared primitives, compatibility facades, focused widget tests).
- App theme: implemented for card, dialog, bottom-sheet, and snackbar geometry; global blur/radius settings are wired live.
- Shared controls: migrated Now Playing frosted controls, lyrics translation/provider surfaces, popovers, and shared headers.
- Navigation motion: removed scale-pop from the dock and music shortcut menu; mini-player transport icons now fade without scaling. Page transitions and popovers use restrained fade/slide motion.
- Files: migrated sort sheet, name/delete/details dialogs, and the Documents empty-state surface.
- Media browsing: migrated the filter sheet; removed live blur from the video play affordance over artwork, retaining a restrained translucent control fill.
- Settings: migrated customisation islands and settings group surfaces. Added persisted List/Grid/Flow/Minimal imported-playlist presentation modes; existing Now Playing styles remain independent. Home and main Discover layouts remain unchanged.
- Host: migrated readiness, quick-actions, and AI model storage overview surfaces. Existing Material `Card` surfaces inherit shared app card geometry; custom telemetry/scan cards retain their caller-supplied status decoration to avoid changing semantic state colours.
- Discover: lyrics and track-action sheets use `GlassSheet`. Image-forward artwork, feed cards, hero covers, and Speed Dial artwork remain intentionally unfiltered; content imagery must not receive glass overlays.


## BitChord DEFAULT-inspired Now Playing backdrop

- now_playing_artwork_mesh.dart prepares a spatially sampled ambient continuation from the active artwork for the default Now Playing style; it does not import BitChord code or dependencies.
- Artwork is decoded to a bounded 160px source and retained as a fully populated 32×32 spatial colour field (rather than collapsed to a 6×6 average grid). Each source pixel is mapped proportionally into one of the 32 rows and columns; the field is vertically oriented so its first row represents the cover's lower edge, then deterministically mirrored/shifted below that seam. A regression test verifies that every output texture row retains artwork colour.
- The field is bilinearly resampled to a 64×64 RGBA texture and softened with eight small separable box-blur passes. This preserves broad local colour pockets and luminance differences—such as crimson beside gold—while producing a luminous blurred continuation instead of a flat muddy average. Deep shadows retain their sampled hue; a fixed warm-brown shadow lift is intentionally not applied.
- The expanded player stretches the first texture row to the square cover's lower edge and draws the full spatial texture below it. The artwork is masked with a screen-width-aware fade through its lower third, so the cover dissolves into the mesh without a horizontal cutoff.
- The prepared pixel texture is cached by track identity (24 entries); the live player paints a cached 64×64 image rather than running a full-screen blur every frame. The same cached artwork mesh remains active during the morph and settled states. Temporary ui.Image instances are disposed after replacement or screen teardown.
- The default artwork mesh uses a restrained vertical scrim for text contrast. It is separate from GlassSurface; do not wrap the artwork mesh in another BackdropFilter.
- The shared mini-player-to-full-player morph remains the sole owner of transition artwork. The mesh is shown by the expanded player only after the morph has settled.

This is a Flutter adaptation of BitChord's DEFAULT visual technique, not a claim of pixel-identical output. Validate seam placement, colour continuity, memory use, and frame pacing on physical Android devices.

## Appearance blur preview

The Blur & Glass preview uses high-contrast geometric shapes behind its sample player
surface so changes to progressive blur and glass-surface blur are perceptible while
adjusting the controls. The preview applies the selected sigma values directly within
the shared 0–50 settings range and varies its rim highlight with glass strength.
It is a visual preview, not a benchmark of device rendering performance or a
downsampled backdrop-quality implementation.

Progressive/header blur and shared glass-surface blur now share one persisted strength
control while retaining independent enablement switches. The preview still shows
the two rendering paths independently; this does not imply a single backdrop capture
or a shared GPU blur pass.

## Remaining verification and migration

1. Audit remaining custom `Container` decorations and feature-specific sheets across Discover, Files, and Host; migrate only non-imagery surfaces and preserve semantic status colours.
2. Audit remaining feature-specific motion and confirm no elastic, bounce, overshoot, or scale-pop transitions remain in app navigation and overlays.
3. Run `flutter analyze` and the complete Flutter test suite through CI.
4. Profile Android physical devices at 60 Hz and 120 Hz; do not infer frame pacing from widget tests.

Credits: augztn (developer) and nightx24 (ideas and concept).


## Now Playing shared morph layering

During the global mini-player-to-Now-Playing transition, the global morph overlay
owns the opaque moving artwork and ambient card surface. The embedded
`NowPlayingScreen` must not repaint a second ambient artwork layer over that
shared surface while the morph progress is below 0.999. Its own ambient mesh and
cover remain hidden until the settled handoff; the mesh then appears with the
screen artwork. Its own artwork may crossfade in near the end of the transition
when the shared artwork is ready.

The expanded player's foreground metadata and controls use the morph progress
interval from 0.36 to 0.90; the artwork/background subtree is not wrapped in that
foreground opacity. The player's independent style-change entrance animation is
also bypassed while the container morph is active, preventing a second fade/scale
from compositing the artwork against the underlying route. This keeps Discover content from bleeding through the cover
during the transition while retaining the existing single animation controller,
measured source rectangle, corner interpolation, and mini-player handoff.


## Element Blur preference

The Appearance `Element Blur` switch is the shared enable/disable gate for eligible
glass elements and inactive lyric-line blur. Turning it off bypasses inactive lyric
`ImageFiltered.blur` without deleting the saved lyric blur strength; turning it back
on restores the configured lyric strength. This preserves the user's previous lyric
blur preference while making the general control effective.

The Blur quality selector is presented as a Low/High segmented control. These modes
continue to represent blur-surface coverage profiles, not downsampled backdrop
resolution or a guaranteed GPU performance tier.


Appearance presents blur quality as a Low/High segmented selector. The duplicate
standalone Lyrics element-blur card has been removed; inactive lyric blur is now
governed by the shared Element Blur switch while its configured strength remains
stored independently for restoration when the switch is re-enabled.


## Unified blur strength and legacy preference migration

Appearance exposes one Blur strength slider for both progressive headers and shared
glass surfaces. Both rendering paths now consume the same persisted sigma value
(0–50). The former header and glass preference keys remain synchronized for
backward compatibility, while `settings_shared_blur_strength` is the canonical
value.

On first load after this change, existing header and glass values are validated,
averaged, and migrated to the shared value; this avoids silently privileging one
of two previously independent controls. The initial defaults therefore migrate
from 24 and 20 to 22. Subsequent changes write the canonical value and both legacy
keys. Reset restores the new-install shared default of 25. Existing legacy values of 24 and 20 migrate to 22; that migration value is preserved for those existing installations.

This unifies blur amount, not blur coverage: Enable Blur Effects and Progressive
Blur still independently determine which rendering paths are active. Low/High
remains a coverage profile and is not a downsampled GPU-quality setting.


## Imported playlist presentation styles

Discover's imported playlist manager retains the existing List and Grid layouts and
adds two optional presentations:

- **Flow** uses a prominent collection header followed by rounded shared GlassSurface
  playlist rows. It keeps play and remove actions available on every playlist.
- **Minimal** uses a compact numbered list with dividers, reducing card chrome while
  retaining the same playlist metadata and actions.

The selected style is stored in `settings_playlist_layout_style`. Existing List/Grid
values are unchanged and remain selectable; unsupported or missing values continue
to fall back to List. These styles affect only the imported playlist manager, not
Home or the main Discover feed. Flow uses the centralized glass primitives and
therefore respects global blur, Element Blur, blur strength, and glass corner-radius
settings. Minimal intentionally avoids per-row backdrop filters for a lighter layout.

## Now Playing morph pacing and artwork width

The global morph remains a single-controller, measured-geometry transition. When opening from
the Mini-Player, the shared cover begins at the measured 42dp thumbnail bounds. Its horizontal
edges expand toward the current morph-card bounds over the same 0.28 progress interval in which
the reparented Mini-Player surface fades out; its vertical trajectory continues toward the
measured full-width hero target. This avoids a narrow left-side cover and exposed ambient strip
while preserving the real thumbnail origin. Dock-origin transitions continue to interpolate
directly from the morph card.

Programmatic opening renders the newly revealed overlay once at progress zero before starting
the controller. This preserves the first visible pill frame instead of advancing the animation
before the Offstage state has been presented. Open and close use a 340ms ease-out trajectory
(full-distance; partial transitions scale duration with remaining distance) so the final close
decelerates into the measured source bounds. Drag-driven progress remains linear and finger-led.

The artwork remains clipped by the opaque morph card; the separate outer scrim and reparented
Mini-Player handoff are unchanged. Flutter CI validates code and tests, but physical-device
frame pacing and repeated open/close behavior still require Android profiling.


## Now Playing track-change palette continuity

When an incoming track has no resolvable cover, the artwork loader may clear the
cover image but must not publish a null palette. Null palette publication resets
the global morph shell to its generic fallback and breaks continuity even though
the outgoing artwork-derived palette was intentionally retained. Keep the last
valid palette until another valid artwork palette is extracted and published.


The expanded artwork carousel uses the same transition palette policy as the ambient
background: retain the currently displayed artwork palette until the incoming track
has a cached artwork-derived palette. Do not use the title/path metadata-hash fallback
for an uncached carousel slot during Next, Previous, or swipe transitions; its hue can
produce a high-saturation emerald flash across the large artwork surface. The shared
palette policy is covered by a focused unit test. Device playback validation remains
necessary to confirm the full-screen result and frame timing.

## Now Playing shared-artwork handoff refinement

The global morph uses the measured expanded artwork rectangle as its destination rather than
reconstructing a full-width rectangle from only its height. This preserves the destination's
actual inset and crop geometry. The Mini-Player origin remains its measured 42dp thumbnail;
when launched from the dock's +1 button, the artwork starts from a centered 28dp square within
the measured dock button. Both paths use one interpolated shared-artwork rectangle and
interpolate the corner radius to square at the expanded destination.

During the handoff, the reparented Mini-Player keeps its thumbnail layout space but hides its
own artwork image. The global shared-artwork layer is the only visible cover, preventing two
independently painted copies from competing at the same location. Mini-player content fades out
before expanded metadata and controls begin fading in (0.48–0.94 progress), reducing the
mid-transition overlap. The existing global controller, first-frame mount wait, measured pill
geometry, and centralized glass policy remain unchanged.

CI can validate source, analysis, and widget behavior; visual crop continuity, glass appearance,
header occlusion, and frame pacing still require a physical-device recording.

Credits: augztn (developer) and nightx24 (ideas and concept).


## Default smoked-glass presentation

Liquid Glass is enabled by default on fresh installs so the mini-player, navigation dock,
and other eligible floating surfaces render their configured backdrop blur without requiring
a user to discover and enable the Appearance switch first. An explicitly stored off preference
is preserved across upgrades and reloads. Reset Appearance restores the out-of-box glass-on
state. The shared blur strength remains 25 (sigma) by default and Element Blur remains enabled.

The Mini-Player and navigation capsules use a 0.68 dark fill alpha with the shared blurred
backdrop and subtle rim. The selected navigation-tab lens uses a 0.10 white overlay in dark
mode. These values are a starting material profile, not a claim of pixel-identical Mochy
rendering; tune them against a physical-device recording in both light and dark themes.


## Expanded Now Playing ambient canvas

The default Artwork player uses one continuous, full-screen artwork-tinted ambient
canvas. Album artwork is rendered edge-to-edge at its natural square aspect ratio,
anchored to the top edge behind the status bar, then feathered through its lower third
into the cached artwork-derived mesh. The mesh continues to the bottom edge; there is
no opaque lower control card, border, or separate dark sheet.

The timeline, transport, volume and utility controls float directly over this canvas.
They do not mount a BackdropFilter or opaque fill. The single More action retains the
centralized frosted-glass treatment. The source caption remains subtle, Android status
bar icons remain white, and the output caption uses a human-readable device name
(for example, “This phone” or a named USB/Bluetooth output) rather than the audio
driver's internal “auto” label. Poster remains a separate player style.


## Now Playing ambient luminance and utility refinement

The cached artwork mesh retains the sampled shadow hue rather than lifting deep
shadows toward a fixed warm neutral. Its higher spatial resolution and stronger
softening preserve local highlights and shadow pockets while the mesh's restrained
vertical scrim maintains legibility behind the timeline, transport, volume control,
utility dock, and output caption. When artwork is unavailable, the fallback palette uses warm bronze/taupe
tones rather than near-black fills.

The cover dissolve now begins earlier and feathers farther through the artwork's
lower edge. Scrubber and volume inactive tracks use lower-opacity white so the mesh
remains visible through the unfilled portions.

The utility dock uses an inset quote mark within the Lyrics speech bubble, a
route-aware output glyph (USB, Bluetooth, wired headphones, or built-in speaker),
and a three-line bulleted Queue glyph. The built-in output fallback uses a custom
concentric-wave mark rather than the boxy surround-speaker glyph. Artist metadata strips trailing catalogue view-count suffixes,
including abbreviated counts without a literal "views" label. Focused metadata tests
cover both abbreviated and explicit view-count forms.

These are colour and icon refinements to the existing player; they do not add a
blur filter, alter playback routing, or change the shared mini-player morph.

Credits: augztn (developer) and nightx24 (ideas and concept).


## Shared Now Playing morph palette and artwork handoff

The global mini-player morph and settled Now Playing screen consume the same artwork-sampled palette. `NowPlayingScreen` publishes its extracted palette to `GlobalMediaOverlay`; both surfaces use `NowPlayingArtworkPalette.ambientColors` for an identical palette transform. The warm taupe fallback is used until sampling completes and when artwork is unavailable, rather than generating a separate metadata-hash accent that can become emerald.

The morph shell owns the only moving artwork layer for intermediate frames. The in-screen artwork stays hidden until the final settled frame, when the moving image is removed and the measured full-width screen artwork is shown. This atomic handoff prevents offset double-exposure on open and close. The clip continues to interpolate from the measured mini-player thumbnail bounds to the full-width artwork target.

Credits: augztn (development) and nightx24 (concept and ideas).


## Now Playing morph geometry and artwork crop correction

The expanded player subtree remains at its final viewport scale throughout the shared
container morph. Do not add a second scale animation to the full-screen player while
the outer sheet and shared artwork are already interpolating; the target rectangle is
measured directly in overlay coordinates.

The default Artwork player's shared-artwork target key is attached to the actual
square cover bounds, centered horizontally when the available viewport is wider than
the cover. It must not measure the full-width hero slot as if that slot were the image.
The moving shared artwork and the settled cover also use the same fallback alignment
(Alignment(0, -0.42)) so a missing/late decoded byte buffer does not change the crop
at the handoff. Preserve identical BoxFit, cache sizing, and source bytes across both
render paths.

This correction removes an unnecessary full-screen scale compensation and aligns the
measured destination with the actual cover. It does not replace the global overlay,
shared animation controller, artwork handoff, navigation, or player lifecycle.
Physical-device recordings are still required to verify crop continuity, header
occlusion, glass appearance, and frame pacing.

Credits: augztn (developer) and nightx24 (ideas and concept).


## Progressive Now Playing artwork and ambient loading

Now Playing publishes decoded cover bytes to the shared morph as soon as the thumbnail
or folder cover is available. Discover's playback prewarm, the ambient loader, the
Artwork player's visible cover, and the morph layer all request the same 640px thumbnail
URL, so these consumers share one cache entry instead of depending on separate
size-variant downloads. Palette extraction
and ambient-mesh generation then run independently. Each result is published as soon
as its own processing completes: a slow palette extraction must not block the softened
mesh from replacing the fallback gradient. Replacing or clearing a decoded mesh image
defers disposal until after the current frame, so the painter cannot retain a disposed
image during the handoff. A mesh decode failure must not clear or hide an
already-published cover.

Keep the artwork, palette, and mesh updates guarded by the current track request so a
late result from the previous queue item cannot overwrite the active track. This
progressive handoff avoids holding the player on its fallback gradient while waiting
for unrelated artwork processing, without introducing another player surface or blur
layer.

During track changes, keep the outgoing artwork palette and decoded mesh visible
until the incoming artwork has produced its replacement data. Adjacent-track swipe
previews use a cached sampled palette when available; otherwise they reuse the current
ambient palette. Do not use the saturated title/path hash fallback for transition
previews, because it can produce a conspicuous green or other unrelated colour flash.
Tracks with no artwork may still use the established neutral fallback.

Physical-device recordings must still verify that the lower ambient canvas remains
artwork-derived during both the opening morph and settled playback.

Credits: augztn (developer) and nightx24 (ideas and concept).


## Continuous artwork ownership during Now Playing morph

The global morph overlay retains the last published decoded artwork and sampled
palette across track identity changes. Do not clear the shared artwork notifiers
from the global player listener: the outgoing image remains the visible morph
content until NowPlayingScreen publishes decoded bytes for the incoming track.
If the incoming track has no artwork, its completed artwork-resolution path may
publish the null/fallback state after that has been established.

The reparented Mini-Player content fades out across the first 0.48 of morph
progress, overlapping the expanded screen's foreground entrance. Its thumbnail
image remains hidden because the single measured moving-artwork layer owns the
cover throughout intermediate frames. The global morph clip and one 340ms
controller remain the only transition surfaces. Physical-device recordings are
still required to verify frame-perfect open/close handoff and absence of a
one-frame gap.


## Unified mini-player content during the Now Playing morph

The mini-player is reparented into the global morph clip while Now Playing expands.
During that interval, render only its title and transport controls: disable the
mini-player's own SmokedGlassSurface and omit its thumbnail widget and its layout
slot. The shared morph card remains the only visible surface and the moving artwork
layer remains the sole owner of the cover image. Fade the mini-player content out
with the existing morph-progress opacity; do not add a second card, blur layer, or
independent animation controller.

The docked mini-player keeps its normal smoked-glass surface and 42dp artwork.
The surface and artwork switches are transition-only options passed by
GlobalMediaOverlay; their defaults preserve ordinary mini-player rendering.

Credits: augztn (developer) and nightx24 (ideas and concept).

## Symmetric Now Playing close geometry

The Mini-Player pill and its 42dp artwork thumbnail bounds are captured before the
opening morph and retained for the entire transition lifecycle. Do not remeasure
the thumbnail after opening or when a close drag begins: the reparented morph
Mini-Player intentionally omits its thumbnail widget, so a new measurement can
return null and incorrectly substitute a centered artwork origin. Closing must
reverse the same measured artwork interpolation used by opening, preserving the
left-aligned thumbnail destination without a final-frame lateral snap.

This geometry rule applies to both button-driven close and drag-to-dismiss. It
does not add another animation controller or alter the existing morph duration,
curve, artwork ownership, or full-screen target measurement. Physical-device
recordings remain necessary to verify the visual trajectory.

## Morph geometry measurement lifecycle

The Now Playing morph measures the expanded artwork target after the overlay mounts and when its layout dependencies or source geometry change. It must not schedule a new render-tree measurement on every animation tick: the expanded artwork target remains fixed while the card interpolates, so per-frame measurement adds work without changing the destination.

A mini-player-origin transition requires valid measured bounds for both the mini-player pill and its artwork thumbnail. If either is unavailable, the launch must use the visible dock-button origin rather than combining pill geometry with a guessed, centered thumbnail. Keep the captured source geometry unchanged through opening, dragging, and closing.

The artwork geometry test in `clients/flutter/test/core/navigation/pocketlink_navigation_test.dart` verifies that the thumbnail bounds resolve in the media-overlay coordinate space.

## Panel dismissal gestures

The Now Playing Queue and Audio Output glass panels support swipe-down dismissal from their grabber area. A downward drag of at least 56 logical pixels, or a downward release velocity of at least 650 logical pixels per second, closes the active panel. Scrolling the panel contents remains available and is not used as the dismissal gesture.

## Shared popover material

App-bar, file, media, and title-selector popovers now render their material through
`GlassSurface` at the elevated tier. Their fill, rim, top highlight, corner scale,
blur strength, and blur enablement therefore come from the same `GlassTheme` and
Appearance preferences as sheets, dialogs, and other shared glass surfaces.
Popover-specific geometry, shadows, menu item spacing, and trigger-relative
placement remain component behavior; they do not define a separate glass material.

## Appearance settings contract

Live shared surfaces must read the existing Appearance preferences through
`GlassTheme` and `GlassSurface`; feature widgets must not introduce their own
blur constants or bypass these gates.

| Existing preference | Shared-surface effect |
| --- | --- |
| `useLiquidGlass` | Enables or disables the glass material and its blur. |
| `glassElementBlurEnabled` | Enables or disables backdrop blur on eligible glass elements. |
| `glassBlurQuality` | Applies the quality-tier gate to subtle surfaces. |
| `glassBlurStrength` | Supplies the shared backdrop blur sigma. |
| `glassCornerRadiusScale` | Scales shared surface radii, including explicitly supplied component radii. |
| `progressiveBlurEnabled` and `blurStrength` | Control the shared progressive edge/header blur, separately from surface blur. |

Surface fill, rim, and top highlight remain centralized design tokens in
`GlassTheme`; individual surfaces may select a tier or an explicit opacity
when their content requires a different visual weight. Do not add duplicate
Appearance controls for these values as part of a component migration.

Content effects are not glass surfaces. For example, inactive-lyrics defocus,
artwork ambient blur, and transition blur remain feature-specific image effects;
they should not be replaced with a backdrop blur or coupled to glass opacity.

