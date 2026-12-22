// test/background_surveillance_test.dart
//
// Surveillance en arrière-plan (isolate du service avant-plan) :
// réception des signalements (`new_alert`, `report_validated`, alerte P2P,
// backlog `welcome`, polling `/api/alerts/active`) et des messages Hive P2P
// (`hive_p2p_message`), déduplication, filtrage par rayon / expiration /
// auto-notification, silence quand l'isolate principal est vivant.

import 'dart:convert';

import 'package:flutter_streetphare/features/messaging/domain/models/hive_message.dart';
import 'package:flutter_streetphare/services/background_surveillance.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeNotifier implements SurveillanceNotifier {
  final List<
      ({
        String title,
        String body,
        int id,
        double? latitude,
        double? longitude,
      })> alerts = [];
  final List<HiveMessage> messages = [];

  @override
  Future<void> showAlert({
    required String title,
    required String body,
    required int id,
    double? latitude,
    double? longitude,
  }) async {
    alerts.add((
      title: title,
      body: body,
      id: id,
      latitude: latitude,
      longitude: longitude,
    ));
  }

  @override
  Future<void> showMessage(HiveMessage message) async {
    messages.add(message);
  }
}

class _MemoryStore implements SurveillanceStore {
  final Map<String, Object> data = {};

  @override
  Future<double?> readDouble(String key) async => data[key] as double?;

  @override
  Future<int?> readInt(String key) async => data[key] as int?;

  @override
  Future<String?> readString(String key) async => data[key] as String?;

  @override
  Future<void> writeDouble(String key, double value) async => data[key] = value;

  @override
  Future<void> writeInt(String key, int value) async => data[key] = value;

  @override
  Future<void> writeString(String key, String value) async => data[key] = value;
}

