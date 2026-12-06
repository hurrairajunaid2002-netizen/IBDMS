import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Runs [body] so that `http.get`, `http.post` and friends all use one client.
///
/// By default each of those calls opens its own connection and does a new TLS
/// handshake, which is slow and often fails on a weak mobile connection.
R runWithSharedHttp<R>(R Function() body,
    {Duration idleTimeout = const Duration(seconds: 15)}) {
  final client = KeepAliveClient(idleTimeout);
  return http.runWithClient(body, () => client);
}

class KeepAliveClient extends http.BaseClient {
  KeepAliveClient(Duration idleTimeout)
      : _inner = IOClient(HttpClient()..idleTimeout = idleTimeout);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    // Only reads are safe to send twice. A POST such as confirming a donation
    // is never repeated.
    if (request is! http.Request || request.method != 'GET') {
      return _inner.send(request);
    }
    final spare = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects;
    try {
      return await _inner.send(request);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      return _inner.send(spare);
    }
  }

  /// `http.get` closes its client after every call; the shared one stays open.
  @override
  void close() {}
}
