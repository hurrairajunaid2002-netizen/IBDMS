import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'api_config.dart';
import 'utils/eligibility_answers.dart';
import 'widgets/chat_markdown.dart';

/// AI Health Chatbot
/// — 5-step guided eligibility assessment (state machine, runs offline)
/// — Free-text Q&A forwarded to the backend FAQ engine (25-topic coverage)
/// — Quick-reply suggestion chips for common topics
class ChatbotScreen extends StatefulWidget {
  final String token;
  final bool embedInShell;

  const ChatbotScreen({
    super.key,
    required this.token,
    this.embedInShell = false,
  });

  @override
  State<ChatbotScreen> createState() => _ChatbotScreenState();
}

class _ChatbotScreenState extends State<ChatbotScreen> {
  final ScrollController _scroll = ScrollController();
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  final List<_ChatMessage> _messages = [];
  bool _botTyping = false;

  // ── Eligibility assessment state machine ──────────────────────────────────
  int _step = 0;
  bool _assessmentActive = false;
  final Map<String, dynamic> _answers = {};
  bool _nextQuestionPending = false;
  int _assessmentRun = 0; // changes whenever a check starts or is abandoned
  static const int _totalSteps = 5;

  // ── Quick-reply chips shown in idle mode ──────────────────────────────────
  // A mix of how-to-use-IBDMS topics and health/eligibility topics, so the
  // assistant is useful for both using the app and donation questions.
  static const _quickReplies = [
    ('How do I request blood?', Icons.emergency_outlined),
    ('How do I become a donor?', Icons.volunteer_activism_outlined),
    ('How does donor matching work?', Icons.hub_outlined),
    ('Is my contact number private?', Icons.lock_outline),
    ('Show my request status', Icons.assignment_outlined),
    ('When can I donate again?', Icons.event_available_outlined),
    ('How often can I donate?', Icons.schedule),
    ('Blood type compatibility', Icons.bloodtype_outlined),
    ('What are the eligibility criteria?', Icons.checklist_outlined),
    ('Medication & drug deferral', Icons.medication_outlined),
    ('Post-donation care', Icons.healing_outlined),
    ('COVID-19 & vaccination', Icons.vaccines_outlined),
  ];

