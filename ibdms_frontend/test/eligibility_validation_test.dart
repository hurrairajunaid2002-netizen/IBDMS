import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/chatbot_screen.dart';
import 'package:ibdms_frontend/utils/eligibility_answers.dart';
import 'package:ibdms_frontend/widgets/donor_eligibility_form.dart';

const _junk = [
  '@', '.', '?', ';', '!!!', '#\$%', '   ', 'abc', 'hello', 'yesterday',
  'nothing', 'yes no', 'no but yes', 'yes?', '@yes', 'no@', '12abc', '-25',
];

void main() {
  test('junk is rejected by every question', () {
    for (final raw in _junk) {
      expect(parseYesNo(raw).isValid, isFalse, reason: 'yes/no: $raw');
      expect(parseWeightKg(raw).isValid, isFalse, reason: 'weight: $raw');
      expect(parseAgeYears(raw).isValid, isFalse, reason: 'age: $raw');
    }
  });

  test('natural yes and no answers are understood', () {
    for (final raw in ['yes', 'YES', ' Yes. ', 'y', 'Yeah!', 'yes, I have']) {
      expect(parseYesNo(raw).value, isTrue, reason: raw);
    }
    for (final raw in ['no', 'No.', 'n', 'nope', 'No, I haven’t', 'never']) {
      expect(parseYesNo(raw).value, isFalse, reason: raw);
    }
    expect(parseYesNo('not sure').error, contains('definite answer'));
  });

  test('weight', () {
    for (final e in {
      '68': 68.0, '68kg': 68.0, '68.5 kg': 68.5, '68,5': 68.5,
      'I weigh 70 kilograms': 70.0, '49.9': 49.9, '25': 25.0, '250': 250.0,
    }.entries) {
      expect(parseWeightKg(e.key).value, e.value, reason: e.key);
    }
    for (final raw in ['0', '5', '24.9', '251', '999', '150 lbs', '6 8']) {
      expect(parseWeightKg(raw).isValid, isFalse, reason: raw);
    }
  });

  test('age', () {
    for (final e in {
      '25': 25, '17': 17, '49': 49, '50': 50, '25 years': 25,
      'I am 30 years old': 30, "I'm 22": 22, '33 yrs': 33,
    }.entries) {
      expect(parseAgeYears(e.key).value, e.value, reason: e.key);
    }
    for (final raw in ['0', '5', '121', '500', '25.5', '2 5', 'twenty']) {
      expect(parseAgeYears(raw).isValid, isFalse, reason: raw);
    }
  });

  group('chatbot', () {
    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const MaterialApp(home: ChatbotScreen(token: 't')));
      await tester.tap(find.text('Start Eligibility Check'));
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> say(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.testTextInput.receiveAction(TextInputAction.send);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    void onStep(int n) =>
        expect(find.text('Eligibility Check — Step $n of 5'), findsOneWidget);

    testWidgets('stays on each question until the answer is valid',
        (tester) async {
      await open(tester);
      for (final (step, bad, good) in [
        (1, '@', 'no'),
        (2, 'heavy', '68 kg'),
        (3, '-25', '25'),
        (4, ';', 'No'),
        (5, '?', 'no'),
      ]) {
        onStep(step);
        await say(tester, bad);
        onStep(step);
        await say(tester, good);
      }
      expect(find.textContaining('appear eligible', findRichText: true),
          findsOneWidget);
    });

    testWidgets('existing limits still end the check', (tester) async {
      await open(tester);
      await say(tester, 'no');
      await say(tester, '70');
      await say(tester, '50');
      expect(find.textContaining('18–49 years', findRichText: true),
          findsWidgets);
      expect(find.textContaining('Step '), findsNothing);
    });

    testWidgets('a recent donation still means waiting 56 days',
        (tester) async {
      await open(tester);
      await say(tester, 'yes');
      expect(find.textContaining('at least 56 days', findRichText: true),
          findsOneWidget);
    });

    testWidgets('cancel leaves without a result', (tester) async {
      await open(tester);
      await say(tester, 'cancel');
      expect(find.textContaining('check cancelled', findRichText: true),
          findsOneWidget);
      expect(find.text('Start Eligibility Check'), findsOneWidget);
    });
  });

  testWidgets('enrolment form guesses nothing', (tester) async {
    tester.view.physicalSize = const Size(800, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: DonorEligibilityForm())));
    expect(find.text('65'), findsNothing);
    await tester.tap(find.text('Confirm Eligibility & Enrol'));
    await tester.pump();
    expect(find.text('Please select your blood group.'), findsOneWidget);
  });
}
