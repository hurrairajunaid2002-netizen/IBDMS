import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/active_alerts_screen.dart';
import 'package:ibdms_frontend/home_hub.dart';
import 'package:ibdms_frontend/web_app_shell.dart';
import 'package:ibdms_frontend/widgets/mode_switch.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Real fonts, so that layout is measured as it is on a device.
Future<void> loadFonts() async {
  final dir =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final loader = FontLoader('Roboto');
  for (final name in ['Roboto-Regular', 'Roboto-Medium', 'Roboto-Bold']) {
    loader.addFont(Future.value(
        ByteData.sublistView(File('$dir/$name.ttf').readAsBytesSync())));
  }
  await loader.load();
}

void main() {
  setUpAll(loadFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }

  bool donor(WidgetTester tester) =>
      tester.widget<ModeToggle>(find.byType(ModeToggle)).isDonorMode;

  int tab(WidgetTester tester) =>
      tester.widget<IndexedStack>(find.byType(IndexedStack).first).index!;

  const question = 'Do you want to switch to Donate mode?';

  /// Starts on the chatbot, a page that belongs to neither mode.
  Future<void> openPhone(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(
        home: HomeHub(
            token: 't', role: 'Recipient', userName: 'Sam', initialTab: 1)));
    await settle(tester);
  }

  testWidgets('opening Active Alerts asks, and Cancel changes nothing',
      (tester) async {
    await openPhone(tester);
    expect(donor(tester), isFalse);
    await tester.tap(find.text('Active'));
    await settle(tester);
    expect(find.text(question), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(donor(tester), isFalse);
    expect(tab(tester), 1);
    expect(find.byType(ActiveAlertsScreen), findsNothing);
    await finish(tester);
  });

  testWidgets('confirming moves page and toggle together', (tester) async {
    await openPhone(tester);
    await tester.tap(find.text('Donate'));
    await settle(tester);
    await tester.tap(find.text('Yes, Switch'));
    await settle(tester);
    expect(donor(tester), isTrue);
    expect(tab(tester), alertsTab);

    // A neutral page keeps the mode, and coming back asks nothing.
    await tester.tap(find.text('AI Health'));
    await settle(tester);
    expect(donor(tester), isTrue);
    await tester.tap(find.text('Active'));
    await settle(tester);
    expect(find.byType(ModeSwitchDialog), findsNothing);
    expect(tab(tester), alertsTab);

    // The other direction asks too.
    await tester.tap(find.text('Request').first);
    await settle(tester);
    expect(find.text('Do you want to switch to Request mode?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(donor(tester), isTrue);
    expect(tab(tester), alertsTab);
    await finish(tester);
  });

  testWidgets('touching outside the popup counts as Cancel', (tester) async {
    await openPhone(tester);
    await tester.tap(find.text('Active'));
    await settle(tester);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    expect(find.byType(ModeSwitchDialog), findsNothing);
    expect(tab(tester), 1);
    await finish(tester);
  });

  for (final width in [380.0, 1400.0]) {
    testWidgets('web has the same toggle and popup at width $width',
        (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(
          home: WebAppShell(token: 't', role: 'Donor', userName: 'Sam')));
      await settle(tester);
      expect(donor(tester), isTrue);
      await tester.tap(find.text('Request'));
      await settle(tester);
      expect(find.text('Do you want to switch to Request mode?'),
          findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(donor(tester), isTrue);
      await finish(tester);
    });
  }
}
