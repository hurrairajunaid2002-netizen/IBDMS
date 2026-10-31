import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'api_config.dart';
import 'history_screen.dart';
import 'login_screen.dart';

/// User Profile — the person's own account details plus their history.
/// Deliberately free of technical/system info; shows only what a user needs.
class UserProfileScreen extends StatefulWidget {
  final String token;
  final String role;
  final String userName;
  final bool embedInShell;

  const UserProfileScreen({
    super.key,
    required this.token,
    required this.role,
    required this.userName,
    this.embedInShell = false,
  });

  @override
  State<UserProfileScreen> createState() => _UserProfileScreenState();
}

class _UserProfileScreenState extends State<UserProfileScreen> {
  bool _loading = true;
  String? _email;
  String? _phone;
  String? _bloodGroup;

  @override
  void initState() {
    super.initState();
    _loadAccount();
  }

  Future<void> _loadAccount() async {
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/donor/profile'),
              headers: ApiConfig.authHeaders(widget.token))
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        setState(() {
          _email = data['email']?.toString();
          _phone = data['phone_number']?.toString();
          _bloodGroup = data['blood_group']?.toString();
          _loading = false;
        });
        return;
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  void _logout() {
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
      (_) => false,
    );
  }

  Color _roleColor(String role) {
    switch (role) {
      case 'Donor':
      case 'Recipient':
        return Colors.red[700]!;
      default:
        return Colors.grey[700]!;
    }
  }

  IconData _roleIcon(String role) {
    switch (role) {
      case 'Donor':
      case 'Recipient':
        return Icons.bloodtype;
      default:
        return Icons.admin_panel_settings;
    }
  }

  @override
  Widget build(BuildContext context) {
    final roleColor = _roleColor(widget.role);

    return Scaffold(
      backgroundColor: Colors.grey[50],
      appBar:
          widget.embedInShell ? null : AppBar(title: const Text('My Profile')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Identity card ─────────────────────────────────────────────
            Card(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                    Container(
                      width: 72,
                      height: 72,
                      decoration: BoxDecoration(
                        color: roleColor.withValues(alpha: 0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(_roleIcon(widget.role),
                          size: 38, color: roleColor),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.userName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      decoration: BoxDecoration(
                        color: roleColor.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(20),
                        border:
                            Border.all(color: roleColor.withValues(alpha: 0.4)),
                      ),
                      child: Text(
                        widget.role,
                        style: TextStyle(
                            color: roleColor,
                            fontWeight: FontWeight.w600,
                            fontSize: 13),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 16),

            // ── Account details ───────────────────────────────────────────
            Card(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: _loading
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(
                            child: SizedBox(
                                height: 24,
                                width: 24,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))),
                      )
                    : Column(
                        children: [
                          _detailTile(Icons.bloodtype, 'Blood Group',
                              _bloodGroup?.isNotEmpty == true
                                  ? _bloodGroup!
                                  : 'Not set'),
                          const Divider(height: 1),
                          _detailTile(Icons.email_outlined, 'Email',
                              _email ?? '—'),
                          const Divider(height: 1),
                          _detailTile(Icons.phone_outlined, 'Phone',
                              _phone ?? '—'),
                        ],
                      ),
              ),
            ),

            const SizedBox(height: 16),

            // ── My History ────────────────────────────────────────────────
            Card(
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
              child: ListTile(
                leading: const Icon(Icons.history, color: Color(0xFFB71C1C)),
                title: const Text('My History',
                    style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Donations, blood received, requests'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(
                      builder: (_) => HistoryScreen(token: widget.token)),
                ),
              ),
            ),

            const SizedBox(height: 24),

            OutlinedButton.icon(
              onPressed: _logout,
              icon: const Icon(Icons.logout, color: Colors.red),
              label: const Text('Logout',
                  style: TextStyle(color: Colors.red)),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
                side: const BorderSide(color: Colors.red),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _detailTile(IconData icon, String label, String value) {
    // Stacked label-over-value layout: the value (e.g. a long email) gets the
    // full width of the card and wraps naturally, so nothing overflows or gets
    // squeezed on narrow phones. The whole value column is Expanded so the text
    // is always constrained to the available width.
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 20, color: Colors.grey[700]),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(fontSize: 13, color: Colors.black54),
                ),
                const SizedBox(height: 3),
                Text(
                  value,
                  softWrap: true,
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
