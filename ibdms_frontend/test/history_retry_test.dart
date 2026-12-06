import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/history_screen.dart';

void main() {
  var calls = 0;
  var failures = 0;

  Future<Map<String, dynamic>> fetch(String path) async {
    calls++;
    if (failures > 0) {
      failures--;
      throw TimeoutException('slow');
    }
    return path == '/api/donor/history'
        ? {'total_donations': 0, 'donations': []}
        : {'total_received': 0, 'received': [], 'requests': []};
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
        MaterialApp(home: HistoryScreen(token: 't', fetcher: fetch)));
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  setUp(() {
    calls = 0;
    failures = 0;
  });

  testWidgets('a brief connection drop is retried without any error',
      (tester) async {
    failures = 2;
    await open(tester);
    await settle(tester);
    expect(find.text('No donations yet.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(calls, 4);
  });

  testWidgets('gives up after three tries and says why', (tester) async {
    failures = 99;
    await open(tester);
    await settle(tester);
    expect(find.textContaining('took too long'), findsOneWidget);
    expect(calls, 6);
    failures = 0;
    await tester.tap(find.text('Retry'));
    await settle(tester);
    expect(find.text('No donations yet.'), findsOneWidget);
  });

  testWidgets('a failed refresh keeps the history on screen', (tester) async {
    await open(tester);
    await settle(tester);
    failures = 99;
    await tester.tap(find.byTooltip('Refresh'));
    await settle(tester);
    expect(find.text('No donations yet.'), findsOneWidget);
    expect(find.textContaining('took too long'), findsOneWidget);
  });
}
