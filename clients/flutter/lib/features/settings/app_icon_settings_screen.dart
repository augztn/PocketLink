import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/widgets/pocketlink_app_bar.dart';

class AppIconSettingsScreen extends StatefulWidget {
  const AppIconSettingsScreen({super.key});

  @override
  State<AppIconSettingsScreen> createState() => _AppIconSettingsScreenState();
}

class _AppIconSettingsScreenState extends State<AppIconSettingsScreen> {
  static const _channel = MethodChannel('pocketlink/saf');
  static const _preferenceKey = 'settings_launcher_icon';
  static const _defaultIcon = 'horizontal_link';

  static const _icons = <({String id, String name, String description})>[
    (id: 'horizontal_link', name: '12. Horizontal Link', description: 'Wide, balanced symbol'),
    (id: 'diagonal_fusion', name: '13. Diagonal Fusion', description: 'Interlocking with a crossing accent'),
    (id: 'color_reversal', name: '14. Color Reversal', description: 'Alternating accent colors'),
    (id: 'circuit_link', name: '15. Circuit Link', description: 'Angular, electronic-inspired form'),
    (id: 'dual_tone', name: '2. Dual Tone', description: 'Blue and periwinkle interlocking links'),
    (id: 'p_link_monogram', name: '22. P-Link Monogram', description: 'Standalone PocketLink mark'),
    (id: 'magnetic_link', name: '24. Magnetic Link', description: 'Two shapes joining at the center'),
    (id: 'pocket_link', name: '27. Pocket Link', description: 'Custom abstract brand symbol'),
  ];

