import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../lamp_color.dart';
import '../ui_kit.dart';
import 'fixture_slider_track.dart';

class RgbControl extends StatefulWidget {
  const RgbControl({
    super.key,
    required this.confirmed,
    required this.enabled,
    required this.onApply,
  });

  final LampHsl confirmed;
  final bool enabled;
  final Future<void> Function(LampHsl) onApply;

  @override
  State<RgbControl> createState() => _RgbControlState();
}

class _RgbControlState extends State<RgbControl> {
  static const spectrum = [
    Color(0xFFFF0000),
    Color(0xFFFFFF00),
    Color(0xFF00FF00),
    Color(0xFF00FFFF),
    Color(0xFF0000FF),
    Color(0xFFFF00FF),
    Color(0xFFFF0000),
  ];
  static const quickColors = [
    ('红色', LampHsl(0, 100, 50)),
    ('橙色', LampHsl(32, 100, 50)),
    ('绿色', LampHsl(120, 100, 50)),
    ('青色', LampHsl(180, 100, 50)),
    ('蓝色', LampHsl(240, 100, 50)),
    ('紫色', LampHsl(285, 100, 50)),
  ];

  LampHsl? draft;

  Future<void> apply(LampHsl color) async {
    setState(() => draft = color);
    try {
      await widget.onApply(color);
    } finally {
      if (mounted) setState(() => draft = null);
    }
  }

  Widget slider(
    String label,
    String unit,
    int value,
    int max,
    List<Color> colors,
    LampHsl Function(int) change,
  ) {
    final cx = cobluxOf(context);
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            DecoratedBox(
              decoration: BoxDecoration(
                color: cx.stepBg,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                child: Text('$value$unit', style: numStyle(context, 13)),
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 13,
            trackShape: FixtureSliderTrack(colors),
            tickMarkShape: SliderTickMarkShape.noTickMark,
            thumbColor: cx.textMain,
            overlayColor: cx.textMain.withValues(alpha: 0.12),
          ),
          child: Semantics(
            label: label,
            child: Slider(
              min: 0,
              max: max.toDouble(),
              divisions: max,
              value: value.toDouble(),
              label: '$value$unit',
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              onChanged: widget.enabled
                  ? (value) => setState(() => draft = change(value.round()))
                  : null,
              onChangeEnd: widget.enabled
                  ? (value) => apply(change(value.round()))
                  : null,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cx = cobluxOf(context);
    final color = draft ?? widget.confirmed;
    final swatch = color.swatch;
    final hex = (swatch.toARGB32() & 0xFFFFFF)
        .toRadixString(16)
        .padLeft(6, '0')
        .toUpperCase();
    final saturated = LampHsl(color.hue, 100, color.lightness).swatch;
    final neutral = LampHsl(color.hue, 0, color.lightness).swatch;
    final midpoint = LampHsl(color.hue, color.saturation, 50).swatch;
    return Card(
      elevation: 0,
      color: cx.card,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: cx.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: swatch,
                    shape: BoxShape.circle,
                    border: Border.all(color: cx.cardBorder),
                  ),
                ),
                const SizedBox(width: 9),
                const Expanded(
                  child: Text(
                    '彩光预览',
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                ),
                Text('#$hex', style: numStyle(context, 15)),
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, bounds) {
                final wheel = Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 218),
                    child: AspectRatio(
                      aspectRatio: 1,
                      child: HueSaturationWheel(
                        color: color,
                        enabled: widget.enabled,
                        onPreview: (next) => setState(() => draft = next),
                        onCancel: () => setState(() => draft = null),
                        onCommit: apply,
                      ),
                    ),
                  ),
                );
                final palette = LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= 288 ? 6 : 3;
                    return Wrap(
                      children: [
                        for (final (name, value) in quickColors)
                          SizedBox(
                            width: constraints.maxWidth / columns,
                            child: colorButton(name, value, color),
                          ),
                      ],
                    );
                  },
                );
                if (bounds.maxWidth >= 480) {
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      SizedBox(width: 218, child: wheel),
                      SizedBox(width: 168, child: palette),
                    ],
                  );
                }
                return Column(
                  children: [wheel, const SizedBox(height: 8), palette],
                );
              },
            ),
            Divider(height: 18, color: cx.cardBorder),
            slider(
              '明度',
              '%',
              color.lightness,
              100,
              [Colors.black, midpoint, Colors.white],
              (v) => LampHsl(color.hue, color.saturation, v),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              title: const Text(
                '精细调色',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                '色相 ${color.hue}°   ·   饱和度 ${color.saturation}%',
                style: TextStyle(fontSize: 12, color: cx.textSub),
              ),
              children: [
                slider(
                  '色相',
                  '°',
                  color.hue,
                  359,
                  spectrum,
                  (v) => LampHsl(v, color.saturation, color.lightness),
                ),
                slider(
                  '饱和度',
                  '%',
                  color.saturation,
                  100,
                  [neutral, saturated],
                  (v) => LampHsl(color.hue, v, color.lightness),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget colorButton(String name, LampHsl value, LampHsl selectedColor) {
    final cx = cobluxOf(context);
    final swatch = value.swatch;
    final selected = value == selectedColor;
    return Semantics(
      selected: selected,
      child: IconButton(
        tooltip: name,
        onPressed: widget.enabled ? () => apply(value) : null,
        icon: Container(
          width: 32,
          height: 32,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? cx.accent : Colors.transparent,
              width: 2,
            ),
          ),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: swatch.withValues(
                alpha: widget.enabled || selected ? 1 : 0.55,
              ),
              shape: BoxShape.circle,
            ),
            child: selected
                ? Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: swatch.computeLuminance() > 0.42
                        ? Colors.black
                        : Colors.white,
                  )
                : null,
          ),
        ),
      ),
    );
  }
}

