import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../api_config.dart';

const _red = Color(0xFFB71C1C);
const _redDark = Color(0xFF7F1010);

/// Floating "Ask IBDMS" assistant, used by the mobile app and the website.
///
/// Drop it as the LAST child of a Stack that fills the screen. Visitors who are
/// not signed in (landing page) get project help; signed-in users (token set)
/// also get answers about their own requests, eligibility and history.
class ChatWidgetOverlay extends StatefulWidget {
  final String? token;

  /// Distance kept free below the button (e.g. above a bottom bar / map FAB).
  final double bottomOffset;

  const ChatWidgetOverlay({super.key, this.token, this.bottomOffset = 92});

  @override
  State<ChatWidgetOverlay> createState() => _ChatWidgetOverlayState();
}

class _Msg {
  final String text;
  final bool fromUser;
  const _Msg(this.text, {required this.fromUser});
}

class _ChatWidgetOverlayState extends State<ChatWidgetOverlay> {
  static const _starter = [
    'How do I request blood?',
    'How do I become a donor?',
    'How does donor matching work?',
    'Is my contact number private?',
  ];

  final _input = TextEditingController();
  final _scroll = ScrollController();
  final List<_Msg> _messages = [];
  List<String> _suggestions = _starter;
  bool _open = false;
  bool _busy = false;

