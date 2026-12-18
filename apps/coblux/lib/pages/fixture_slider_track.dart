import 'package:flutter/material.dart';

class FixtureSliderTrack extends RoundedRectSliderTrackShape {
  const FixtureSliderTrack(this.colors);

  final List<Color> colors;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    if ((sliderTheme.trackHeight ?? 0) <= 0) return;
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.isEmpty) return;

    final opacity = 0.35 + enableAnimation.value * 0.65;
    final paint = Paint()
      ..shader = LinearGradient(
        begin: AlignmentDirectional.centerStart.resolve(textDirection),
        end: AlignmentDirectional.centerEnd.resolve(textDirection),
        colors: [
          for (final color in colors)
            color.withValues(alpha: color.a * opacity),
        ],
      ).createShader(rect);
    context.canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2)),
      paint,
    );
  }
}

/// Meter bars share the Slider's hit area and direction, including RTL layouts.
class DimmerTrack extends RoundedRectSliderTrackShape {
  const DimmerTrack();

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    final rect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (rect.isEmpty) return;
    final count = (rect.width / 5).round().clamp(12, 80);
    final step = rect.width / count;
    final paint = Paint();
    for (var i = 0; i < count; i++) {
      final x = rect.left + step * (i + .5);
      final active = textDirection == TextDirection.ltr
          ? x < thumbCenter.dx
          : x > thumbCenter.dx;
      paint.color = active && isEnabled
          ? const Color(0xFFFFCB65)
          : const Color(0xFF505152);
      final height = rect.height * (i % 5 == 0 ? 1 : .68);
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(x, rect.center.dy),
            width: step * .53,
            height: height,
          ),
          const Radius.circular(2),
        ),
        paint,
      );
    }
  }
}
