import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/signup_screen.dart';
import 'package:ibdms_frontend/web_login_screen.dart';
import 'package:ibdms_frontend/web_signup_screen.dart';

void main() {
  void size(WidgetTester tester, Size s) {
    tester.view.physicalSize = s;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('phone registration requires weight and blood group',
      (tester) async {
    size(tester, const Size(600, 3000));
    await tester.pumpWidget(const MaterialApp(home: SignupScreen()));
    expect(find.text('O+'), findsNothing);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Create Account'));
    await tester.pumpAndSettle();
    expect(find.text('Weight is required.'), findsOneWidget);
    expect(find.text('Please select your blood group'), findsOneWidget);
  });

  testWidgets('web registration requires weight and drops the legal line',
      (tester) async {
    size(tester, const Size(1600, 2400));
    await tester.pumpWidget(const MaterialApp(home: WebSignupScreen()));
    expect(find.textContaining('Terms of Service'), findsNothing);
    final button = find.widgetWithText(ElevatedButton, 'Create Account');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Weight is required.'), findsOneWidget);
  });

  testWidgets('web sign-in makes no unproven claims', (tester) async {
    size(tester, const Size(1600, 1000));
    await tester.pumpWidget(const MaterialApp(home: WebLoginScreen()));
    for (final text in ['10k+', '96.4%', 'Ahmed', 'first', 'Terms of Service']) {
      expect(find.textContaining(text), findsNothing, reason: text);
    }
    expect(find.textContaining('56-day recovery'), findsOneWidget);
  });
}
