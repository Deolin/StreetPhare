// test/server_heartbeat_service_test.dart
//
// Heartbeat serveur : intervalle réduit (45 s), client HTTP partagé, garde
// anti-réentrance (un seul ping en vol) et pause / reprise selon le cycle de
// vie de l'application.

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_streetphare/network/server_heartbeat_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ServerHeartbeatService', () {
    late List<String> requestedUrls;
    late int statusCode;
    late String responseBody;
    late http.Client client;

    setUp(() {
      statusCode = 200;
      responseBody = '{"role":"primary"}';
      requestedUrls = <String>[];
      client = MockClient((request) async {
        requestedUrls.add(request.url.toString());
        return http.Response(responseBody, statusCode);
      });
    });

    ServerHeartbeatService buildService({
      Duration interval = const Duration(milliseconds: 20),
      String address = 'https://server.test',
    }) {
      requestedUrls = <String>[];
      return ServerHeartbeatService.createForTesting(
        serverAddress: () => address,
        httpClient: client,
        interval: interval,
      );
    }

    test('un ping réussi marque le serveur comme connecté', () async {
      final service = buildService();
      service.start();

      await _waitFor(() => service.isServerConnected.value);

      expect(service.isServerConnected.value, isTrue);
      expect(requestedUrls, contains('https://server.test/api/ping'));
      expect(service.statusMessage, contains('primary'));
      service.stop();
    });

    test('un ping en échec (HTTP 500) marque le serveur comme déconnecté',
        () async {
      statusCode = 500;
      responseBody = 'erreur';
      final service = buildService();
      service.start();

      await _waitFor(() => requestedUrls.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(service.isServerConnected.value, isFalse);
      service.stop();
    });

    test('start() est idempotent : un seul ping immédiat', () async {
      final service = buildService(interval: const Duration(seconds: 45));
      service.start();
      service.start();

      await _waitFor(() => requestedUrls.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(requestedUrls.length, 1);
      service.stop();
    });

    test('le timer périodique enchaîne les pings', () async {
      final service = buildService();
      service.start();

      await _waitFor(() => requestedUrls.length >= 3);
      service.stop();

      expect(requestedUrls.length, greaterThanOrEqualTo(3));
    });

    test('intervalle de production réduit à 45 s (batterie / réseau)', () {
      expect(
        ServerHeartbeatService.heartbeatInterval,
        const Duration(seconds: 45),
      );
      expect(ServerHeartbeatService.pingTimeout, const Duration(seconds: 5));
    });

    test(
        'arrière-plan : plus aucun ping ; retour au premier plan : ping '
        'immédiat', () async {
      final service = buildService();
      service.start();
      await _waitFor(() => requestedUrls.length >= 2);

      service.handleLifecycleState(AppLifecycleState.paused);
      final countAtPause = requestedUrls.length;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(
        requestedUrls.length,
        countAtPause,
        reason: 'aucun ping ne doit être émis en arrière-plan',
      );

      service.handleLifecycleState(AppLifecycleState.resumed);
      await _waitFor(() => requestedUrls.length > countAtPause);
      expect(requestedUrls.length, greaterThan(countAtPause));
      service.stop();
    });

    test('inactive (volet de notifications) ne suspend pas le heartbeat',
        () async {
      final service = buildService();
      service.start();
      await _waitFor(() => requestedUrls.isNotEmpty);

      service.handleLifecycleState(AppLifecycleState.inactive);
      final countAtInactive = requestedUrls.length;

      await _waitFor(() => requestedUrls.length > countAtInactive);
      expect(requestedUrls.length, greaterThan(countAtInactive));
      service.stop();
    });

    test('stop() arrête définitivement les pings', () async {
      final service = buildService();
      service.start();
      await _waitFor(() => requestedUrls.isNotEmpty);

      service.stop();
      final countAtStop = requestedUrls.length;
      await Future<void>.delayed(const Duration(milliseconds: 120));

      expect(requestedUrls.length, countAtStop);
    });

    test('garde anti-réentrance : un seul ping en vol à la fois', () async {
      final slowClient = MockClient((request) async {
        requestedUrls.add(request.url.toString());
        await Future<void>.delayed(const Duration(milliseconds: 50));
        return http.Response('{"role":"primary"}', 200);
      });
      requestedUrls = <String>[];
      final service = ServerHeartbeatService.createForTesting(
        serverAddress: () => 'https://server.test',
        httpClient: slowClient,
        interval: const Duration(seconds: 45),
      );

      service.start();
      // Retour au premier plan pendant que le premier ping est encore en vol :
      // aucun second ping ne doit être lancé.
      service.handleLifecycleState(AppLifecycleState.paused);
      service.handleLifecycleState(AppLifecycleState.resumed);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(requestedUrls.length, 1);
      service.stop();
    });
  });
}

/// Attend qu'une condition devienne vraie (polling 5 ms, timeout 2 s).
Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Condition non satisfaite après $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
