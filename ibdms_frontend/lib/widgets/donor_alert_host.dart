import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../api_config.dart';
import '../history_screen.dart';
import '../services/match_response_service.dart' show formatCountdown;
import '../services/trust_sync.dart';
import '../utils/distance_format.dart';
import 'donation_success_dialog.dart';
import 'match_found_overlay.dart';

/// Ticks whenever a live donor alert arrives or is opened, so an Active Alerts
/// screen that is already built can reload its list.
class DonorAlertBus {
  DonorAlertBus._();

  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static void ping() => changes.value++;
}

/// Where live alerts come from. Replaced by a fake in widget tests.
abstract class DonorAlertTransport {
  /// Instant events pushed by the server. Ends or errors when the link drops.
  Stream<dynamic> connect();

  /// The alert feed, or null if it could not be fetched.
  Future<Map<String, dynamic>?> fetchFeed();

  void keepAlive();

  void close();
}

class ServerDonorAlertTransport implements DonorAlertTransport {
  ServerDonorAlertTransport(this.token);

  final String token;
  WebSocketChannel? _channel;

  @override
  Stream<dynamic> connect() {
    close();
    final channel = WebSocketChannel.connect(Uri.parse(
        '${ApiConfig.wsUrl}?token=${Uri.encodeComponent(token.trim())}'));
    // A failed handshake also surfaces on the stream, which triggers a retry.
    channel.ready.catchError((_) {});
    _channel = channel;
    return channel.stream;
  }

  @override
  Future<Map<String, dynamic>?> fetchFeed() async {
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/alerts/feed'),
              headers: ApiConfig.authHeaders(token))
          .timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      return jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  @override
  void keepAlive() => _channel?.sink.add('ping');

  @override
  void close() {
    _channel?.sink.close();
    _channel = null;
  }
}

class _Invite {
  _Invite({
    required this.matchId,
    required this.bloodGroup,
    required this.distanceKm,
    required this.deadline,
    required this.canDonate,
  }) : receivedAt = DateTime.now();

  final int matchId;
  final String bloodGroup;
  final num? distanceKm;
  final DateTime? deadline;
  final bool canDonate;
  final DateTime receivedAt;

  int? get secondsLeft => deadline?.difference(DateTime.now()).inSeconds;
  bool get expired => deadline != null && !deadline!.isAfter(DateTime.now());
}

/// Wraps the signed-in app and shows an animated popup, on top of whatever the
/// donor is doing, the moment they are invited to a blood request.
///
/// It also shows the recipient the "donated successfully" animation as soon as
/// their donor enters the correct code.
///
/// The server decides who is alerted (distance, age, screening, lock and
/// availability) and whether their blood group is compatible (`can_donate`),
/// so this widget adds no eligibility rules.
/// It listens on the WebSocket and also polls, in case the socket is down.
class DonorAlertHost extends StatefulWidget {
  const DonorAlertHost({
    super.key,
    required this.token,
    required this.onGoToDonate,
    required this.child,
    this.enabled = true,
    this.donorMode = true,
    this.transport,
  });

  final String token;
  final bool enabled;

  /// Donor invitations pop up only while the user is in Donor mode. In
  /// Recipient mode they are held back (no popup, no sound); the invitation
  /// stays open and appears if the user switches to Donor mode before it
  /// expires. Recipient-side events (e.g. donation completed) are unaffected.
  final bool donorMode;
  final VoidCallback onGoToDonate;
  final Widget child;
  final DonorAlertTransport? transport;

  static const pollInterval = Duration(seconds: 5);

  @override
  State<DonorAlertHost> createState() => _DonorAlertHostState();
}