void main() {
  final now = DateTime.utc(2026, 12, 22, 12, 0, 0);

  late _FakeNotifier notifier;
  late _MemoryStore store;
  late BackgroundSurveillance surveillance;

  Map<String, dynamic> alertJson({
    String id = 'a1',
    String type = 'policiers',
    double lat = 50.4700,
    double lng = 4.5400,
    String reporter = 'peer-x',
    // 30 s avant `now` (12:00:00Z) : vivant selon le TTL métier (1 min pour
    // les dangers statiques, 10 min pour les mobiles).
    String createdAt = '2026-12-22T11:59:30Z',
    int ttlHours = 24,
  }) =>
      {
        'id': id,
        'type': type,
        'lat': lat,
        'lng': lng,
        'reporter_id': reporter,
        'createdAt': createdAt,
        'ttl_hours': ttlHours,
        'description': 'test',
      };

  Map<String, dynamic> messageJson({
    String id = 'm1',
    String sender = 'peer-1',
    String content = 'Coucou',
    String sentAt = '2026-12-22T11:59:00Z',
  }) =>
      {
        'id': id,
        'sender': sender,
        'content': content,
        'type': 'text',
        'sentAt': sentAt,
      };

  String newAlert(String id, {Map<String, dynamic>? alert}) => jsonEncode({
        'kind': 'new_alert',
        'alert': alert ?? alertJson(id: id),
      });

  setUp(() {
    notifier = _FakeNotifier();
    store = _MemoryStore();
    store.data[SurveillanceKeys.lat] = 50.4700;
    store.data[SurveillanceKeys.lng] = 4.5400;
    store.data[SurveillanceKeys.radiusKm] = 30.0;
    store.data[SurveillanceKeys.selfSenderId] = 'self-1';
    surveillance = BackgroundSurveillance(
      store: store,
      notifier: notifier,
      relayUrl: 'wss://relay.invalid/mesh',
      apiBaseUrl: 'https://api.invalid',
      clock: () => now,
    );
  });

  group('signalements (relay + polling)', () {
    test('new_alert dans le rayon → notification unique (déduplication)',
        () async {
      await surveillance.loadStateForTest();
      final payload = newAlert('a1');
      await surveillance.handleRelayPayload(payload);
      await surveillance.handleRelayPayload(payload);

      expect(notifier.alerts, hasLength(1));
      expect(notifier.alerts.first.title, 'Alerte StreetPhare');
      expect(notifier.alerts.first.body, 'Police signalé à proximité.');
      // Position du signalement transmise (centrage carte au tap).
      expect(notifier.alerts.first.latitude, 50.4700);
      expect(notifier.alerts.first.longitude, 4.5400);
    });

    test('report_validated (serveur) → notification', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'report_validated',
        'alert': alertJson(id: 'a2'),
      }));
      expect(notifier.alerts, hasLength(1));
    });

    test('alerte P2P directe (format Alert.toJson) → notification', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode(alertJson(id: 'a3')));
      expect(notifier.alerts, hasLength(1));
    });

    test('hors rayon → pas de notification, puis notifiée en s\'approchant',
        () async {
      await surveillance.loadStateForTest();
      final far = alertJson(id: 'far', lat: 51.5, lng: 4.54); // ~115 km
      await surveillance.handleRelayPayload(newAlert('far', alert: far));
      expect(notifier.alerts, isEmpty);

      // L'utilisateur se rapproche (même alerte, reçue au polling).
      surveillance.setUserPosition(51.49, 4.54);
      await surveillance.handleActiveAlerts([far]);
      expect(notifier.alerts, hasLength(1));
    });

    test('alerte expirée (createdAt + ttl) → ignorée', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(newAlert(
        'old',
        alert: alertJson(
          id: 'old',
          createdAt: '2026-12-20T11:00:00Z',
          ttlHours: 24,
        ),
      ));
      expect(notifier.alerts, isEmpty);
    });

    test('signalement obsolète (TTL métier dépassé) → pas de notification',
        () async {
      await surveillance.loadStateForTest();
      // `policiers` : TTL métier statique = 1 min → 5 min = obsolète, même
      // s'il est rejoué depuis le backlog ou renvoyé par /alerts/active.
      await surveillance.handleRelayPayload(newAlert(
        'stale-police',
        alert: alertJson(
          id: 'stale-police',
          type: 'policiers',
          createdAt: '2026-12-22T11:55:00Z',
        ),
      ));
      await surveillance.handleActiveAlerts([
        alertJson(
          id: 'stale-police-2',
          type: 'policiers',
          createdAt: '2026-12-22T11:55:00Z',
        ),
      ]);
      expect(notifier.alerts, isEmpty);

      // `barrage` (danger mobile, TTL métier 10 min) au même âge → vivant.
      await surveillance.handleRelayPayload(newAlert(
        'fresh-barrage',
        alert: alertJson(
          id: 'fresh-barrage',
          type: 'barrage',
          createdAt: '2026-12-22T11:55:00Z',
        ),
      ));
      expect(notifier.alerts, hasLength(1));
      expect(notifier.alerts.single.body, 'Barrage signalé à proximité.');
    });

    test('alerte émise par cet appareil → pas d\'auto-notification', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(newAlert(
        'mine',
        alert: alertJson(id: 'mine', reporter: 'self-1'),
      ));
      expect(notifier.alerts, isEmpty);
    });

    test('réponse /api/alerts/active → notification des nouvelles', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleActiveAlerts([
        alertJson(id: 'p1'),
        alertJson(id: 'p2', type: 'barrage'),
      ]);
      expect(notifier.alerts, hasLength(2));
      expect(
        notifier.alerts.map((a) => a.body).toList(),
        containsAll(
            ['Police signalé à proximité.', 'Barrage signalé à proximité.']),
      );
    });

    test('tracé de repli : « Danger » si type inconnu', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleActiveAlerts([
        alertJson(id: 'p3', type: 'inconnu'),
      ]);
      expect(notifier.alerts.single.body, 'Danger signalé à proximité.');
    });

    test('payload non JSON ou inconnu → ignoré sans erreur', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload('not json');
      await surveillance.handleRelayPayload('{"kind":"ping"}');
      expect(notifier.alerts, isEmpty);
    });

    test('enveloppe fiable {v:1, d:{...}} → contenu dépaqueté', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'v': 1,
        'mid': 'mid-1',
        'from': 'peer-2',
        'seq': 1,
        'kind': 'new_alert',
        'd': {
          'kind': 'new_alert',
          'alert': alertJson(id: 'envelope'),
        },
      }));
      expect(notifier.alerts, hasLength(1));
    });

    test('backlog serveur (welcome/missed) → alertes rejouées', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'welcome',
        'missed': [
          {
            'seq': 1,
            'data': {
              'kind': 'new_alert',
              'alert': alertJson(id: 'backlog-1'),
            },
          },
        ],
      }));
      expect(notifier.alerts, hasLength(1));
    });

    test('isolate principal vivant → surveillance silencieuse', () async {
      store.data[SurveillanceKeys.mainIsolateAliveAt] =
          now.subtract(const Duration(seconds: 5)).millisecondsSinceEpoch;
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(newAlert('a-alive'));
      expect(notifier.alerts, isEmpty);

      // L'alerte est mémorisée : pas de notification tardive quand l'app
      // est fermée ensuite.
      store.data.remove(SurveillanceKeys.mainIsolateAliveAt);
      await surveillance.handleRelayPayload(newAlert('a-alive'));
      expect(notifier.alerts, isEmpty);
    });
  });

  group('messages Hive P2P', () {
    test('hive_p2p_message → notification de type HiveMessage', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'hive_p2p_message',
        'sender_id': 'peer-1',
        'payload': messageJson(),
      }));
      expect(notifier.messages, hasLength(1));
      expect(notifier.messages.first.content, 'Coucou');
      expect(notifier.messages.first.senderEphemeralId, 'peer-1');

      // Déduplication.
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'hive_p2p_message',
        'sender_id': 'peer-1',
        'payload': messageJson(),
      }));
      expect(notifier.messages, hasLength(1));
    });

    test('message émis par cet appareil → ignoré', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'hive_p2p_message',
        'sender_id': 'self-1',
        'payload': messageJson(sender: 'self-1'),
      }));
      expect(notifier.messages, isEmpty);
    });

    test('message de plus de 24 h (rejoué du backlog) → ignoré', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'kind': 'hive_p2p_message',
        'sender_id': 'peer-1',
        'payload': messageJson(sentAt: '2026-12-20T08:00:00Z'),
      }));
      expect(notifier.messages, isEmpty);
    });

    test('message en enveloppe fiable → notifié', () async {
      await surveillance.loadStateForTest();
      await surveillance.handleRelayPayload(jsonEncode({
        'v': 1,
        'mid': 'mid-msg',
        'from': 'peer-1',
        'seq': 2,
        'kind': 'hive_p2p_message',
        'd': {
          'kind': 'hive_p2p_message',
          'sender_id': 'peer-1',
          'payload': messageJson(id: 'm-env'),
        },
      }));
      expect(notifier.messages, hasLength(1));
    });
  });

  group('utilitaires', () {
    test('libellés des types d\'alerte', () {
      expect(BackgroundSurveillance.alertTypeLabel('barrage'), 'Barrage');
      expect(BackgroundSurveillance.alertTypeLabel('policiers'), 'Police');
      expect(
        BackgroundSurveillance.alertTypeLabel('gazLacrymogenes'),
        'Gaz lacrymogènes',
      );
      expect(
        BackgroundSurveillance.alertTypeLabel('panic'),
        'Alerte Panic Collective',
      );
      expect(BackgroundSurveillance.alertTypeLabel(null), 'Danger');
    });

    test('distance haversine (m)', () {
      // 1° de latitude ≈ 111 km.
      final d = BackgroundSurveillance.haversineMeters(50.0, 4.0, 51.0, 4.0);
      expect(d, closeTo(111195, 500));
      expect(
        BackgroundSurveillance.haversineMeters(50.0, 4.0, 50.0, 4.0),
        closeTo(0, 0.001),
      );
    });
  });
}
