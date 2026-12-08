import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/widgets/match_decision_card.dart';
import 'package:ibdms_frontend/widgets/trust_factor.dart';

Map<String, dynamic> _trust(int n) {
  const levels = {
    0: 'New Donor', 1: 'Verified Donor', 2: 'Verified Donor',
    3: 'Established Donor', 4: 'Established Donor', 5: 'Trusted Donor',
  };
  final next = {0: ['Verified Donor', 1], 1: ['Established Donor', 2],
      2: ['Established Donor', 1], 3: ['Trusted Donor', 2],
      4: ['Trusted Donor', 1]}[n];
  return {
    'score': n * 20, 'level': levels[n], 'verified_donations': n,
    'next_level': next?[0], 'donations_to_next': next?[1],
  };
}

Widget _wrap(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  test('parses the server payload and tolerates missing data', () {
    final t = TrustFactor.fromJson(_trust(4))!;
    expect((t.score, t.level, t.verifiedDonations),
        (80, 'Established Donor', 4));
    expect(t.nextStepLabel,
        '1 more verified donation to reach Trusted Donor');
    expect(TrustFactor.fromJson(null), isNull);
    expect(TrustFactor.fromJson('x'), isNull);
    expect(TrustFactor.fromJson({'score': 250})!.score, 100); // clamped
  });

  test('top level has no next step; singular/plural wording', () {
    expect(TrustFactor.fromJson(_trust(5))!.nextStepLabel,
        'Highest trust level reached');
    expect(TrustFactor.fromJson(_trust(1))!.donationsLabel, '1 verified donation');
    expect(TrustFactor.fromJson(_trust(3))!.donationsLabel, '3 verified donations');
  });

  testWidgets('card shows percentage, level, bar, count and next step',
      (tester) async {
    await tester.pumpWidget(_wrap(TrustFactorCard(
        trust: TrustFactor.fromJson(_trust(4))!)));
    expect(find.text('80%'), findsOneWidget);
    expect(find.text('Established Donor'), findsOneWidget);
    expect(find.text('4 verified donations'), findsOneWidget);
    expect(find.text('1 more verified donation to reach Trusted Donor'),
        findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator));
    expect(bar.value, 0.8);
  });

  testWidgets('new donor is neutral, not an error state', (tester) async {
    await tester.pumpWidget(_wrap(TrustFactorCard(
        trust: TrustFactor.fromJson(_trust(0))!)));
    expect(find.text('0%'), findsOneWidget);
    expect(find.text('New Donor'), findsOneWidget);
    expect(find.text('0 verified donations'), findsOneWidget);
    expect(TrustFactor.fromJson(_trust(0))!.color, isNot(const Color(0xFFB71C1C)));
  });

  testWidgets('info button explains the calculation', (tester) async {
    await tester.pumpWidget(_wrap(TrustFactorCard(
        trust: TrustFactor.fromJson(_trust(2))!)));
    await tester.tap(find.byTooltip('How is this calculated?'));
    await tester.pumpAndSettle();
    expect(find.text('How the Trust Factor works'), findsOneWidget);
    expect(find.textContaining('does not decide who may donate'), findsOneWidget);
  });

  testWidgets('recipient sees trust only after the donor accepted',
      (tester) async {
    Map<String, dynamic> match(String status) => {
          'match_id': 1, 'donor_alias': 'Ali K.', 'blood_group': 'A+',
          'distance_km': 0.4, 'status': status, 'trust': _trust(4),
        };
    await tester.pumpWidget(_wrap(MatchDecisionCard(match: match('FOUND'))));
    expect(find.text('Donor Trust Factor'), findsNothing);

    await tester.pumpWidget(_wrap(MatchDecisionCard(match: match('ACCEPTED'))));
    expect(find.text('Donor Trust Factor'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);
  });

  testWidgets('compact bar fits a narrow donor card', (tester) async {
    await tester.pumpWidget(_wrap(SizedBox(
        width: 150,
        child: TrustFactorBar(trust: TrustFactor.fromJson(_trust(4))!))));
    expect(tester.takeException(), isNull);
    expect(find.text('80%'), findsOneWidget);
  });
}
