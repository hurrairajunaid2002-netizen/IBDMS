import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/history_screen.dart';
import 'package:ibdms_frontend/services/trust_sync.dart';
import 'package:ibdms_frontend/user_profile_screen.dart';
import 'package:ibdms_frontend/widgets/donor_alert_host.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> trust(int n) {
  const levels = ['New Donor', 'Verified Donor', 'Verified Donor',
      'Established Donor', 'Established Donor', 'Trusted Donor'];
  return {
    'score': n * 20, 'level': levels[n], 'verified_donations': n,
    'next_level': n >= 5 ? null : 'Trusted Donor',
    'donations_to_next': n >= 5 ? null : 5 - n,
  };
}

Map<String, dynamic> profile(int n, {bool enrolled = true}) => {
      'email': 'a@b.c', 'phone_number': '1', 'blood_group': 'O+',
      'donor_profile': enrolled ? {'trust': trust(n)} : null,
    };

void main() {
  setUp(() {
    TrustSync.clear();
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('profile updates instantly when a donation is verified',
      (tester) async {
    var dbTrust = 3;
    await tester.pumpWidget(MaterialApp(
      home: UserProfileScreen(
        token: 't', role: 'Donor', userName: 'Ali Khan',
        loadProfile: () async => profile(dbTrust),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('60%'), findsOneWidget);
    expect(find.text('Established Donor'), findsOneWidget);

    // Donation verified: the server's response / push carries the new score.
    dbTrust = 4;
    TrustSync.publish(trust(4));
    await tester.pump(); // one frame, no logout, refresh or reopen
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('60%'), findsNothing);
    expect(find.text('4 verified donations'), findsOneWidget);
    expect(
        tester
            .widget<LinearProgressIndicator>(
                find.byType(LinearProgressIndicator))
            .value,
        0.8);
  });

  testWidgets('level and bar follow a level-up (4 -> 5 = Trusted Donor, 100%)',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: UserProfileScreen(
          token: 't', role: 'Donor', userName: 'A',
          loadProfile: () async => profile(4)),
    ));
    await tester.pumpAndSettle();
    TrustSync.publish(trust(5));
    await tester.pump();
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Trusted Donor'), findsOneWidget);
    expect(find.text('Highest trust level reached'), findsOneWidget);
  });

  testWidgets('a tab kept alive in the background re-reads the database '
      'when the user returns to it', (tester) async {
    var dbTrust = 2;
    var loads = 0;
    Widget app(bool active) => MaterialApp(
          home: UserProfileScreen(
            token: 't', role: 'Donor', userName: 'A', isActive: active,
            loadProfile: () async { loads++; return profile(dbTrust); },
          ),
        );
    await tester.pumpWidget(app(true));
    await tester.pumpAndSettle();
    expect(find.text('40%'), findsOneWidget);

    await tester.pumpWidget(app(false)); // user switches to another tab
    dbTrust = 5; // donation recorded while away (e.g. missed push)
    await tester.pumpWidget(app(true)); // ... and comes back
    await tester.pumpAndSettle();
    expect(loads, 2);
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('a user who is not an enrolled donor never gets a Trust card',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: UserProfileScreen(
          token: 't', role: 'Recipient', userName: 'A',
          loadProfile: () async => profile(0, enrolled: false)),
    ));
    await tester.pumpAndSettle();
    TrustSync.publish(trust(3));
    await tester.pump();
    expect(find.text('Trust Factor'), findsNothing);
    expect(find.text('60%'), findsNothing);
  });

  testWidgets('history reloads and shows the same new score', (tester) async {
    var n = 3;
    var donorCalls = 0;
    Future<Map<String, dynamic>> fetch(String path) async {
      if (path == '/api/donor/history') {
        donorCalls++;
        return {
          'total_donations': n, 'trust': trust(n),
          'donations': [
            for (var i = n; i >= 1; i--)
              {'donation_id': i, 'units': 1, 'donated_on': '2026-01-0$i',
               'trust_score_after': i * 20, 'counts_towards_trust': true}
          ],
        };
      }
      return {'total_received': 0, 'received': [], 'requests': []};
    }

    await tester.pumpWidget(MaterialApp(
        home: HistoryScreen(token: 't', fetcher: fetch)));
    await tester.pumpAndSettle();
    expect(find.text('60%'), findsOneWidget);
    final before = donorCalls;

    n = 4;
    TrustSync.publish(trust(4));
    await tester.pumpAndSettle();
    expect(donorCalls, before + 1); // exactly one reload, no loop
    expect(find.text('80%'), findsOneWidget);
    expect(find.textContaining('Trust Factor after: 80%'), findsOneWidget);
  });

  test('equal values do not notify; clear forgets the score', () {
    var fired = 0;
    TrustSync.latest.addListener(() => fired++);
    TrustSync.publish(trust(2));
    TrustSync.publish(trust(2));
    expect(fired, 1);
    TrustSync.publish('garbage');
    TrustSync.publish(null);
    expect(TrustSync.latest.value!.score, 40);
    TrustSync.clear();
    expect(TrustSync.latest.value, isNull);
  });

  testWidgets('the real-time push updates the app without any request',
      (tester) async {
    final socket = StreamController<dynamic>.broadcast();
    await tester.pumpWidget(MaterialApp(
      home: DonorAlertHost(
        token: 't',
        transport: _PushTransport(socket),
        onGoToDonate: () {},
        child: const Scaffold(body: Text('home')),
      ),
    ));
    await tester.pump();
    socket.add(jsonEncode({'type': 'trust_updated', 'trust': trust(4)}));
    await tester.pump();
    expect(TrustSync.latest.value!.score, 80);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}

class _PushTransport implements DonorAlertTransport {
  _PushTransport(this.socket);
  final StreamController<dynamic> socket;
  @override
  Stream<dynamic> connect() => socket.stream;
  @override
  Future<Map<String, dynamic>?> fetchFeed() async => {'alerts': []};
  @override
  void keepAlive() {}
  @override
  void close() {}
}