  String _selected = _defaultIcon;
  bool _loading = true;
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _loadSelection();
  }

  Future<void> _loadSelection() async {
    final preferences = await SharedPreferences.getInstance();
    final stored = preferences.getString(_preferenceKey);
    if (!mounted) return;
    setState(() {
      _selected = _icons.any((icon) => icon.id == stored) ? stored! : _defaultIcon;
      _loading = false;
    });
  }

  Future<void> _select(String id) async {
    if (_applying || id == _selected) return;
    setState(() => _applying = true);
    try {
      await _channel.invokeMethod<bool>('setLauncherIcon', {'iconId': id});
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(_preferenceKey, id);
      if (!mounted) return;
      setState(() {
        _selected = id;
        _applying = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(Platform.isAndroid
              ? 'App icon updated. Your launcher may take a moment to refresh.'
              : 'App icon updated. Reopen or refresh your desktop app menu if needed.'),
        ),
      );
    } on PlatformException catch (error) {
      if (!mounted) return;
      setState(() => _applying = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(error.message ?? 'Could not change the app icon.')),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _applying = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not save the selected app icon.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: PocketLinkAppBar(
        title: const Text('App Icon'),
        showHome: false,
        showMoreMenu: true,
        feathered: true,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 32),
              children: [
                Text(
                  'Choose your PocketLink launcher icon',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 6),
                Text(
                  Platform.isAndroid
                      ? 'Changes the icon shown on your Android home screen and app drawer.'
                      : 'Changes the icon shown by your Linux desktop launcher.',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
                if (_applying) ...[
                  const SizedBox(height: 16),
                  const LinearProgressIndicator(),
                ],
                const SizedBox(height: 20),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: _icons.length,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.92,
                  ),
                  itemBuilder: (context, index) {
                    final icon = _icons[index];
                    final selected = icon.id == _selected;
                    return Material(
                      color: selected
                          ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.12)
                          : Theme.of(context).colorScheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(20),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: _applying ? null : () => _select(icon.id),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Center(
                                  child: AspectRatio(
                                    aspectRatio: 1,
                                    child: CustomPaint(
                                      painter: _PocketLinkIconPainter(icon.id),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      icon.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context).textTheme.labelLarge?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                  if (selected)
                                    Icon(Icons.check_circle_rounded,
                                        size: 19, color: Theme.of(context).colorScheme.primary),
                                ],
                              ),
                              const SizedBox(height: 3),
                              Text(
                                icon.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
    );
  }
}

class _PocketLinkIconPainter extends CustomPainter {
  const _PocketLinkIconPainter(this.variant);
  final String variant;

  static const _background = Color(0xFF080A12);
  static const _blue = Color(0xFF536DFE);
  static const _pale = Color(0xFFB8C4FF);

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 100;
    canvas.save();
    canvas.scale(scale);
    final bg = Paint()..color = _background;
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, 100, 100), const Radius.circular(23)),
      bg,
    );

    void stroke(Path path, Color color, {double width = 10}) {
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }

    Path path(List<Offset> points) => Path()..moveTo(points.first.dx, points.first.dy)
      ..addPolygon(points.skip(1).toList(), false);

    switch (variant) {
      case 'horizontal_link':
        stroke(Path()..moveTo(18, 50)..lineTo(38, 32)..cubicTo(48, 23, 58, 23, 68, 33)..lineTo(82, 47), _pale, width: 11);
        stroke(Path()..moveTo(18, 53)..lineTo(32, 67)..cubicTo(42, 77, 52, 77, 62, 67)..lineTo(82, 49), _pale, width: 11);
        break;
      case 'diagonal_fusion':
        stroke(Path()..moveTo(28, 24)..lineTo(20, 34)..cubicTo(12, 45, 20, 55, 30, 65)..lineTo(42, 77), _pale, width: 10);
        stroke(Path()..moveTo(72, 76)..lineTo(80, 66)..cubicTo(88, 55, 80, 45, 70, 35)..lineTo(58, 23), _pale, width: 10);
        stroke(Path()..moveTo(35, 65)..lineTo(65, 35), _blue, width: 9);
        break;
      case 'color_reversal':
        stroke(Path()..moveTo(22, 50)..cubicTo(22, 30, 43, 23, 54, 38)..lineTo(68, 52), _blue, width: 11);
        stroke(Path()..moveTo(78, 50)..cubicTo(78, 70, 57, 77, 46, 62)..lineTo(32, 48), _pale, width: 11);
        break;
      case 'circuit_link':
        stroke(path([const Offset(18, 32), const Offset(35, 32), const Offset(44, 42), const Offset(44, 58), const Offset(35, 68), const Offset(18, 68)]), _pale, width: 10);
        stroke(path([const Offset(82, 32), const Offset(65, 32), const Offset(56, 42), const Offset(56, 58), const Offset(65, 68), const Offset(82, 68)]), _blue, width: 10);
        break;
      case 'dual_tone':
        stroke(Path()..moveTo(20, 57)..cubicTo(20, 40, 34, 28, 48, 42)..lineTo(58, 52), _blue, width: 12);
        stroke(Path()..moveTo(80, 43)..cubicTo(80, 60, 66, 72, 52, 58)..lineTo(42, 48), _pale, width: 12);
        break;
      case 'p_link_monogram':
        stroke(Path()..moveTo(28, 78)..lineTo(28, 24)..lineTo(54, 24)..cubicTo(80, 24, 80, 55, 54, 55)..lineTo(36, 55), _pale, width: 11);
        stroke(Path()..moveTo(48, 68)..lineTo(70, 68)..lineTo(78, 60), _blue, width: 8);
        break;
      case 'magnetic_link':
        stroke(Path()..moveTo(18, 34)..lineTo(39, 34)..cubicTo(48, 34, 48, 43, 48, 50)..cubicTo(48, 57, 48, 66, 39, 66)..lineTo(18, 66), _pale, width: 11);
        stroke(Path()..moveTo(82, 34)..lineTo(61, 34)..cubicTo(52, 34, 52, 43, 52, 50)..cubicTo(52, 57, 52, 66, 61, 66)..lineTo(82, 66), _blue, width: 11);
        break;
      case 'pocket_link':
        stroke(Path()..moveTo(25, 38)..lineTo(40, 25)..lineTo(60, 25)..lineTo(75, 38)..lineTo(75, 62)..lineTo(60, 75)..lineTo(40, 75)..lineTo(25, 62)..close(), _pale, width: 9);
        stroke(Path()..moveTo(37, 50)..lineTo(63, 50), _blue, width: 9);
        stroke(Path()..moveTo(50, 37)..lineTo(50, 63), _blue, width: 9);
        break;
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PocketLinkIconPainter oldDelegate) =>
      oldDelegate.variant != variant;
}
