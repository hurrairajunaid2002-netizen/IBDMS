import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:ibdms_frontend/src/shared_http.dart';

void main() {
  late HttpServer server;
  late Set<int> connections;
  late List<String> received;
  var drops = 0;
  Uri url() => Uri.parse('http://127.0.0.1:${server.port}/x');

  setUp(() async {
    connections = {};
    received = [];
    drops = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      connections.add(request.connectionInfo!.remotePort);
      received.add(request.method);
      await request.drain<void>();
      if (drops > 0) {
        drops--;
        // Cut the connection without answering, like a failing network.
        final socket =
            await request.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      request.response.write('ok');
      await request.response.close();
    });
  });

  tearDown(() => server.close(force: true));

  Future<void> fiveCalls() async {
    for (var i = 0; i < 3; i++) {
      expect((await http.get(url())).body, 'ok');
    }
    expect((await http.post(url(), body: 'a')).body, 'ok');
    expect((await http.get(url())).body, 'ok');
  }

  test('without sharing, every call opens a new connection', () async {
    await fiveCalls();
    expect(connections.length, 5);
  });

  test('with sharing, all calls reuse one connection', () async {
    await runWithSharedHttp(fiveCalls);
    expect(connections.length, 1);
  });

  test('a read that loses its connection is sent once more', () async {
    drops = 1;
    final response = await runWithSharedHttp(() => http.get(url()));
    expect(response.body, 'ok');
    expect(received, ['GET', 'GET']);
  });

  test('a write is never sent twice', () async {
    drops = 1;
    await expectLater(
        runWithSharedHttp(() => http.post(url(), body: 'a')), throwsException);
    expect(received, ['POST']);
  });
}
