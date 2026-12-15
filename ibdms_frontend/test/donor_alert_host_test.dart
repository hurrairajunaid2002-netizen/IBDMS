import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/widgets/donor_alert_host.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTransport implements DonorAlertTransport {
  final socket = StreamController<dynamic>.broadcast();
  List<Map<String, dynamic>> feed = [];

  @override
  Stream<dynamic> connect() => socket.stream;

  @override
  Future<Map<String, dynamic>?> fetchFeed() async => {'alerts': feed};

  @override
  void keepAlive() {}

  @override
  void close() {}

  void push(int matchId) {
    final alert = {
      'alert_type': 'donor_match',
      'status': 'FOUND',
      'match_id': matchId,
      'blood_group': 'O-',
      'distance_km': 1.2,
      'respond_seconds_left': 300,
    };
    feed = [...feed, alert];
    socket.add(jsonEncode({
      'type': 'donor_match',
      'status': 'FOUND',
      'match_id': matchId,
      'blood_group': 'O-',
      'distance_km': 1.2,
      'match_data': {'respond_seconds_left': 300},
    }));
  }
}

const _title = 'Someone needs blood!';

void main() {
  late _FakeTransport transport;
  var opened = 0;

  // The card slides in, so let its first frame build before advancing time.
  // (pumpAndSettle cannot be used: the heart-beat animation never stops.)
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 600));
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget app(bool donorMode) => MaterialApp(
        home: DonorAlertHost(
          token: 't',
          donorMode: donorMode,
          transport: transport,
          onGoToDonate: () => opened++,
          child: const Scaffold(body: Text('home')),
        ),
      );

  testWidgets('recipient mode never shows the donor popup; donor mode does',
      (tester) async {
    transport = _FakeTransport();
    opened = 0;
    await tester.pumpWidget(app(false));
    await settle(tester);
    transport.push(1);
    await settle(tester);
    await tester.pump(const Duration(seconds: 6)); // a poll cycle too
    await settle(tester);
    expect(find.text(_title), findsNothing);

    // Switching to Donor mode while the invitation is still open reveals it.
    await tester.pumpWidget(app(true));
    await settle(tester);
    expect(find.text(_title), findsOneWidget);

    // Switching back to Recipient mode removes the popup again.
    await tester.pumpWidget(app(false));
    await settle(tester);
    expect(find.text(_title), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets(
      'Later hides that request for good (modes, restarts) but new ones still pop up',
      (tester) async {
    transport = _FakeTransport();
    opened = 0;
    await tester.pumpWidget(app(true));
    await settle(tester);
    transport.push(1);
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    await tester.tap(find.text('Later'));
    await settle(tester);
    expect(find.text(_title), findsNothing);

    // Mode switch away and back: request 1 must stay hidden.
    await tester.pumpWidget(app(false));
    await settle(tester);
    await tester.pumpWidget(app(true));
    await settle(tester);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.text(_title), findsNothing);

    // App restart (host rebuilt from scratch, same stored data), feed still
    // lists request 1 as open: still hidden.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await tester.pumpWidget(app(true));
    await settle(tester);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.text(_title), findsNothing);

    // A brand-new request still alerts.
    transport.push(2);
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  Future<void> start(WidgetTester tester, {bool enabled = true}) async {
    transport = _FakeTransport();
    opened = 0;
    await tester.pumpWidget(MaterialApp(
      home: DonorAlertHost(
        token: 't',
        enabled: enabled,
        transport: transport,
        onGoToDonate: () => opened++,
        child: const Scaffold(body: Text('home')),
      ),
    ));
    await settle(tester);
  }

  // Unmounts the host so its timers are cancelled.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('pushed request shows the popup immediately', (tester) async {
    await start(tester);
    expect(find.text(_title), findsNothing);
    transport.push(1);
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    expect(find.text('Your help could save a life.'), findsOneWidget);
    expect(find.textContaining('O- blood requested'), findsOneWidget);
    await finish(tester);
  });

  testWidgets('Go to Donate closes open screens and opens alerts',
      (tester) async {
    await start(tester);
    Navigator.of(tester.element(find.text('home'))).push(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('other screen'))));
    await settle(tester);
    transport.push(1);
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    await tester.tap(find.text('Go to Donate'));
    await settle(tester);
    expect(opened, 1);
    expect(find.text('other screen'), findsNothing);
    expect(find.text(_title), findsNothing);
    await finish(tester);
  });

  testWidgets('Later dismisses and the same request does not return',
      (tester) async {
    await start(tester);
    transport.push(1);
    await settle(tester);
    await tester.tap(find.text('Later'));
    await settle(tester);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.text(_title), findsNothing);
    expect(opened, 0);
    await finish(tester);
  });

  testWidgets('polling alone delivers the alert if the socket is silent',
      (tester) async {
    await start(tester);
    transport.feed = [
      {
        'alert_type': 'donor_match',
        'status': 'FOUND',
        'match_id': 7,
        'blood_group': 'A+',
        'respond_seconds_left': 100,
      }
    ];
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text(_title), findsOneWidget);
    // The request is filled by someone else: the popup withdraws itself.
    transport.feed = [];
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.text(_title), findsNothing);
    await finish(tester);
  });

  testWidgets('no popup before a role has been chosen', (tester) async {
    await start(tester, enabled: false);
    transport.push(1);
    await settle(tester);
    expect(find.text(_title), findsNothing);
    await finish(tester);
  });

  const success = 'Blood Donated Successfully!';
  final done = jsonEncode(
      {'type': 'donation_completed', 'match_id': 9, 'message': 'Confirmed.'});

  testWidgets('recipient sees the success animation on any screen, once',
      (tester) async {
    await start(tester);
    Navigator.of(tester.element(find.text('home'))).push(MaterialPageRoute(
        builder: (_) => const Scaffold(body: Text('code sheet'))));
    await settle(tester);
    transport.socket.add(done);
    transport.socket.add(done);
    await settle(tester);
    expect(find.text(success), findsOneWidget);
    expect(find.text('Confirmed.'), findsOneWidget);
    await tester.tap(find.text('View History'));
    await settle(tester);
    expect(find.text(success), findsNothing);
    expect(find.text('code sheet'), findsNothing);
    await finish(tester);

    // A restarted app does not celebrate the same donation again.
    await start(tester);
    transport.socket.add(done);
    await settle(tester);
    expect(find.text(success), findsNothing);
    await finish(tester);
  });

  testWidgets('success animation also arrives through polling', (tester) async {
    await start(tester);
    transport.feed = [
      {'alert_type': 'donation_completed', 'match_id': 11, 'message': 'Done.'}
    ];
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text(success), findsOneWidget);
    await finish(tester);
  });
}
