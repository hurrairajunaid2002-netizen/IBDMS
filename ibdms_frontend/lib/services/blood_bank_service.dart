import 'dart:convert';

import 'package:http/http.dart' as http;

import '../api_config.dart';

/// Fetches nearby blood banks (OpenStreetMap, via the backend) so the recipient
/// can pick a meeting point when posting a request.
class BloodBankService {
  BloodBankService._();

  static Future<List<Map<String, dynamic>>> nearby(
    String token,
    double lat,
    double lon, {
    double radiusKm = 15,
  }) async {
    try {
      final uri = Uri.parse(
        '${ApiConfig.baseUrl}/api/requests/blood-banks'
        '?lat=$lat&lon=$lon&radius=$radiusKm',
      );
      final res = await http
          .get(uri, headers: ApiConfig.authHeaders(token))
          .timeout(const Duration(seconds: 25));
      if (res.statusCode == 200) {
        final data = jsonDecode(res.body) as Map<String, dynamic>;
        return ((data['blood_banks'] as List?) ?? const [])
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
      }
    } catch (_) {}
    return [];
  }
}
