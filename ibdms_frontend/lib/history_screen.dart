import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api_config.dart';
import 'services/trust_sync.dart';
import 'widgets/donation_restriction_dialog.dart';
import 'widgets/trust_factor.dart';

/// Donor and recipient history in one place (mobile app and web share it).
///
///   Donated  — GET /api/donor/history     (donor_donation_history)
///   Received — GET /api/recipient/history (recipient_receipt_history)
///   Requests — GET /api/recipient/history (blood_requests)
class HistoryScreen extends StatefulWidget {
  final String token;

  /// Replaces the server in widget tests.
  final Future<Map<String, dynamic>> Function(String path)? fetcher;

  const HistoryScreen({super.key, required this.token, this.fetcher});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _donor = {};
  Map<String, dynamic> _recipient = {};

  /// Certificates of appreciation by donation id (see /api/certificates/mine).
  Map<int, Map<String, dynamic>> _certs = {};

  @override
  void initState() {
    super.initState();
    TrustSync.latest.addListener(_onTrustChanged);
    _load();
  }

  @override
  void dispose() {
    TrustSync.latest.removeListener(_onTrustChanged);
    super.dispose();
  }

  /// A donation was verified while this screen is open: reload so the new
  /// entry and its "Trust Factor after" figure appear straight away. Skipped
  /// when the screen already shows that score (no needless reload).
  void _onTrustChanged() {
    final latest = TrustSync.latest.value;
    if (!mounted || latest == null) return;
    if (latest == TrustFactor.fromJson(_donor['trust'])) return;
    _load();
  }

  static const _attempts = 3;

