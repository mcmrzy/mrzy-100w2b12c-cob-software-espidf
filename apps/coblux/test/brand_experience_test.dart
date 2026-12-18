import 'dart:ui' show PointerDeviceKind;

import 'package:coblux/brand.dart';
import 'package:coblux/brand_experience.dart';
import 'package:coblux/cloud/product_cloud.dart';
import 'package:coblux/local_store.dart';
import 'package:coblux/main.dart';
import 'package:coblux/pages/add_wizard.dart';
import 'package:coblux/pages/product_services.dart';
import 'package:coblux/preview_main.dart';
import 'package:coblux/ui_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> mountApp(WidgetTester tester, {AppStore? store}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final ble = PreviewBle();
    final cloud = ProductCloud(vault: MemorySessionVault());
    await tester.pumpWidget(
      CobLuxApp(
        controller: ble,
        store: store ?? AppStore.seeded(),
        cloud: cloud,
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      cloud.dispose();
      ble.dispose();
    });
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> discover(WidgetTester tester, {int count = 5}) async {
    for (var i = 0; i < count; i++) {
      await tester.tap(find.byKey(const ValueKey('brand-discovery')));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pumpAndSettle();
  }

  test(
    'prompt language persists, defaults to Chinese and belongs to local reset',
    () async {
      final store = AppStore();
      await store.load();
      expect(store.promptLanguage, PromptLanguage.zh);
      expect(store.themeMode, ThemeMode.light);
      store.setPromptLanguage(PromptLanguage.en);
      await Future<void>.delayed(Duration.zero);
      final reloaded = AppStore();
      await reloaded.load();
      expect(reloaded.promptLanguage, PromptLanguage.en);
      await AppStore.resetPersisted();
      final reset = AppStore();
      await reset.load();
      expect(reset.promptLanguage, PromptLanguage.zh);
      SharedPreferences.setMockInitialValues({'promptLanguage': 'unsupported'});
      await reset.load();
      expect(reset.promptLanguage, PromptLanguage.zh);
    },
  );

  testWidgets('illustrated lights state has real add and guide destinations', (
    tester,
  ) async {
    await mountApp(tester);
    expect(find.text('添加第一盏灯'), findsOneWidget);
    expect(find.byType(BrandIllustration), findsOneWidget);
    await tester.ensureVisible(find.text('连接指南'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('连接指南'));
    await tester.pumpAndSettle();
    expect(find.byType(ProductServicePage), findsOneWidget);
    expect(find.text('帮助与连接指南'), findsOneWidget);
    Navigator.of(tester.element(find.byType(ProductServicePage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加灯具'));
    await tester.pumpAndSettle();
    expect(find.byType(AddWizardPage), findsOneWidget);
  });

  testWidgets('empty scenes routes to adding a light', (tester) async {
    await mountApp(tester);
    await selectTab(tester, '布光');
    expect(find.text('把好光留住'), findsOneWidget);
    await tester.ensureVisible(find.text('添加灯具'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加灯具'));
    await tester.pumpAndSettle();
    expect(find.byType(AddWizardPage), findsOneWidget);
  });

  testWidgets('scene prompt saves actual known parameters', (tester) async {
    final store = AppStore.seeded(
      devices: const [
        KnownDevice(
          remoteId: demoId,
          name: '用户的名字',
          sn: 'SN',
          lastConnectedAt: 1,
          lastBri: 42,
          lastCct: 4100,
        ),
      ],
    );
    await mountApp(tester, store: store);
    await selectTab(tester, '布光');
    final action = find.descendant(
      of: find.byType(BrandMessage),
      matching: find.text('保存当前现场'),
    );
    await tester.ensureVisible(action);
    await tester.pumpAndSettle();
    await tester.tap(action);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '小猫的好光');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(store.scenes.single.name, '小猫的好光');
    expect(store.scenes.single.entries.single.bri, 42);
    expect(store.scenes.single.entries.single.cct, 4100);
    expect(store.devices.single.name, '用户的名字');
  });

  testWidgets(
    'large English empty scene shows its next step in the first screen',
    (tester) async {
      await mountApp(
        tester,
        store: AppStore.seeded(
          promptLanguage: PromptLanguage.en,
          themeMode: ThemeMode.dark,
        ),
      );
      tester.view.physicalSize = const Size(320, 844);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      await selectTab(tester, '布光');
      final action = find.widgetWithText(FilledButton, 'Add a light');
      expect(
        tester.getRect(action).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(NavigationBar)).top),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(find.byType(AddWizardPage), findsOneWidget);
    },
  );

  testWidgets(
    'language preference changes branded copy without renaming user data',
    (tester) async {
      final store = AppStore.seeded(studioName: '用户的工作室');
      await mountApp(tester, store: store);
      await selectTab(tester, '我的');
      await tester.scrollUntilVisible(
        find.text('English'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(store.promptLanguage, PromptLanguage.en);
      await selectTab(tester, '灯具');
      expect(find.text('Your first light awaits'), findsOneWidget);
      expect(find.text('用户的工作室'), findsOneWidget);
    },
  );

  testWidgets('actual unknown route returns home and supports English help', (
    tester,
  ) async {
    await mountApp(
      tester,
      store: AppStore.seeded(promptLanguage: PromptLanguage.en),
    );
    Navigator.of(
      tester.element(find.byType(WorkbenchShell)),
    ).pushNamed('/missing');
    await tester.pumpAndSettle();
    expect(find.byType(LostPage), findsOneWidget);
    expect(find.text('This page wandered off'), findsOneWidget);
    await tester.tap(find.text('Connection guide'));
    await tester.pumpAndSettle();
    expect(find.byType(ProductServicePage), findsOneWidget);
    Navigator.of(tester.element(find.byType(ProductServicePage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Back to lights'));
    await tester.pumpAndSettle();
    expect(find.byType(LostPage), findsNothing);
    expect(find.byType(WorkbenchShell), findsOneWidget);
  });

  testWidgets(
    'five taps reveal a dismissible egg with a scenes recommendation',
    (tester) async {
      await mountApp(tester);
      await tester.tap(find.byKey(const ValueKey('brand-discovery')));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await discover(tester, count: 4);
      expect(find.text('被你发现啦'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await discover(tester);
      await tester.tap(find.text('去布光'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('把好光留住'), findsOneWidget);
    },
  );

  testWidgets('reduced motion removes entrance, hover and press displacement', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: cobluxTheme(Brightness.dark),
        home: const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: Center(
              child: BrandMotion(child: SizedBox(width: 100, height: 100)),
            ),
          ),
        ),
      ),
    );
    expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getCenter(find.byType(BrandMotion)));
    await tester.pump();
    var scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scale.scale, 1);
    expect(scale.duration, Duration.zero);
    await pointer.down(tester.getCenter(find.byType(BrandMotion)));
    await tester.pump();
    scale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
    expect(scale.scale, 1);
    await pointer.up();
    await pointer.removePointer();
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, false);
  });

  testWidgets(
    'normal entrance is finite and decorative art stays out of semantics',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: const Scaffold(
            body: BrandMotion(child: BrandIllustration(asset: AppBrand.mascot)),
          ),
        ),
      );
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 0);
      await tester.pump(const Duration(milliseconds: 120));
      final opacity = tester.widget<Opacity>(find.byType(Opacity)).opacity;
      expect(opacity, greaterThan(0));
      expect(opacity, lessThan(1));
      expect(
        tester.widget<Image>(find.byType(Image)).excludeFromSemantics,
        true,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Opacity>(find.byType(Opacity)).opacity, 1);
      expect(tester.binding.hasScheduledFrame, false);
    },
  );
}
