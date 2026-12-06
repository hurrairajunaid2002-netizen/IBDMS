import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/history_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _title = 'Donation Successfully Confirmed!';

Future<Map<String, dynamic>> Function(String) _server({
  required bool resting,
  bool donated = true,
  bool cooldownFails = false,
}) {
  return (path) async {
    if (path == '/api/donor/history') {
      return {
        'total_donations': donated ? 1 : 0,
        'donations': [
          if (donated)
            {'donation_id': 5, 'donated_on': '2026-12-06', 'units': 1}
        ],
      };
    }
    if (path == '/api/donor/cooldown') {
      if (cooldownFails) throw Exception('offline');
      return {
        'is_in_cooldown': resting,
        'days_remaining': resting ? 56 : 0,
        'last_donation_date': '2026-12-06',
        'eligible_date': '2027-01-31',
      };
    }
    return {'total_received': 0, 'received': [], 'requests': []};
  };
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester,
      Future<Map<String, dynamic>> Function(String) fetch) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
        MaterialApp(home: HistoryScreen(token: 't', fetcher: fetch)));
    await tester.pumpAndSettle();
  }

  testWidgets('resting donor is told once, and history still works',
      (tester) async {
    await open(tester, _server(resting: true));
    expect(find.text(_title), findsOneWidget);
    expect(find.textContaining('next 56 days'), findsOneWidget);
    expect(find.text('31 January 2027'), findsOneWidget);
    await tester.tap(find.text('I Understand'));
    await tester.pumpAndSettle();
    expect(find.text(_title), findsNothing);
    expect(find.text('1 unit(s) donated'), findsOneWidget);

    await open(tester, _server(resting: true));
    expect(find.text(_title), findsNothing);
  });

  testWidgets('no popup after the rest period', (tester) async {
    await open(tester, _server(resting: false));
    expect(find.text(_title), findsNothing);
  });

  testWidgets('no popup for someone who never donated', (tester) async {
    await open(tester, _server(resting: false, donated: false));
    expect(find.text(_title), findsNothing);
    expect(find.text('No donations yet.'), findsOneWidget);
  });

  testWidgets('history still loads if the cooldown check fails',
      (tester) async {
    await open(tester, _server(resting: true, cooldownFails: true));
    expect(find.text(_title), findsNothing);
    expect(find.text('1 unit(s) donated'), findsOneWidget);
  });
}
