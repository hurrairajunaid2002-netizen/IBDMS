import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/widgets/live_countdown.dart';

void main() {
  var time = DateTime(2027);
  var expired = 0;

  Widget app({int? seconds, DateTime? deadline}) => MaterialApp(
        home: LiveCountdown(
          seconds: seconds,
          deadline: deadline,
          now: () => time,
          onExpired: () => expired++,
          builder: (_, left) => Text(left == 0 ? 'expired' : '$left'),
        ),
      );

  Future<void> pass(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      time = time.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
    }
  }

  setUp(() {
    time = DateTime(2027);
    expired = 0;
  });

  testWidgets('ticks every second and expires once at zero', (tester) async {
    await tester.pumpWidget(app(seconds: 60));
    expect(find.text('60'), findsOneWidget);
    await pass(tester, 1);
    expect(find.text('59'), findsOneWidget);
    await pass(tester, 59);
    expect(find.text('expired'), findsOneWidget);
    await pass(tester, 5);
    expect(expired, 1);
  });

  testWidgets('a deadline that is partly used shows only what is left',
      (tester) async {
    final deadline = time.add(const Duration(seconds: 60));
    time = time.add(const Duration(seconds: 45));
    await tester.pumpWidget(app(deadline: deadline));
    expect(find.text('15'), findsOneWidget);
  });

  testWidgets('a past deadline is already expired', (tester) async {
    await tester.pumpWidget(app(deadline: time));
    expect(find.text('expired'), findsOneWidget);
  });
}
