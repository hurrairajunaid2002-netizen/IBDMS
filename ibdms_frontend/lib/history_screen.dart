import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'api_config.dart';

/// Donor and recipient history in one place (mobile app and web share it).
///
///   Donated  — GET /api/donor/history     (donor_donation_history)
///   Received — GET /api/recipient/history (recipient_receipt_history)
///   Requests — GET /api/recipient/history (blood_requests)
class HistoryScreen extends StatefulWidget {
  final String token;

  const HistoryScreen({super.key, required this.token});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _donor = {};
  Map<String, dynamic> _recipient = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Map<String, dynamic>> _get(String path) async {
    final res = await http
        .get(Uri.parse('${ApiConfig.baseUrl}$path'),
            headers: ApiConfig.authHeaders(widget.token))
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) {
      throw Exception('Server returned ${res.statusCode}');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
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
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load history. Check your connection and retry.';
        _loading = false;
      });
    }
  }

  List<Map<String, dynamic>> _list(Map<String, dynamic> src, String key) =>
      ((src[key] as List?) ?? const [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();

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
                        items: [
                          for (final d in donated)
                            _Entry(
                              title:
                                  'Donated ${d['units']} unit(s)${d['blood_group'] != null ? ' · ${d['blood_group']}' : ''}',
                              subtitle:
                                  '${d['donated_on']}${d['request_id'] != null ? ' · Request #${d['request_id']}' : ''}',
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
                              title:
                                  'Received ${r['units']} unit(s)${r['donor_name'] != null ? ' from ${r['donor_name']}' : ''}',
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

class _Entry {
  final String title;
  final String subtitle;
  const _Entry({required this.title, required this.subtitle});
}

class _HistoryList extends StatelessWidget {
  final String emptyText;
  final String summary;
  final IconData icon;
  final List<_Entry> items;

  const _HistoryList({
    required this.emptyText,
    required this.summary,
    required this.icon,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Colors.grey[400]),
            const SizedBox(height: 12),
            Text(emptyText, style: TextStyle(color: Colors.grey[600])),
          ],
        ),
      );
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView.separated(
          padding: const EdgeInsets.all(16),
          itemCount: items.length + 1,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) {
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