  /// One try against the server.
  Future<Map<String, dynamic>> _request(String path) async {
    final fetcher = widget.fetcher;
    if (fetcher != null) return fetcher(path);
    final res = await http
        .get(Uri.parse('${ApiConfig.baseUrl}$path'),
            headers: ApiConfig.authHeaders(widget.token))
        .timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw _ServerError(res.statusCode);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Tries again after a dropped or slow connection. A refusal from the server
  /// (expired sign-in, bad request) is not retried.
  Future<Map<String, dynamic>> _get(String path) async {
    for (var attempt = 1;; attempt++) {
      try {
        return await _request(path);
      } catch (e) {
        final refused = e is _ServerError && e.status < 500;
        if (refused || attempt == _attempts || !mounted) rethrow;
        await Future<void>.delayed(Duration(seconds: attempt));
      }
    }
  }

  /// Says what actually went wrong, so a screenshot is enough to diagnose it.
  String _describe(Object e) {
    if (e is _ServerError) {
      return e.status == 401
          ? 'Your sign-in has expired. Please sign out and sign in again.'
          : 'The server could not load your history (error ${e.status}).';
    }
    if (e is TimeoutException) {
      return 'The server took too long to answer. Check your internet and retry.';
    }
    if (e is FormatException) {
      return 'The server sent an unreadable reply. Please retry.';
    }
    return 'Could not reach the server. Check your internet and retry.\n\n'
        'Details: ${e.runtimeType}';
  }

  bool _loaded = false;

  Future<void> _load() async {
    setState(() {
      _loading = !_loaded;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _get('/api/donor/history'),
        _get('/api/recipient/history'),
      ]);
      if (!mounted) return;
      setState(() {
        _donor = results[0];
        _recipient = results[1];
        _loaded = true;
        _loading = false;
      });
      TrustSync.publish(_donor['trust']); // keep the other screens in step
      _showRestrictionIfNew();
      _loadCertificates();
    } catch (e) {
      debugPrint('History load failed: $e');
      if (!mounted) return;
      final message = _describe(e);
      setState(() {
        // History already on screen stays there if only a refresh failed.
        if (!_loaded) _error = message;
        _loading = false;
      });
      if (_loaded) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(message)));
      }
    }
  }

  /// Certificates are a bonus on this screen: if they cannot be loaded the
  /// history still shows, just without the button.
  Future<void> _loadCertificates() async {
    if (widget.fetcher != null) return; // tests supply their own data
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/certificates/mine'),
              headers: ApiConfig.authHeaders(widget.token))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 200 || !mounted) return;
      final list = (jsonDecode(res.body)['certificates'] as List?) ?? const [];
      setState(() {
        _certs = {
          for (final c in list.whereType<Map<String, dynamic>>())
            if (c['donation_id'] is int) c['donation_id'] as int: c,
        };
      });
    } catch (e) {
      debugPrint('Certificates load failed: $e');
    }
  }

  Future<void> _openCertificate(String url) async {
    final ok = await launchUrl(Uri.parse(url),
        mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open the certificate.')));
    }
  }

  /// "Certificate" button once issued, a short note while it is on its way.
  Widget? _certificateAction(Object? donationId) {
    final cert = _certs[donationId];
    if (cert == null) return null;
    final url = cert['download_url'];
    if (cert['status'] == 'ISSUED' && url is String && url.isNotEmpty) {
      return TextButton.icon(
        onPressed: () => _openCertificate(url),
        icon: const Icon(Icons.workspace_premium_outlined, size: 18),
        label: const Text('Certificate'),
        style: TextButton.styleFrom(
          foregroundColor: const Color(0xFFB71C1C),
          visualDensity: VisualDensity.compact,
        ),
      );
    }
    return Tooltip(
      message: 'Your certificate of appreciation will be emailed to you '
          'a few hours after your donation.',
      child: Text('Certificate\nsoon',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 11, color: Colors.grey[600])),
    );
  }

  bool _checkingRestriction = false;

  /// Pops up once per donation while the donor is still resting. A failure here
  /// never affects the history itself.
  Future<void> _showRestrictionIfNew() async {
    if (_checkingRestriction) return;
    final donations = _list(_donor, 'donations');
    if (donations.isEmpty) return;
    _checkingRestriction = true;
    try {
      final key = 'restriction_seen_${donations.first['donation_id']}';
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(key) == true) return;
      final status = await _request('/api/donor/cooldown');
      if (!mounted || status['is_in_cooldown'] != true) return;
      final last = DateTime.parse(status['last_donation_date'] as String);
      final until = DateTime.parse(status['eligible_date'] as String);
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => DonationRestrictionDialog(
          restrictionDays: DateTime.utc(until.year, until.month, until.day)
              .difference(DateTime.utc(last.year, last.month, last.day))
              .inDays,
          daysRemaining: status['days_remaining'] as int,
          eligibleDate: status['eligible_date'] as String,
        ),
      );
      await prefs.setBool(key, true);
    } catch (_) {
      // Try again on the next visit.
    } finally {
      _checkingRestriction = false;
    }
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> src, String key) =>
      ((src[key] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

  /// The donor's Trust Factor, shown above their donation list.
  Widget? _trustHeader() {
    final trust = TrustFactor.fromJson(_donor['trust']);
    return trust == null ? null : TrustFactorCard(trust: trust);
  }

  /// Per-donation note: the score reached, or why it did not count.
  String _trustNote(Map<String, dynamic> d) {
    if (d['counts_towards_trust'] == false) {
      return '\nNot counted towards Trust Factor';
    }
    final after = d['trust_score_after'];
    return after is num ? '\nTrust Factor after: ${after.toInt()}%' : '';
  }

  @override
  Widget build(BuildContext context) {
    final donated = _list(_donor, 'donations');
    final received = _list(_recipient, 'received');
    final requests = _list(_recipient, 'requests');

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        backgroundColor: Colors.grey[50],
        appBar: AppBar(
          title: const Text('My History'),
          bottom: const TabBar(
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.white,
            tabs: [
              Tab(text: 'Donated'),
              Tab(text: 'Received'),
              Tab(text: 'Requests'),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'Refresh',
              icon: const Icon(Icons.refresh),
              onPressed: _load,
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? _ErrorView(message: _error!, onRetry: _load)
                : TabBarView(
                    children: [
                      _HistoryList(
                        emptyText: 'No donations yet.',
                        summary:
                            '${_donor['total_donations'] ?? 0} unit(s) donated',
                        icon: Icons.volunteer_activism,
                        header: _trustHeader(),
                        items: [
                          for (final d in donated)
                            _Entry(
                              title: d['exchange'] == true
                                  ? 'Replacement donation for a ${d['blood_group']} request'
                                  : 'Donated ${d['units']} unit(s)${d['blood_group'] != null ? ' · ${d['blood_group']}' : ''}',
                              subtitle:
                                  '${d['donated_on']}${d['request_id'] != null ? ' · Request #${d['request_id']}' : ''}'
                                  '${_trustNote(d)}',
                              trailing: _certificateAction(d['donation_id']),
                            ),
                        ],
                      ),
                      _HistoryList(
                        emptyText: 'You have not received blood yet.',
                        summary:
                            '${_recipient['total_received'] ?? 0} unit(s) received',
                        icon: Icons.favorite,
                        items: [
                          for (final r in received)
                            _Entry(
                              title: r['exchange'] == true
                                  ? 'Replacement donation by ${r['donor_name']} (${r['donor_blood_group'] ?? 'group unknown'})'
                                  : 'Received ${r['units']} unit(s)${r['donor_name'] != null ? ' from ${r['donor_name']}' : ''}',
                              subtitle:
                                  '${r['received_on']}${r['request_id'] != null ? ' · Request #${r['request_id']}' : ''}',
                            ),
                        ],
                      ),
                      _HistoryList(
                        emptyText: 'No blood requests yet.',
                        summary: '${requests.length} request(s)',
                        icon: Icons.emergency,
                        items: [
                          for (final q in requests)
                            _Entry(
                              title:
                                  '${q['blood_group_needed']} · ${q['units_required']} unit(s) · ${q['urgency_level']}',
                              subtitle:
                                  '#${q['request_id']} · ${q['status']} · ${(q['created_at'] ?? '').toString().split('T').first}',
                            ),
                        ],
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _ServerError implements Exception {
  final int status;
  const _ServerError(this.status);

  @override
  String toString() => 'Server returned $status';
}

class _Entry {
  final String title;
  final String subtitle;
  final Widget? trailing;
  const _Entry({required this.title, required this.subtitle, this.trailing});
}

class _HistoryList extends StatelessWidget {
  final String emptyText;
  final String summary;
  final IconData icon;
  final List<_Entry> items;
  final Widget? header; // optional card above the summary line

  const _HistoryList({
    required this.emptyText,
    required this.summary,
    required this.icon,
    required this.items,
    this.header,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (header != null) ...[header!, const SizedBox(height: 24)],
                Icon(icon, size: 48, color: Colors.grey[400]),
                const SizedBox(height: 12),
                Text(emptyText, style: TextStyle(color: Colors.grey[600])),
              ],
            ),
          ),
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: items.length + 1 + (header != null ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
            if (header != null) {
              if (i == 0) return header!;
              i -= 1;
            }
            if (i == 0) {
              return Text(summary,
                  style: const TextStyle(
                      fontSize: 16, fontWeight: FontWeight.w600));
            }
            final e = items[i - 1];
            return Card(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: const Color(0xFFB71C1C).withValues(alpha: 0.1),
                  child: Icon(icon, color: const Color(0xFFB71C1C)),
                ),
                title: Text(e.title,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(e.subtitle),
                trailing: e.trailing,
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorView({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_off, size: 48, color: Colors.grey),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
