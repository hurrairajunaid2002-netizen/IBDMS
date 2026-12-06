import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/login_screen.dart';
import 'package:ibdms_frontend/signup_screen.dart';

void main() {
  for (final size in const [Size(320, 568), Size(360, 760), Size(800, 1200)]) {
    testWidgets('sign in and register fit and switch at $size', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: LoginScreen()));
      await tester.pumpAndSettle();
      expect(find.text('Welcome back'), findsOneWidget);

      await tester.tap(find.text('Register'));
      await tester.pumpAndSettle();
      expect(find.byType(SignupScreen), findsOneWidget);
      expect(find.text('Create your account'), findsOneWidget);

      await tester.ensureVisible(find.text('Sign In'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign In'));
      await tester.pumpAndSettle();
      expect(find.byType(SignupScreen), findsNothing);
      expect(find.text('Welcome back'), findsOneWidget);
    });
  }
}
