import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/login_screen.dart';
import 'package:ibdms_frontend/web_login_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _phones = [
  Size(320, 480),
  Size(320, 568),
  Size(360, 640),
  Size(360, 740),
  Size(390, 844),
  Size(430, 932),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> show(WidgetTester tester, Size size, Widget page) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: page));
    await tester.pump(const Duration(seconds: 1));
  }

  double scrollRange(WidgetTester tester) => tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .maxScrollExtent;

  for (final (name, page) in const <(String, Widget)>[
    ('app login', LoginScreen()),
    ('web login', WebLoginScreen()),
  ]) {
    for (final size in _phones) {
      testWidgets('$name fits ${size.width}x${size.height}', (tester) async {
        await show(tester, size, page);
        expect(tester.takeException(), isNull);
        expect(scrollRange(tester), 0);
        final screen = Offset.zero & size;
        for (final label in ['Sign In', 'Continue with Google']) {
          final box = tester.getRect(find.text(label).last);
          expect(screen.contains(box.topLeft), isTrue, reason: label);
          expect(screen.contains(box.bottomRight), isTrue, reason: label);
        }
      });
    }

    testWidgets('$name can scroll while the keyboard is open', (tester) async {
      await show(tester, const Size(360, 640), page);
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(scrollRange(tester), greaterThan(0));
    });
  }
}
