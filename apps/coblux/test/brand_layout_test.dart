import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:coblux/brand.dart';
import 'package:coblux/brand_experience.dart';
import 'package:coblux/cloud/product_cloud.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/main.dart';
import 'package:coblux/preview_main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

AppStore sampleStore(
  ThemeMode theme, {
  bool empty = false,
  bool english = false,
}) => AppStore.seeded(
  themeMode: theme,
  promptLanguage: english ? PromptLanguage.en : PromptLanguage.zh,
  studioName: '我的工作室',
  scenes: empty
      ? []
      : [
          Scene(
            id: 'live',
            name: '桌面直播',
            updatedAt: 1,
            entries: const [
              SceneEntry(remoteId: demoId, bri: 45, cct: 4300, on: true),
            ],
          ),
        ],
  devices: empty
      ? const []
      : const [
          KnownDevice(
            remoteId: demoId,
            name: '左侧主光',
            sn: 'ME-MY120WY-001122334455',
            role: '主光',
            lastConnectedAt: 1,
            lastBri: 45,
            lastCct: 4300,
            lastOn: true,
          ),
        ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  setUpAll(() async {
    final font = FontLoader('Noto Sans SC')
      ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Regular.ttf'))
      ..addFont(rootBundle.load('assets/fonts/NotoSansSC-Bold.ttf'));
    await font.load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  const outputDirectory = String.fromEnvironment('BRAND_SCREENSHOT_DIR');
  if (outputDirectory.isNotEmpty) {
    testWidgets('render the three primary studio screens together', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1250, 884);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final key = GlobalKey();
      final controllers = List.generate(3, (_) => PreviewBle(connected: true));
      final stores = List.generate(
        3,
        (i) => sampleStore(i == 2 ? ThemeMode.dark : ThemeMode.light),
      );
      final clouds = List.generate(
        3,
        (_) => ProductCloud(vault: MemorySessionVault()),
      );
      for (final i in [1, 2]) {
        final lamp = controllers[i];
        lamp.state = {
          ...lamp.state,
          'mode': i == 2 ? 'hsl' : 'cct',
          'hsl': {'hue': 262, 'saturation': 86, 'lightness': 60},
        };
        lamp.records[demoId] = lamp.state;
      }
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: ColoredBox(
              color: const Color(0xFFDCDDD9),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (var i = 0; i < 3; i++)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(25),
                      child: SizedBox(
                        width: 390,
                        height: 844,
                        child: MediaQuery(
                          data: const MediaQueryData(size: Size(390, 844)),
                          child: CobLuxApp(
                            controller: controllers[i],
                            store: stores[i],
                            cloud: clouds[i],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final i in [2, 1]) {
        await tester.tap(find.text('左侧主光').at(i));
        await tester.pumpAndSettle();
      }
      await tester.runAsync(() async {
        for (final asset in [AppBrand.fixture, AppBrand.setPhoto]) {
          await precacheImage(AssetImage(asset), key.currentContext!);
        }
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final image = await boundary.toImage();
        try {
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          final file = File('$outputDirectory/overview.png');
          await file.parent.create(recursive: true);
          await file.writeAsBytes(bytes!.buffer.asUint8List());
        } finally {
          image.dispose();
        }
      });
      await tester.pumpWidget(const SizedBox());
      for (final item in [...controllers, ...stores, ...clouds]) {
        item.dispose();
      }
    });
  }

  for (final scenario in [
    (name: 'home-dark', width: 390.0, scale: 1.0, tab: '灯具', dark: true),
    (name: 'home-390', width: 390.0, scale: 1.0, tab: '灯具', dark: false),
    (name: 'home-320', width: 320.0, scale: 1.0, tab: '灯具', dark: false),
    (name: 'home-large-text', width: 320.0, scale: 1.5, tab: '灯具', dark: false),
    (name: 'scenes-390', width: 390.0, scale: 1.0, tab: '布光', dark: false),
    (
      name: 'scenes-large-text',
      width: 320.0,
      scale: 1.5,
      tab: '布光',
      dark: false,
    ),
    (name: 'mine-390', width: 390.0, scale: 1.0, tab: '我的', dark: false),
    (name: 'mine-dark', width: 390.0, scale: 1.0, tab: '我的', dark: true),
    (name: 'account-390', width: 390.0, scale: 1.0, tab: '账号与云服务', dark: false),
    (
      name: 'account-large-text',
      width: 320.0,
      scale: 1.5,
      tab: '账号与云服务',
      dark: false,
    ),
    (name: 'add-390', width: 390.0, scale: 1.0, tab: '添加', dark: false),
    (name: 'empty-home-390', width: 390.0, scale: 1.0, tab: '灯具', dark: false),
    (
      name: 'empty-home-large-text',
      width: 320.0,
      scale: 1.5,
      tab: '灯具',
      dark: false,
    ),
    (
      name: 'empty-home-english',
      width: 390.0,
      scale: 1.0,
      tab: '灯具',
      dark: false,
    ),
    (
      name: 'empty-scenes-390',
      width: 390.0,
      scale: 1.0,
      tab: '布光',
      dark: false,
    ),
    (
      name: 'empty-scenes-dark-english',
      width: 320.0,
      scale: 1.5,
      tab: '布光',
      dark: true,
    ),
    (name: 'lost-390', width: 390.0, scale: 1.0, tab: 'lost', dark: false),
    (
      name: 'lost-dark-english',
      width: 320.0,
      scale: 1.5,
      tab: 'lost',
      dark: true,
    ),
    (name: 'egg-390', width: 390.0, scale: 1.0, tab: 'egg', dark: false),
    (name: 'egg-dark', width: 390.0, scale: 1.0, tab: 'egg', dark: true),
    (
      name: 'control-390',
      width: 390.0,
      scale: 1.0,
      tab: 'control',
      dark: false,
    ),
    (
      name: 'control-offline-dark',
      width: 320.0,
      scale: 1.5,
      tab: 'control',
      dark: true,
    ),
    (
      name: 'control-dark-large',
      width: 320.0,
      scale: 1.5,
      tab: 'control',
      dark: true,
    ),
    (name: 'rgb-dark-390', width: 390.0, scale: 1.0, tab: 'rgb', dark: true),
    (name: 'rgb-light-390', width: 390.0, scale: 1.0, tab: 'rgb', dark: false),
    (name: 'rgb-dark-large', width: 320.0, scale: 1.5, tab: 'rgb', dark: true),
  ]) {
    testWidgets('brand pages fit ${scenario.name}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(scenario.width, 844);
      tester.platformDispatcher.textScaleFactorTestValue = scenario.scale;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final cloud = ProductCloud(vault: MemorySessionVault());
      final empty = scenario.name.startsWith('empty-');
      final ble = PreviewBle(connected: !empty);
      if (scenario.tab == 'control' || scenario.tab == 'rgb') {
        final color = {
          ...ble.state,
          'mode': scenario.tab == 'rgb' ? 'hsl' : 'cct',
          'hsl': {'hue': 262, 'saturation': 86, 'lightness': 60},
        };
        ble.records[demoId] = color;
        ble.state = color;
      }
      final store = sampleStore(
        scenario.dark ? ThemeMode.dark : ThemeMode.light,
        empty: empty,
        english: scenario.name.endsWith('english'),
      );
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundaryKey,
          child: CobLuxApp(controller: ble, store: store, cloud: cloud),
        ),
      );
      await tester.pumpAndSettle();
      if (scenario.tab != '灯具' &&
          scenario.tab != '添加' &&
          scenario.tab != 'lost' &&
          scenario.tab != 'egg' &&
          scenario.tab != 'control' &&
          scenario.tab != 'rgb') {
        await tester.tap(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.text(scenario.tab == '账号与云服务' ? '我的' : scenario.tab),
          ),
        );
        await tester.pumpAndSettle();
      }
      if (scenario.tab == '账号与云服务' || scenario.tab == '添加') {
        await tester.tap(find.text(scenario.tab));
        await tester.pumpAndSettle();
      }
      if (scenario.tab == 'lost') {
        unawaited(
          Navigator.of(
            tester.element(find.byType(WorkbenchShell)),
          ).pushNamed('/missing-preview-page'),
        );
        await tester.pumpAndSettle();
      }
      if (scenario.tab == 'egg') {
        for (var tap = 0; tap < 5; tap++) {
          await tester.tap(find.byType(BrandDiscoveryButton));
          await tester.pump(const Duration(milliseconds: 60));
        }
        await tester.pumpAndSettle();
      }
      if (scenario.tab == 'control' || scenario.tab == 'rgb') {
        await tester.tap(find.text('左侧主光'));
        await tester.pumpAndSettle();
        if (scenario.tab == 'rgb') {
          expect(find.text('彩光预览').hitTestable(), findsOneWidget);
          expect(find.byTooltip('蓝色'), findsOneWidget);
        } else if (scenario.name == 'control-offline-dark') {
          await ble.disconnect();
          await tester.pumpAndSettle();
          expect(find.text('重新连接').hitTestable(), findsOneWidget);
        }
      }
      // Decode the actual packaged illustrations before exporting the rendered page.
      await tester.runAsync(() async {
        for (final asset in [
          AppBrand.mark,
          AppBrand.fixture,
          AppBrand.setPhoto,
          AppBrand.studio,
          AppBrand.mascot,
          AppBrand.connect,
        ]) {
          await precacheImage(AssetImage(asset), boundaryKey.currentContext!);
        }
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (scenario.tab != 'control' && scenario.tab != 'rgb') {
        expect(find.byType(BrandIllustration), findsWidgets);
      }
      if (scenario.tab == '灯具' && !empty) {
        final name = tester.renderObject<RenderParagraph>(find.text('左侧主光'));
        expect(
          name.didExceedMaxLines,
          isFalse,
          reason: 'The device name must remain readable at large text sizes',
        );
        final recent = find.text('预览方案');
        if (recent.evaluate().isNotEmpty) {
          expect(
            tester.getTopLeft(find.text('左侧主光')).dy,
            lessThan(tester.getTopLeft(recent).dy),
          );
        }
      }
      if (scenario.tab == '添加') {
        expect(find.text('1 发现'), findsOneWidget);
        expect(find.text('2 配对'), findsOneWidget);
        expect(find.text('3 命名'), findsOneWidget);
        expect(find.widgetWithText(FilledButton, '扫描附近灯具'), findsOneWidget);
      }
      const output = String.fromEnvironment('BRAND_SCREENSHOT_DIR');
      if (output.isNotEmpty) {
        await tester.runAsync(() async {
          final boundary =
              boundaryKey.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final rendered = await boundary.toImage(pixelRatio: 2);
          try {
            final bytes = await rendered.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File('$output/${scenario.name}.png');
            await file.parent.create(recursive: true);
            await file.writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            rendered.dispose();
          }
        });
      }
      await tester.pumpWidget(const SizedBox());
      ble.dispose();
      cloud.dispose();
      store.dispose();
    });
  }
}