/// Hue runs clockwise from red at 3 o'clock. Distance from centre controls
/// saturation. Dragging only previews locally until the gesture completes.
class HueSaturationWheel extends StatefulWidget {
  const HueSaturationWheel({
    super.key,
    required this.color,
    required this.enabled,
    required this.onPreview,
    required this.onCommit,
    required this.onCancel,
  });
  final LampHsl color;
  final bool enabled;
  final ValueChanged<LampHsl> onPreview, onCommit;
  final VoidCallback onCancel;
  static const inset = 12.0;

  static LampHsl pick(Offset position, double size, LampHsl previous) {
    final point = position - Offset(size / 2, size / 2);
    final radius = math.max(1.0, size / 2 - inset);
    final saturation = (point.distance / radius * 100).round().clamp(0, 100);
    final hue = saturation == 0
        ? previous.hue
        : (point.direction * 180 / math.pi).round() % 360;
    return LampHsl(hue, saturation, previous.lightness);
  }

  @override
  State<HueSaturationWheel> createState() => _HueSaturationWheelState();
}

class _HueSaturationWheelState extends State<HueSaturationWheel> {
  bool _cancelled = false;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final color = widget.color;
      final enabled = widget.enabled;
      LampHsl sample(Offset point) =>
          HueSaturationWheel.pick(point, box.maxWidth, color);
      return Semantics(
        label: '彩光色盘',
        value: '色相 ${color.hue}°，饱和度 ${color.saturation}%',
        child: Listener(
          // A cancelled pointer can finish an already accepted pan with onPanEnd.
          onPointerDown: (_) => _cancelled = false,
          onPointerCancel: (_) {
            _cancelled = true;
            if (enabled) widget.onCancel();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: enabled
                ? (d) => widget.onCommit(sample(d.localPosition))
                : null,
            onPanStart: enabled
                ? (d) => widget.onPreview(sample(d.localPosition))
                : null,
            onPanUpdate: enabled
                ? (d) => widget.onPreview(sample(d.localPosition))
                : null,
            onPanCancel: enabled ? widget.onCancel : null,
            onPanEnd: enabled
                ? (d) {
                    if (!_cancelled) widget.onCommit(sample(d.localPosition));
                  }
                : null,
            child: Opacity(
              opacity: enabled ? 1 : .55,
              child: CustomPaint(
                painter: _WheelPainter(color),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _WheelPainter extends CustomPainter {
  const _WheelPainter(this.color);
  final LampHsl color;
  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2 - HueSaturationWheel.inset;
    if (radius <= 0) return;
    final rect = Rect.fromCircle(center: center, radius: radius);
    final hues = [
      for (var i = 0; i <= 6; i++)
        LampHsl(i * 60 % 360, 100, color.lightness).swatch,
    ];
    final neutral = LampHsl(0, 0, color.lightness).swatch;
    canvas.drawCircle(
      center,
      radius,
      Paint()..shader = SweepGradient(colors: hues).createShader(rect),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [neutral, neutral.withValues(alpha: 0)],
        ).createShader(rect),
    );
    final cursor =
        center +
        Offset.fromDirection(
          color.hue * math.pi / 180,
          radius * color.saturation / 100,
        );
    canvas.drawCircle(
      cursor,
      12,
      Paint()
        ..color = const Color(0x66000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
    );
    canvas.drawCircle(cursor, 11, Paint()..color = Colors.white);
    canvas.drawCircle(cursor, 7.5, Paint()..color = color.swatch);
    canvas.drawCircle(
      cursor,
      7.5,
      Paint()
        ..color = const Color(0x44000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_WheelPainter oldDelegate) => oldDelegate.color != color;
}
