import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibdms_frontend/chatbot_screen.dart';
import 'package:ibdms_frontend/widgets/chat_markdown.dart';

void main() {
  testWidgets('headings, lists and bold are formatted, not shown as symbols',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: ChatMarkdown(
            '### Title\n- **Red** cells\n2. Second step\n_Source: WHO._'),
      ),
    ));
    for (final shown in ['Title', 'Red cells', 'Second step', 'Source: WHO.']) {
      expect(find.text(shown, findRichText: true), findsOneWidget);
    }
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('###', findRichText: true), findsNothing);
  });

  testWidgets('chat screen fits a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        const MaterialApp(home: ChatbotScreen(token: 't', embedInShell: true)));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('New chat'), findsOneWidget);
    expect(find.byTooltip('Delete chat history'), findsOneWidget);
  });
}
