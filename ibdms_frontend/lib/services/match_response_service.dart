import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_config.dart';
import 'trust_sync.dart';

/// Result of a donor / recipient match call.
class MatchCallResult {
  final bool ok;
  final String message;
  final Map<String, dynamic> data;

  const MatchCallResult(this.ok, this.message, [this.data = const {}]);
}

/// Donor consent calls: accept / decline an invitation, read match details.
class MatchResponseService {
  MatchResponseService._();

  static Future<MatchCallResult> _post(String token, String path,
      [Map<String, dynamic>? body]) async {
    try {
      final res = await http
          .post(Uri.parse('${ApiConfig.baseUrl}$path'),
              headers: ApiConfig.authHeaders(token),
              body: body == null ? null : jsonEncode(body))
          .timeout(const Duration(seconds: 12));
      return _wrap(res);
    } catch (_) {
      return const MatchCallResult(
          false, 'Could not reach the server. Check your connection.');
    }
  }

  static MatchCallResult _wrap(http.Response res) {
    Map<String, dynamic> body = {};
    try {
      body = jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {}
    if (res.statusCode == 200) {
      return MatchCallResult(
          true, body['message']?.toString() ?? 'Done.', body);
    }
    return MatchCallResult(
        false, body['detail']?.toString() ?? 'Request failed (${res.statusCode}).');
  }

  /// Donor agrees to help; the response carries `recipient_contact`.
  static Future<MatchCallResult> accept(String token, int matchId) =>
      _post(token, '/api/alerts/matches/$matchId/accept');

  /// Donor proactively volunteers for a request they can see (no prior
  /// invitation). On success the response carries `match_id` and
  /// `recipient_contact`, just like [accept].
  static Future<MatchCallResult> volunteer(String token, int requestId) =>
      _post(token, '/api/alerts/requests/$requestId/volunteer');

  static Future<MatchCallResult> decline(String token, int matchId) =>
      _post(token, '/api/alerts/matches/$matchId/reject');

  /// Donor confirms the donation by entering the code the recipient gave them.
  static Future<MatchCallResult> verifyDonation(
      String token, int matchId, String code) async {
    final result = await _post(
        token, '/api/alerts/matches/$matchId/verify-donation',
        {'code': code.trim()});
    // The response carries the donor's new Trust Factor: show it everywhere now.
    if (result.ok) TrustSync.publish(result.data['trust']);
    return result;
  }

  /// Marks an ACCEPTED match as COMPLETED (records history, starts the 60-day rest).
  static Future<MatchCallResult> complete(String token, int matchId) =>
      _post(token, '/api/alerts/matches/$matchId/complete');

  /// Role-aware: recipient gets `authorized` (donor), donor gets `recipient_contact`.
  static Future<MatchCallResult> detail(String token, int matchId) async {
    try {
      final res = await http
          .get(Uri.parse('${ApiConfig.baseUrl}/api/alerts/matches/$matchId'),
              headers: ApiConfig.authHeaders(token))
          .timeout(const Duration(seconds: 12));
      return _wrap(res);
    } catch (_) {
      return const MatchCallResult(false, 'Could not reach the server.');
    }
  }
}

/// "4:32" style countdown from seconds.
String formatCountdown(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  final m = s ~/ 60;
  final r = s % 60;
  return '$m:${r.toString().padLeft(2, '0')}';
}