  bool get _signedIn => (widget.token ?? '').trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _resetConversation();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _resetConversation() {
    _messages
      ..clear()
      ..add(const _Msg(
        'Hi! 👋 I\'m the **IBDMS assistant**.\n\n'
        'Ask me how to request blood, become a donor, how matching and privacy '
        'work, or about your own requests and donations.',
        fromUser: false,
      ));
    _suggestions = _starter;
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    setState(() {
      _messages.add(_Msg(text, fromUser: true));
      _suggestions = const [];
      _busy = true;
    });
    _scrollToEnd();

    String reply;
    List<String> next = _starter;
    try {
      final headers = Map<String, String>.from(ApiConfig.jsonHeaders);
      if (_signedIn) headers['Authorization'] = 'Bearer ${widget.token!.trim()}';
      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/chatbot/message'),
            headers: headers,
            body: jsonEncode({'message': text}),
          )
          .timeout(const Duration(seconds: 15));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        reply = data['reply']?.toString() ?? 'Sorry, I have no answer for that.';
        final s = data['suggestions'];
        if (s is List && s.isNotEmpty) next = s.map((e) => e.toString()).toList();
      } else {
        reply = 'Sorry, something went wrong (${res.statusCode}). Please try again.';
      }
    } catch (_) {
      reply = 'I could not reach the server. Check your internet connection and try again.';
    }

    if (!mounted) return;
    setState(() {
      _messages.add(_Msg(reply, fromUser: false));
      _suggestions = next;
      _busy = false;
    });
    _scrollToEnd();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 700;
      final panelW = wide ? 400.0 : c.maxWidth - 16;
      final bottom = widget.bottomOffset;
      final maxH = (c.maxHeight - bottom - 80).clamp(280.0, 640.0);

      return Stack(
        children: [
          // Panel
          Positioned(
            right: wide ? 16 : 8,
            bottom: bottom + 64,
            width: panelW,
            height: maxH,
            child: IgnorePointer(
              ignoring: !_open,
              child: AnimatedOpacity(
                opacity: _open ? 1 : 0,
                duration: const Duration(milliseconds: 160),
                child: AnimatedSlide(
                  offset: _open ? Offset.zero : const Offset(0, 0.04),
                  duration: const Duration(milliseconds: 160),
                  child: _buildPanel(),
                ),
              ),
            ),
          ),
          // Launcher button
          Positioned(
            right: wide ? 16 : 12,
            bottom: bottom,
            child: Tooltip(
              message: _open ? 'Close assistant' : 'Ask the IBDMS assistant',
              child: Material(
                color: _red,
                elevation: 6,
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: () => setState(() => _open = !_open),
                  child: SizedBox(
                    width: 56,
                    height: 56,
                    child: Icon(
                      _open ? Icons.close : Icons.chat_bubble_outline,
                      color: Colors.white,
                      size: 26,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    });
  }

  Widget _buildPanel() {
    return Material(
      elevation: 12,
      borderRadius: BorderRadius.circular(18),
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
            decoration: const BoxDecoration(
              gradient: LinearGradient(colors: [_red, _redDark]),
            ),
            child: Row(
              children: [
                const CircleAvatar(
                  radius: 18,
                  backgroundColor: Colors.white,
                  child: Icon(Icons.smart_toy_outlined, color: _red),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('IBDMS Assistant',
                          style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 15)),
                      Text(
                        _signedIn
                            ? 'Signed in · can see your requests'
                            : 'Guest · log in for personal answers',
                        style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.85),
                            fontSize: 11),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'New chat',
                  onPressed: _busy
                      ? null
                      : () => setState(_resetConversation),
                  icon: const Icon(Icons.refresh, color: Colors.white),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => setState(() => _open = false),
                  icon: const Icon(Icons.keyboard_arrow_down,
                      color: Colors.white),
                ),
              ],
            ),
          ),
          // Messages
          Expanded(
            child: Container(
              color: const Color(0xFFF7F7F8),
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                itemCount: _messages.length + (_busy ? 1 : 0),
                itemBuilder: (_, i) {
                  if (i == _messages.length) return _typingBubble();
                  return _bubble(_messages[i]);
                },
              ),
            ),
          ),
          // Suggestions
          if (_suggestions.isNotEmpty && !_busy)
            Container(
              width: double.infinity,
              color: const Color(0xFFF7F7F8),
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in _suggestions.take(4))
                    ActionChip(
                      label: Text(s, style: const TextStyle(fontSize: 12)),
                      onPressed: () => _send(s),
                      backgroundColor: Colors.white,
                      side: BorderSide(color: _red.withValues(alpha: 0.35)),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),
          // Input
          Container(
            padding: const EdgeInsets.fromLTRB(10, 6, 6, 8),
            decoration: BoxDecoration(
              color: Colors.white,
              border: Border(top: BorderSide(color: Colors.grey.shade200)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _input,
                    enabled: !_busy,
                    maxLength: 500,
                    minLines: 1,
                    maxLines: 3,
                    textInputAction: TextInputAction.send,
                    onSubmitted: _send,
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: 'Ask about IBDMS…',
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton.filled(
                  onPressed: _busy ? null : () => _send(_input.text),
                  style: IconButton.styleFrom(backgroundColor: _red),
                  icon: const Icon(Icons.send, size: 18, color: Colors.white),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _typingBubble() => Align(
        alignment: Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.grey.shade200),
          ),
          child: const SizedBox(
            width: 34,
            height: 14,
            child: LinearProgressIndicator(
              color: _red,
              backgroundColor: Color(0xFFEEEEEE),
            ),
          ),
        ),
      );

  Widget _bubble(_Msg m) {
    final user = m.fromUser;
    final style = TextStyle(
      fontSize: 13.5,
      height: 1.4,
      color: user ? Colors.white : Colors.grey.shade900,
    );
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        constraints: const BoxConstraints(maxWidth: 330),
        decoration: BoxDecoration(
          color: user ? _red : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: user ? null : Border.all(color: Colors.grey.shade200),
        ),
        child: SelectableText.rich(
          TextSpan(style: style, children: _markdown(m.text, style)),
        ),
      ),
    );
  }

  /// Minimal markdown: **bold**, *italic*; everything else is plain text.
  List<InlineSpan> _markdown(String text, TextStyle base) {
    final spans = <InlineSpan>[];
    final re = RegExp(r'\*\*(.+?)\*\*|\*(.+?)\*');
    var last = 0;
    for (final m in re.allMatches(text)) {
      if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start)));
      if (m.group(1) != null) {
        spans.add(TextSpan(
            text: m.group(1),
            style: const TextStyle(fontWeight: FontWeight.w800)));
      } else {
        spans.add(TextSpan(
            text: m.group(2),
            style: const TextStyle(fontStyle: FontStyle.italic)));
      }
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return spans;
  }
}
