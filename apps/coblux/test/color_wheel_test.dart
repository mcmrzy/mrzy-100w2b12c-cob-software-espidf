import 'package:coblux/lamp_color.dart';
import 'package:coblux/pages/rgb_control.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const initial = LampHsl(262, 86, 60);
  test(
    'wheel clamps saturation, preserves lightness and keeps hue at centre',
    () {
      LampHsl pick(double x, double y) =>
          HueSaturationWheel.pick(Offset(x, y), 224, initial);
      expect(pick(112, 112), const LampHsl(262, 0, 60));
      expect(pick(162, 112), const LampHsl(0, 50, 60));
      expect(pick(112, 212), const LampHsl(90, 100, 60));
      expect(pick(-90, 112), const LampHsl(180, 100, 60));
      expect(pick(112, 12), const LampHsl(270, 100, 60));
    },
  );
  for (final enabled in [true, false]) {
    testWidgets('colour gesture sends once on release when enabled=$enabled', (
      tester,
    ) async {
      final changes = <LampHsl>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: cobluxTheme(Brightness.light),
          home: Scaffold(
            body: ListView(
              children: [
                RgbControl(
                  confirmed: initial,
                  enabled: enabled,
                  onApply: (color) async {
                    changes.add(color);
                  },
                ),
              ],
            ),
          ),
        ),
      );
      final wheel = find.byType(HueSaturationWheel);
      final center = tester.getCenter(wheel);
      final drag = await tester.startGesture(center);
      await drag.moveBy(const Offset(42, 0));
      await tester.pump();
      await drag.moveTo(center + const Offset(80, 0));
      await tester.pump();
      expect(changes, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(changes, enabled ? [const LampHsl(0, 82, 60)] : isEmpty);
      expect(tester.widget<HueSaturationWheel>(wheel).color, initial);
      final aborted = await tester.startGesture(center);
      await aborted.moveBy(const Offset(40, 0));
      await tester.pump();
      await aborted.cancel();
      await tester.pumpAndSettle();
      expect(changes.length, enabled ? 1 : 0);
      expect(tester.widget<HueSaturationWheel>(wheel).color, initial);
    });
  }
}