  @override
  void initState() {
    super.initState();
    _showWelcome();
    _loadHistory();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  String? _name;
  List<String> _suggestions = [];
  int _chatRun = 0; // a reply for a chat that was left is dropped

  void _showWelcome() {
    _messages.clear();
    _addBot(_welcomeText(), isIntro: true);
  }

  String _welcomeText() =>
      '### Hello${_name == null ? '' : ', $_name'}. How can I help you today?\n'
      'I am your **IBDMS Assistant**. I can help with:\n'
      '- Requesting blood or becoming a donor\n'
      '- Your requests, alerts and donation history\n'
      '- Blood donation and eligibility questions\n\n'
      'Ask a question, choose a topic below, or start the guided '
      '**Eligibility Check**.';

  /// Fetches the user's name and any chat still in progress.
  Future<void> _loadHistory() async {
    final run = _chatRun;
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/chatbot/history'),
              headers: ApiConfig.authHeaders(widget.token))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return;
      final data = json.decode(res.body) as Map<String, dynamic>;
      // Do not overwrite anything the user has done in the meantime.
      if (!mounted || run != _chatRun || _messages.length != 1) return;
      setState(() {
        _name = data['name']?.toString();
        _messages[0] =
            _ChatMessage(text: _welcomeText(), isUser: false, isIntro: true);
        for (final m in (data['messages'] as List? ?? [])) {
          _messages.add(_ChatMessage(
              text: m['content'].toString(), isUser: m['role'] == 'user'));
        }
      });
      if (_messages.length > 1) _scrollToBottom();
    } catch (_) {
      // Offline: the chat still works, starting empty.
    }
  }

  /// Starts a new chat; the assistant no longer refers to the old one.
  void _resetConversation() {
    _chatRun++;
    setState(() {
      _assessmentActive = false;
      _step = 0;
      _answers.clear();
      _assessmentRun++;
      _nextQuestionPending = false;
      _botTyping = false;
      _suggestions = [];
      _showWelcome();
    });
    _send('POST', 'new');
  }

  Future<bool> _send(String method, String path) async {
    try {
      final uri = Uri.parse('${ApiConfig.baseUrl}/api/chatbot/$path');
      final headers = ApiConfig.authHeaders(widget.token);
      final res = await (method == 'DELETE'
              ? http.delete(uri, headers: headers)
              : http.post(uri, headers: headers))
          .timeout(const Duration(seconds: 8));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Asks first, unless there is nothing on screen to lose.
  Future<void> _confirmNewChat() async {
    if (_messages.length <= 1 && !_assessmentActive) {
      _resetConversation();
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Start a new chat?'),
        content: const Text(
            'This chat will be closed. You cannot open it again.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('New chat')),
        ],
      ),
    );
    if (confirmed == true && mounted) _resetConversation();
  }

  Future<void> _deleteHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete chat?'),
        content: const Text(
            'This chat will be deleted forever.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final ok = await _send('DELETE', 'history');
    if (!mounted) return;
    if (ok) _resetConversation();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'Chat deleted.'
            : 'Could not delete the chat. Please try again.')));
  }

  // ── Message helpers ───────────────────────────────────────────────────────

  void _addBot(String text, {bool isIntro = false}) {
    setState(() => _messages.add(
        _ChatMessage(text: text, isUser: false, isIntro: isIntro)));
    _scrollToBottom();
  }

  void _addUser(String text) {
    setState(
        () => _messages.add(_ChatMessage(text: text, isUser: true)));
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOut);
      }
    });
  }

  // ── Assessment state machine ──────────────────────────────────────────────

  void _startAssessment() {
    _inputFocus.unfocus();
    setState(() {
      _assessmentActive = true;
      _step = 1;
      _answers.clear();
      _assessmentRun++;
      _nextQuestionPending = false;
    });
    _addBot(_questionForStep(1));
  }

  String _questionForStep(int s) => switch (s) {
        1 => 'Have you **donated blood in the last 56 days**?\n' 'This means a normal blood donation, not only platelets or plasma.\n'
            '_(Reply: yes / no)_',
        2 => 'What is your current **weight in kg**?\n'
            '_(Type a number, e.g. 68)_',
        3 => 'How old are you? _(Enter your age in years)_',
        4 => 'In the past **7 days**, have you had any of the following?\n'
            '• Fever   • Cold / Flu   • Active infection\n'
            '_(Reply: yes / no)_',
        5 => 'Have you had **major surgery** or received a **blood transfusion** '
            'in the last 12 months?\n_(Reply: yes / no)_',
        _ => '',
      };

  Future<void> _handleUserInput(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) return;
    // Wait for the next question to appear before taking another answer.
    if (_assessmentActive && _nextQuestionPending) return;
    // One question at a time, so replies stay in order.
    if (_botTyping) return;
    _input.clear();
    _addUser(text);

    if (_assessmentActive) {
      _processAnswer(text);
    } else {
      await _queryBackend(text);
    }
  }

  void _processAnswer(String answer) async {
    if (isCancelRequest(answer)) {
      setState(() {
        _assessmentActive = false;
        _step = 0;
        _answers.clear();
      });
      _addBot('Eligibility check cancelled. No result was recorded. Tap '
          '**Start Eligibility Check** whenever you are ready.');
      return;
    }

    switch (_step) {
      case 1:
        final reply = parseYesNo(answer);
        if (!reply.isValid) return _askAgain(reply.error!);
        _answers['donated_recently'] = reply.value;
        if (_answers['donated_recently'] as bool) {
          _finishWithResult(
            eligible: false,
            reason: '⛔  You need to wait at least **56 days** (8 weeks) '
                'between normal blood donations.\n\n'
                'Your haemoglobin and iron stores need that time to fully '
                'replenish. Please check back once the cooling period has passed.',
          );
          return;
        }

      case 2:
        final reply = parseWeightKg(answer);
        if (!reply.isValid) return _askAgain(reply.error!);
        final w = reply.value!;
        _answers['weight_kg'] = w;
        if (w < 50) {
          _finishWithResult(
            eligible: false,
            reason: '⛔  The minimum donor weight is **50 kg**.\n\n'
                'Your current weight (${w.toStringAsFixed(1)} kg) '
                'is below the threshold required to safely tolerate the blood '
                'drawn. Focus on a nutritious diet and try again when you reach 50 kg.',
          );
          return;
        }

      case 3:
        final reply = parseAgeYears(answer);
        if (!reply.isValid) return _askAgain(reply.error!);
        final age = reply.value!;
        _answers['age'] = age;
        if (age < 18 || age >= 50) {
          _finishWithResult(
            eligible: false,
            reason: '⛔  The eligible donor age range is **18–49 years**.\n\n'
                'Your age ($age years) is outside the accepted range. '
                'Anyone aged 50 or above cannot donate, but can still request '
                'blood.',
          );
          return;
        }

      case 4:
        final reply = parseYesNo(answer);
        if (!reply.isValid) return _askAgain(reply.error!);
        _answers['illness_recent'] = reply.value;
        if (_answers['illness_recent'] as bool) {
          _finishWithResult(
            eligible: false,
            reason: '⛔  Active illness (fever, cold, infection) disqualifies '
                'donation.\n\n'
                'Donating while ill puts both you and the recipient at risk. '
                'Please recover fully and wait at least **7 days** after all '
                'symptoms have completely cleared before donating.',
          );
          return;
        }

      case 5:
        final reply = parseYesNo(answer);
        if (!reply.isValid) return _askAgain(reply.error!);
        _answers['surgery_recent'] = reply.value;
        if (_answers['surgery_recent'] as bool) {
          _finishWithResult(
            eligible: false,
            reason: '⛔  Recent surgery or a blood transfusion within the '
                'last 12 months requires medical clearance before donation.\n\n'
                'This deferral protects against potential bloodborne infection '
                'transmission. Please consult your physician and revisit after '
                'the 12-month period.',
          );
          return;
        }
    }

    if (_step < _totalSteps) {
      final run = _assessmentRun;
      setState(() {
        _step++;
        _nextQuestionPending = true;
      });
      await Future.delayed(const Duration(milliseconds: 350));
      if (!mounted || run != _assessmentRun) return;
      _nextQuestionPending = false;
      _addBot(_questionForStep(_step));
    } else {
      _finishWithResult(eligible: true);
    }
  }

  /// Stays on the current question until it gets a usable answer.
  void _askAgain(String reason) {
    _addBot('$reason\n\n${_questionForStep(_step)}\n\n'
        '_Type **cancel** to leave the eligibility check._');
  }

  void _finishWithResult({required bool eligible, String? reason}) {
    setState(() {
      _assessmentActive = false;
      _step = 0;
    });
    if (eligible) {
      _addBot(
        '✅  **You appear eligible to donate blood!**\n\n'
        'Summary of your responses:\n'
        '• No donation in the past 56 days ✓\n'
        '• Weight ≥ 50 kg ✓\n'
        '• Age within 18–49 years ✓\n'
        '• No active illness in the past 7 days ✓\n'
        '• No major surgery or transfusion in the past 12 months ✓\n\n'
        '**Next step:** Visit a certified blood bank for official medical '
        'screening, haemoglobin test, and blood pressure check before donation.\n\n'
        '_Remember: Drink plenty of water and eat a healthy meal before you go!_ 🩸',
      );
    } else {
      _addBot('$reason\n\nFeel free to ask another question or tap '
          '**Start Eligibility Check** to reassess when you are ready.');
    }
  }

  // ── Backend FAQ query ─────────────────────────────────────────────────────

  Future<void> _queryBackend(String message) async {
    setState(() => _botTyping = true);
    final run = _chatRun;
    void reply(String text) {
      if (mounted && run == _chatRun) _addBot(text);
    }

    try {
      // The server keeps this user's chat memory, so only the new message is
      // sent. Eligibility Check answers never leave the device.
      final res = await http
          .post(
            Uri.parse('${ApiConfig.baseUrl}/api/chatbot/message'),
            headers: ApiConfig.authHeaders(widget.token),
            body: json.encode({'message': message}),
          )
          // Worst case the backend tries a primary LLM call then a fallback
          // model call (up to ~12s each) before giving up, so this must
          // comfortably exceed that.
          .timeout(const Duration(seconds: 30));
      if (!mounted || run != _chatRun) return;
      if (res.statusCode == 200) {
        final data = json.decode(res.body);
        _suggestions = (data['suggestions'] as List? ?? [])
            .map((e) => e.toString())
            .toList();
        reply(data['reply']?.toString() ?? 'No response from server.');
      } else {
        reply('Something went wrong on our side. Please try again.');
      }
    } catch (_) {
      reply('I could not reach the server. Please check your connection and '
          'try again.\n\n'
          '_The guided Eligibility Check still works offline._');
    } finally {
      if (mounted && run == _chatRun) setState(() => _botTyping = false);
    }
  }

  double get _progress =>
      _assessmentActive ? (_step - 1) / _totalSteps : 0;

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF4F6F9),
      appBar: widget.embedInShell
          ? null
          : AppBar(
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: Colors.white.withAlpha(40),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.smart_toy_outlined,
                        size: 18, color: Colors.white),
                  ),
                  const SizedBox(width: 8),
                  const Text('AI Health Assistant'),
                ],
              ),
              actions: _headerActions(),
            ),
      body: Column(
        children: [
          if (widget.embedInShell) _buildWebHeader(),
          // Assessment progress bar
          if (_assessmentActive) _buildProgressBar(),

          // Message list, kept to a readable column on wide screens
          Expanded(
            child: LayoutBuilder(builder: (_, box) => ListView.builder(
              controller: _scroll,
              padding: EdgeInsets.fromLTRB(
                  box.maxWidth > 784 ? (box.maxWidth - 760) / 2 : 12,
                  14,
                  box.maxWidth > 784 ? (box.maxWidth - 760) / 2 : 12,
                  4),
              itemCount: _messages.length + (_botTyping ? 1 : 0),
              itemBuilder: (_, i) {
                if (_botTyping && i == _messages.length) {
                  return _buildTypingIndicator();
                }
                return _buildBubble(_messages[i]);
              },
            )),
          ),

          if (widget.embedInShell)
            _buildWebComposer()
          else ...[
            // Quick-reply chips (idle mode only)
            if (!_assessmentActive && !_botTyping)
              _buildQuickReplies(),

            // Start eligibility button
            if (!_assessmentActive)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                child: OutlinedButton.icon(
                  onPressed: _startAssessment,
                  icon: const Icon(Icons.checklist_outlined,
                      color: Color(0xFFB71C1C), size: 18),
                  label: const Text('Start Eligibility Check',
                      style: TextStyle(
                          color: Color(0xFFB71C1C),
                          fontWeight: FontWeight.w600)),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(44),
                    side: const BorderSide(color: Color(0xFFB71C1C)),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ),

            // Input bar
            _buildInputBar(),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Eligibility Check — Step $_step of $_totalSteps',
                style: const TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600),
              ),
              Text(
                '${(_progress * 100).toInt()}% complete',
                style:
                    TextStyle(fontSize: 11, color: Colors.grey[500]),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _progress,
              minHeight: 6,
              backgroundColor: Colors.grey[200],
              color: const Color(0xFFB71C1C),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _headerActions() => [
        IconButton(
          tooltip: 'New chat',
          icon: const Icon(Icons.add_comment_outlined, color: Colors.white),
          onPressed: _confirmNewChat,
        ),
        IconButton(
          tooltip: 'Delete chat',
          icon: const Icon(Icons.delete_outline, color: Colors.white),
          onPressed: _deleteHistory,
        ),
      ];

  /// Follow-ups suggested by the last reply, or the common topics.
  Widget _buildQuickReplies() {
    final topics = {for (final (label, icon) in _quickReplies) label: icon};
    final labels =
        _suggestions.isEmpty ? topics.keys.toList() : _suggestions;
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: SizedBox(
        height: 36,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: labels.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) => ActionChip(
            label: Text(labels[i], style: const TextStyle(fontSize: 12)),
            onPressed: () {
              _addUser(labels[i]);
              _queryBackend(labels[i]);
            },
            backgroundColor: Colors.white,
            side: const BorderSide(color: Color(0xFFE2E8F0)),
            shape: const StadiumBorder(),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
      ),
    );
  }

  Widget _buildInputBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 12),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _input,
              focusNode: _inputFocus,
              decoration: InputDecoration(
                hintText: _assessmentActive
                    ? 'Type your answer (yes / no / number)…'
                    : 'Message IBDMS Assistant…',
                hintStyle:
                    TextStyle(fontSize: 13, color: Colors.grey[400]),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: Colors.grey[300]!),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide: BorderSide(color: Colors.grey[300]!),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(24),
                  borderSide:
                      const BorderSide(color: Color(0xFFB71C1C)),
                ),
                contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
                isDense: true,
              ),
              textInputAction: TextInputAction.send,
              onSubmitted: _handleUserInput,
              maxLines: null,
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: const Color(0xFFB71C1C),
            borderRadius: BorderRadius.circular(24),
            child: InkWell(
              borderRadius: BorderRadius.circular(24),
              onTap: () => _handleUserInput(_input.text),
              child: const Padding(
                padding: EdgeInsets.all(10),
                child:
                    Icon(Icons.send, color: Colors.white, size: 20),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ── Website layout ────────────────────────────────────────────────────────

  static const _webColumn = 760.0;

  /// Clean white title row with the chat actions on the right.
  Widget _buildWebHeader() {
    return LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 560;
      return Container(
        padding: EdgeInsets.symmetric(
            horizontal: narrow ? 14 : 24, vertical: 12),
        decoration: const BoxDecoration(
          color: Colors.white,
          border: Border(bottom: BorderSide(color: Color(0xFFE2E8F0))),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFFB71C1C),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.smart_toy_outlined,
                  size: 22, color: Colors.white),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('AI Health Assistant',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0F172A))),
                  SizedBox(height: 2),
                  Text('Ask about donation, your requests and eligibility',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (narrow) ...[
              IconButton.outlined(
                tooltip: 'New chat',
                onPressed: _confirmNewChat,
                icon: const Icon(Icons.add_comment_outlined, size: 18),
              ),
              const SizedBox(width: 4),
              IconButton.outlined(
                tooltip: 'Delete chat',
                onPressed: _deleteHistory,
                icon: const Icon(Icons.delete_outline, size: 18),
              ),
            ] else ...[
              OutlinedButton.icon(
                onPressed: _confirmNewChat,
                icon: const Icon(Icons.add_comment_outlined, size: 17),
                label: const Text('New chat'),
                style: _webHeaderButton(),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _deleteHistory,
                icon: const Icon(Icons.delete_outline, size: 17),
                label: const Text('Clear'),
                style: _webHeaderButton(),
              ),
            ],
          ],
        ),
      );
    });
  }

  ButtonStyle _webHeaderButton() => OutlinedButton.styleFrom(
        foregroundColor: const Color(0xFF334155),
        side: const BorderSide(color: Color(0xFFE2E8F0)),
        minimumSize: const Size(0, 38),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      );

  /// Suggestions, the eligibility check and the message box, in one column
  /// that lines up with the conversation above it.
  Widget _buildWebComposer() {
    final topics = {for (final (label, icon) in _quickReplies) label: icon};
    final labels = (_suggestions.isEmpty ? topics.keys.toList() : _suggestions)
        .take(MediaQuery.sizeOf(context).width < 700 ? 3 : 4)
        .toList();
    final showChips = !_assessmentActive && !_botTyping;
    return Container(
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _webColumn),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showChips || !_assessmentActive) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (!_assessmentActive)
                      ActionChip(
                        avatar: const Icon(Icons.checklist_outlined,
                            size: 16, color: Color(0xFFB71C1C)),
                        label: const Text('Start eligibility check',
                            style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFFB71C1C))),
                        onPressed: _startAssessment,
                        backgroundColor: const Color(0xFFFEF2F2),
                        side: const BorderSide(color: Color(0xFFFECACA)),
                        shape: const StadiumBorder(),
                      ),
                    if (showChips)
                      for (final l in labels)
                        ActionChip(
                          label: Text(l, style: const TextStyle(fontSize: 12.5)),
                          onPressed: () {
                            _addUser(l);
                            _queryBackend(l);
                          },
                          backgroundColor: Colors.white,
                          side: const BorderSide(color: Color(0xFFE2E8F0)),
                          shape: const StadiumBorder(),
                        ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              _buildWebInput(),
              const SizedBox(height: 8),
              const Text(
                'IBDMS Assistant shares general information, not medical advice.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWebInput() {
    OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: c, width: w),
        );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: TextField(
            controller: _input,
            focusNode: _inputFocus,
            style: const TextStyle(fontSize: 14.5, color: Color(0xFF0F172A)),
            decoration: InputDecoration(
              hintText: _assessmentActive
                  ? 'Type your answer (yes / no / number)…'
                  : 'Message IBDMS Assistant…',
              hintStyle:
                  const TextStyle(fontSize: 14, color: Color(0xFF94A3B8)),
              filled: true,
              fillColor: const Color(0xFFF8FAFC),
              border: border(const Color(0xFFE2E8F0)),
              enabledBorder: border(const Color(0xFFE2E8F0)),
              focusedBorder: border(const Color(0xFFB71C1C), 1.6),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              isDense: true,
            ),
            textInputAction: TextInputAction.send,
            onSubmitted: _handleUserInput,
            maxLines: null,
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 48,
          height: 48,
          child: IconButton.filled(
            tooltip: 'Send',
            onPressed: () => _handleUserInput(_input.text),
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFFB71C1C),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            icon: const Icon(Icons.send_rounded, size: 20),
          ),
        ),
      ],
    );
  }

  // ── Messages ──────────────────────────────────────────────────────────────

  Widget _avatar() => Container(
        width: 30,
        height: 30,
        margin: const EdgeInsets.only(right: 10),
        decoration: const BoxDecoration(
            color: Color(0xFFB71C1C), shape: BoxShape.circle),
        child: const Icon(Icons.smart_toy_outlined,
            size: 17, color: Colors.white),
      );

  Widget _buildBubble(_ChatMessage msg) {
    if (msg.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(left: 48, bottom: 14),
          constraints: const BoxConstraints(maxWidth: 520),
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
          decoration: const BoxDecoration(
            color: Color(0xFFB71C1C),
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomLeft: Radius.circular(18),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Text(msg.text,
              style: const TextStyle(
                  color: Colors.white, fontSize: 14, height: 1.45)),
        ),
      );
    }
    final web = widget.embedInShell;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _avatar(),
          // Website: a reply is a comfortable reading width, not full width.
          Flexible(
            fit: web ? FlexFit.loose : FlexFit.tight,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                  maxWidth: web ? 680 : double.infinity),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _botBubbleBody(msg, web),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _botBubbleBody(_ChatMessage msg, bool web) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: web ? null : double.infinity,
          padding: EdgeInsets.all(web ? 16 : 14),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: web
                ? const BorderRadius.only(
                    topLeft: Radius.circular(4),
                    topRight: Radius.circular(16),
                    bottomLeft: Radius.circular(16),
                    bottomRight: Radius.circular(16))
                : BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: SelectionArea(child: ChatMarkdown(msg.text)),
        ),
        if (!msg.isIntro)
          IconButton(
            tooltip: 'Copy',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.copy_outlined, size: 15, color: Colors.grey[500]),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: msg.text));
              ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Copied to clipboard.')));
            },
          ),
      ],
    );
  }

  Widget _buildTypingIndicator() {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: const BorderRadius.only(
            topLeft: Radius.circular(16),
            topRight: Radius.circular(16),
            bottomRight: Radius.circular(16),
            bottomLeft: Radius.circular(4),
          ),
          border: Border.all(color: Colors.grey[200]!),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(
            3,
            (i) => Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 3),
              child: _BouncingDot(delay: i * 180),
            ),
          ),
        ),
      ),
    );
  }
}

// ── Data model ────────────────────────────────────────────────────────────────

class _ChatMessage {
  final String text;
  final bool isUser;
  final bool isIntro;
  _ChatMessage(
      {required this.text,
      required this.isUser,
      this.isIntro = false});
}

// ── Typing indicator dot ──────────────────────────────────────────────────────

class _BouncingDot extends StatefulWidget {
  final int delay;
  const _BouncingDot({required this.delay});
  @override
  State<_BouncingDot> createState() => _BouncingDotState();
}

class _BouncingDotState extends State<_BouncingDot>
    with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _anim;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
        vsync: this, duration: const Duration(milliseconds: 600))
      ..repeat(reverse: true);
    _anim = Tween<double>(begin: 0, end: -6).animate(
        CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut));
    Future.delayed(Duration(milliseconds: widget.delay),
        () { if (mounted) _ctrl.forward(); });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _anim,
      builder: (_, _) => Transform.translate(
        offset: Offset(0, _anim.value),
        child: Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.grey[400]),
        ),
      ),
    );
  }
}