class _DonorAlertHostState extends State<DonorAlertHost>
    with WidgetsBindingObserver {
  DonorAlertTransport? _transport;
  StreamSubscription<dynamic>? _socket;
  Timer? _poll;
  Timer? _tick;
  Timer? _retry;
  Timer? _ping;
  int _failures = 0;
  bool _polling = false;
  final Set<int> _seen = {};
  final List<_Invite> _queue = [];
  OverlayEntry? _entry;
  static const _celebratedKey = 'celebrated_donations';

  // Requests the donor tapped "Later" on. Kept apart from _seen so they stay
  // hidden across mode switches and app restarts, while new requests still pop
  // up as normal. Match ids are unique per request-and-donor.
  static const _dismissedKey = 'dismissed_invites';
  final Set<int> _dismissed = {};
  Future<void>? _dismissedLoaded;

  Future<void> _loadDismissed() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final id in prefs.getStringList(_dismissedKey) ?? const <String>[]) {
        final n = int.tryParse(id);
        if (n != null) _dismissed.add(n);
      }
    } catch (_) {}
  }

  Future<void> _rememberDismissed(int matchId) async {
    _dismissed.add(matchId);
    try {
      final prefs = await SharedPreferences.getInstance();
      final all = _dismissed.map((e) => '$e').toList();
      await prefs.setStringList(_dismissedKey,
          all.sublist(all.length > 200 ? all.length - 200 : 0));
    } catch (_) {}
  }
  final Set<int> _completedSeen = {};
  Future<void> _celebrations = Future<void>.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didUpdateWidget(DonorAlertHost old) {
    super.didUpdateWidget(old);
    if (old.token != widget.token || old.enabled != widget.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    }
    if (old.donorMode != widget.donorMode) {
      if (!widget.donorMode) {
        // Left Donor mode: drop any popup and forget it so it can reappear
        // if the user comes back while the invitation is still open.
        _queue.clear();
        _seen.clear();
        _removeEntry();
      } else {
        _pollFeed(); // show invitations that are still open right away
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _start();
    } else if (state == AppLifecycleState.paused) {
      // In the background the phone's push notifications take over.
      _stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    _removeEntry();
    super.dispose();
  }

  void _start() {
    if (!mounted) return;
    _stop();
    if (!widget.enabled) {
      _queue.clear();
      _removeEntry();
      return;
    }
    _transport = widget.transport ?? ServerDonorAlertTransport(widget.token);
    _dismissedLoaded ??= _loadDismissed();
    _listen();
    _poll = Timer.periodic(DonorAlertHost.pollInterval, (_) => _pollFeed());
    _ping = Timer.periodic(
        const Duration(seconds: 25), (_) => _transport?.keepAlive());
    _pollFeed();
  }

  void _stop() {
    _poll?.cancel();
    _ping?.cancel();
    _retry?.cancel();
    _socket?.cancel();
    _socket = null;
    _transport?.close();
    _transport = null;
  }

  void _listen() {
    final transport = _transport;
    if (transport == null) return;
    try {
      _socket = transport.connect().listen(
            _onSocketMessage,
            onError: (_) => _reconnectLater(),
            onDone: _reconnectLater,
            cancelOnError: true,
          );
    } catch (_) {
      _reconnectLater();
    }
  }

  void _reconnectLater() {
    if (!mounted || _transport == null) return;
    _socket?.cancel();
    _socket = null;
    _retry?.cancel();
    _failures = (_failures + 1).clamp(1, 10);
    _retry = Timer(Duration(seconds: 3 * _failures), _listen);
  }

  void _onSocketMessage(dynamic raw) {
    _failures = 0;
    try {
      final data = jsonDecode(raw as String) as Map<String, dynamic>;
      if (data['type'] == 'donation_completed') {
        _celebrate(data['match_id'] as int?, data['message']?.toString());
        return;
      }
      if (data['type'] == 'trust_updated') {
        TrustSync.publish(data['trust']);
        return;
      }
      if (data['type'] == 'request_closed') {
        // Another donor filled the request: drop any popup for it right away.
        _pollFeed();
        return;
      }
      if (data['type'] != 'donor_match' || data['status'] != 'FOUND') return;
      final match = data['match_data'] as Map?;
      _add(
        matchId: data['match_id'] as int?,
        bloodGroup: data['blood_group']?.toString(),
        distanceKm: data['distance_km'] as num?,
        secondsLeft: match?['respond_seconds_left'] as int?,
        canDonate: data['can_donate'] != false,
      );
    } catch (_) {}
  }

  Future<void> _pollFeed() async {
    final transport = _transport;
    if (transport == null || _polling) return;
    _polling = true;
    final startedAt = DateTime.now();
    try {
      await _dismissedLoaded; // never re-show a request the donor dismissed
      final feed = await transport.fetchFeed();
      if (!mounted || feed == null || transport != _transport) return;
      final open = <int>{};
      for (final item in (feed['alerts'] as List? ?? [])) {
        final alert = item as Map;
        // Catches a completion that happened while the socket was down.
        if (alert['alert_type'] == 'donation_completed') {
          _celebrate(alert['match_id'] as int?, alert['message']?.toString());
          continue;
        }
        if (alert['alert_type'] != 'donor_match' || alert['status'] != 'FOUND') {
          continue;
        }
        final id = alert['match_id'] as int?;
        if (id == null) continue;
        open.add(id);
        _add(
          matchId: id,
          bloodGroup: alert['blood_group']?.toString(),
          distanceKm: alert['distance_km'] as num?,
          secondsLeft: alert['respond_seconds_left'] as int?,
          canDonate: alert['can_donate'] != false,
        );
      }
      // Withdraw popups for invitations that closed in the meantime.
      final before = _queue.length;
      _queue.removeWhere((i) =>
          !open.contains(i.matchId) && i.receivedAt.isBefore(startedAt));
      if (_queue.length != before) _refreshEntry();
    } finally {
      _polling = false;
    }
  }

  /// Queues the success animation, once per donation even across restarts.
  void _celebrate(int? matchId, String? message) {
    if (matchId == null || !_completedSeen.add(matchId)) return;
    _celebrations = _celebrations
        .then((_) => _showSuccess(matchId, message))
        .catchError((_) {});
  }

  Future<void> _showSuccess(int matchId, String? message) async {
    final prefs = await SharedPreferences.getInstance();
    final shown = prefs.getStringList(_celebratedKey) ?? <String>[];
    if (!mounted || shown.contains('$matchId')) return;
    final kept = [...shown, '$matchId'];
    await prefs.setStringList(
        _celebratedKey, kept.sublist(kept.length > 100 ? kept.length - 100 : 0));
    if (!mounted) return;
    final shell = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    MatchFoundOverlay.notifyUser();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => DonationSuccessDialog(
        message: message ?? 'Your donor has confirmed the donation.',
      ),
    );
    if (!mounted) return;
    // Close the now-finished contact / code sheet before opening history.
    if (shell != null) navigator.popUntil((route) => route == shell);
    navigator.push(
        MaterialPageRoute(builder: (_) => HistoryScreen(token: widget.token)));
  }

  void _add({
    required int? matchId,
    required String? bloodGroup,
    required num? distanceKm,
    required int? secondsLeft,
    required bool canDonate,
  }) {
    if (!mounted || !widget.donorMode) return;
    if (matchId == null || _seen.contains(matchId)) return;
    if (_dismissed.contains(matchId)) return;
    if (secondsLeft != null && secondsLeft <= 0) return;
    _seen.add(matchId);
    _queue.add(_Invite(
      matchId: matchId,
      bloodGroup: bloodGroup ?? '',
      distanceKm: distanceKm,
      canDonate: canDonate,
      deadline: secondsLeft == null
          ? null
          : DateTime.now().add(Duration(seconds: secondsLeft)),
    ));
    MatchFoundOverlay.notifyUser();
    _refreshEntry();
    DonorAlertBus.ping();
  }

  void _refreshEntry() {
    if (!mounted) return;
    _queue.removeWhere((i) => i.expired);
    if (_queue.isEmpty) {
      _removeEntry();
      return;
    }
    if (_entry == null) {
      _entry = OverlayEntry(builder: _buildPopup);
      Overlay.of(context, rootOverlay: true).insert(_entry!);
      _tick = Timer.periodic(
          const Duration(seconds: 1), (_) => _refreshEntry());
    } else {
      _entry!.markNeedsBuild();
    }
  }

  void _removeEntry() {
    _tick?.cancel();
    _tick = null;
    final entry = _entry;
    _entry = null;
    if (entry == null) return;
    // Removal is deferred because this can run while the tree is being torn down.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      entry.remove();
      entry.dispose();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _dismissCurrent() {
    if (_queue.isNotEmpty) {
      // "Later": this request is not shown again; new ones still are.
      unawaited(_rememberDismissed(_queue.removeAt(0).matchId));
    }
    _refreshEntry();
  }

  void _goToDonate() {
    _queue.clear();
    _removeEntry();
    // Close any screen or sheet on top of the shell, then switch to Alerts.
    final shell = ModalRoute.of(context);
    if (shell != null) {
      Navigator.of(context).popUntil((route) => route == shell);
    }
    widget.onGoToDonate();
    DonorAlertBus.ping();
  }

  Widget _buildPopup(BuildContext _) {
    if (_queue.isEmpty) return const SizedBox.shrink();
    final invite = _queue.first;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: DonorAlertCard(
            key: ValueKey(invite.matchId),
            bloodGroup: invite.bloodGroup,
            distanceKm: invite.distanceKm,
            secondsLeft: invite.secondsLeft,
            waiting: _queue.length - 1,
            canDonate: invite.canDonate,
            onGoToDonate: _goToDonate,
            onLater: _dismissCurrent,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// The animated card: slides in from the top with a beating blood-drop icon.
class DonorAlertCard extends StatefulWidget {
  const DonorAlertCard({
    super.key,
    required this.bloodGroup,
    required this.distanceKm,
    required this.secondsLeft,
    required this.waiting,
    required this.onGoToDonate,
    required this.onLater,
    this.canDonate = true,
  });

  final String bloodGroup;
  final num? distanceKm;
  final int? secondsLeft;
  final int waiting;
  final VoidCallback onGoToDonate;
  final VoidCallback onLater;
  final bool canDonate;

  @override
  State<DonorAlertCard> createState() => _DonorAlertCardState();
}

class _DonorAlertCardState extends State<DonorAlertCard>
    with TickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 450))
    ..forward();
  late final AnimationController _beat = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 700))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _enter.dispose();
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final details = [
      if (widget.bloodGroup.isNotEmpty) '${widget.bloodGroup} blood requested',
      if (widget.distanceKm != null)
        formatDistance(widget.distanceKm, away: true),
    ].join(' · ');

    return SlideTransition(
      position: Tween(begin: const Offset(0, -1.2), end: Offset.zero).animate(
          CurvedAnimation(parent: _enter, curve: Curves.easeOutBack)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Semantics(
            liveRegion: true,
            child: Material(
              elevation: 14,
              borderRadius: BorderRadius.circular(18),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [Color(0xFFDC2626), Color(0xFF7F1D1D)],
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(children: [
                        ScaleTransition(
                          scale: Tween(begin: 0.88, end: 1.12).animate(_beat),
                          child: const CircleAvatar(
                            radius: 22,
                            backgroundColor: Colors.white,
                            child: Icon(Icons.bloodtype,
                                color: Color(0xFFDC2626), size: 28),
                          ),
                        ),
                        const SizedBox(width: 14),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Someone needs blood!',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontSize: 17,
                                      fontWeight: FontWeight.w800)),
                              Text('Your help could save a life.',
                                  style: TextStyle(
                                      color: Colors.white, fontSize: 13)),
                            ],
                          ),
                        ),
                      ]),
                      const SizedBox(height: 12),
                      if (details.isNotEmpty)
                        Text(details,
                            style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600)),
                      if (!widget.canDonate)
                        const Text(
                            'Your group differs: you can help as a replacement donor.',
                            style:
                                TextStyle(color: Colors.white, fontSize: 12)),
                      if (widget.secondsLeft != null)
                        Text(
                            'Respond within ${formatCountdown(widget.secondsLeft!)}',
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12)),
                      if (widget.waiting > 0)
                        Text('+${widget.waiting} more waiting',
                            style: const TextStyle(
                                color: Colors.white70, fontSize: 12)),
                      const SizedBox(height: 12),
                      Row(children: [
                        TextButton(
                          onPressed: widget.onLater,
                          style: TextButton.styleFrom(
                              foregroundColor: Colors.white),
                          child: const Text('Later'),
                        ),
                        const Spacer(),
                        ElevatedButton.icon(
                          onPressed: widget.onGoToDonate,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFFB91C1C),
                          ),
                          icon: const Icon(Icons.volunteer_activism, size: 18),
                          label: const Text('Go to Donate',
                              style: TextStyle(fontWeight: FontWeight.w800)),
                        ),
                      ]),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
