import 'package:flutter/painting.dart';

class LampHsl {
  const LampHsl(this.hue, this.saturation, this.lightness);

  final int hue;
  final int saturation;
  final int lightness;

  static LampHsl? fromState(Object? value) {
    if (value is! Map) return null;
    final h = value['hue'];
    final s = value['saturation'];
    final l = value['lightness'];
    if (h is! int ||
        h < 0 ||
        h > 359 ||
        s is! int ||
        s < 0 ||
        s > 100 ||
        l is! int ||
        l < 0 ||
        l > 100) {
      return null;
    }
    return LampHsl(h, s, l);
  }

  static LampHsl? active(Map<String, dynamic> state) =>
      state['mode'] == 'hsl' ? fromState(state['hsl']) : null;

  Map<String, int> toJson() => {
    'hue': hue,
    'saturation': saturation,
    'lightness': lightness,
  };

  @override
  bool operator ==(Object other) =>
      other is LampHsl &&
      other.hue == hue &&
      other.saturation == saturation &&
      other.lightness == lightness;

  @override
  int get hashCode => Object.hash(hue, saturation, lightness);

  Color get swatch => HSLColor.fromAHSL(
    1,
    hue.toDouble(),
    saturation / 100,
    lightness / 100,
  ).toColor();
}
