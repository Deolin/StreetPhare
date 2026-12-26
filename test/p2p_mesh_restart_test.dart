// test/p2p_mesh_restart_test.dart
//
// Régression « chat P2P partiel » : le mesh arrêté après une mise en veille
// de l'app doit être redémarrable (transports non disposés) et les ACK des
// messages fiables doivent être diffusés aussi sur le relay (pair joignable
// uniquement par Internet).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_streetphare/database/hive_alert_database.dart';
import 'package:flutter_streetphare/network/mesh_outbox.dart';
import 'package:flutter_streetphare/network/p2p_mesh_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';

class _FakeTransport implements MeshTransport {
  _FakeTransport(this.name);

  @override
  final String name;

  int startCount = 0;
  int stopCount = 0;
  int disposeCount = 0;
  final List<String> sent = [];
  final controller = StreamController<String>.broadcast();

  @override
  bool get isAvailable => true;

  @override
  bool get hasActivePeers => false;

  @override
  Stream<String> get incoming => controller.stream;

  @override
  Future<void> start() async {
    startCount++;
  }

  @override
  Future<void> stop() async {
    stopCount++;
  }

  @override
  Future<void> broadcast(String payload) async {
    sent.add(payload);
  }

  @override
  Future<void> sendTo(MeshPeer peer, String payload) async {
    sent.add(payload);
  }

  @override
  void dispose() {
    disposeCount++;
    unawaited(controller.close());
  }
}

P2PMeshService _mesh(List<MeshTransport> transports) => P2PMeshService(
      database: HiveAlertDatabase.instance,
      transports: transports,
      localPeerId: 'sp-local-test',
      gossipInterval: const Duration(hours: 1),
      discoveryInterval: const Duration(hours: 1),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stop() ne dispose pas les transports → le mesh est redémarrable',
      () async {
    final relay = _FakeTransport('relay');
    final ble = _FakeTransport('ble');
    final mesh = _mesh([relay, ble]);

    await mesh.start();
    expect(mesh.isRunning, isTrue);
    expect(relay.startCount, 1);
    expect(ble.startCount, 1);

    // Mise en veille (arrêt après timeout d'écoute passive).
    await mesh.stop();
    expect(mesh.isRunning, isFalse);
    expect(relay.stopCount, 1);
    expect(ble.stopCount, 1);
    expect(relay.disposeCount, 0,
        reason: 'un transport disposé ne peut plus redémarrer');
    expect(ble.disposeCount, 0);

    // Retour au premier plan → le mesh redémarre.
    await mesh.start();
    expect(mesh.isRunning, isTrue);
    expect(relay.startCount, 2);
    expect(ble.startCount, 2);

    // Arrêt applicatif : là, les transports sont disposés.
    await mesh.stop(disposeTransports: true);
    expect(relay.disposeCount, 1);
    expect(ble.disposeCount, 1);
    await relay.controller.close();
    await ble.controller.close();
  });

  test('un ACK est diffusé aussi sur le relay (pas seulement BLE/Wi-Fi)',
      () async {
    final relay = _FakeTransport('relay');
    final ble = _FakeTransport('ble');
    final mesh = _mesh([relay, ble]);
    await mesh.start();

    // Enveloppe fiable reçue du relay (contenu applicatif neutre pour ne pas
    // toucher à la base Hive dans ce test unitaire).
    relay.controller.add(jsonEncode({
      'v': 1,
      'mid': 'm-ack-test',
      'from': 'sp-peer',
      'seq': 1,
      'kind': 'custom',
      'd': {'kind': 'custom_unhandled'},
    }));
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(
      relay.sent
          .any((p) => p.contains('"kind":"ack"') && p.contains('m-ack-test')),
      isTrue,
      reason: 'sans ACK sur le relay, l\'émetteur réémet 10 fois (tempête)',
    );
    expect(
      ble.sent
          .any((p) => p.contains('"kind":"ack"') && p.contains('m-ack-test')),
      isTrue,
    );
    // Un seul ACK par enveloppe (anti-tempête), même si reçue 2 fois.
    relay.controller.add(jsonEncode({
      'v': 1,
      'mid': 'm-ack-test',
      'from': 'sp-peer',
      'seq': 1,
      'kind': 'custom',
      'd': {'kind': 'custom_unhandled'},
    }));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final ackCount =
        relay.sent.where((p) => p.contains('"mid":"m-ack-test"')).length;
    expect(ackCount, 1);

    await mesh.stop(disposeTransports: true);
    await relay.controller.close();
    await ble.controller.close();
  });

  test('la propagation distante du chat passe par l\'outbox fiable', () async {
    final tmp = Directory.systemTemp.createTempSync('sp_mesh_outbox_');
    Hive.init(tmp.path);
    await MeshOutbox.instance.init();

    final relay = _FakeTransport('relay');
    final mesh = _mesh([relay]);
    await mesh.start();

    await mesh.broadcastRawJsonReliable(
      {
        'kind': 'hive_p2p_message',
        'payload': {'id': 'm-chat-reliable', 'content': 'fiabilisé'},
        'sender_id': 'sp-local-test',
      },
      kind: 'hive_p2p_message',
    );
    await Future<void>.delayed(const Duration(milliseconds: 200));

    // Enveloppe v1 (fiable, ACK + retransmission) émise sur le relay.
    expect(
      relay.sent
          .any((p) => p.contains('"v":1') && p.contains('hive_p2p_message')),
      isTrue,
      reason: 'le chat distant doit être encapsulé en enveloppe fiable',
    );

    await mesh.stop(disposeTransports: true);
    await relay.controller.close();
    // Nettoie l'outbox du test.
    for (final e in MeshOutbox.instance.due()) {
      await MeshOutbox.instance.acknowledge(e.id);
    }
  });

  group('pont inter-transports (Hive distantes via un hôte connecté)', () {
    Map<String, dynamic> envelope(String mid, {String from = 'sp-peer'}) =>
        <String, dynamic>{
          'v': 1,
          'mid': mid,
          'from': from,
          'seq': 1,
          'kind': 'hive_p2p_message',
          'd': <String, dynamic>{'kind': 'custom_unhandled'},
        };

    test('enveloppe reçue du relay → rejouée sur BLE et Wi-Fi Direct',
        () async {
      final relay = _FakeTransport('relay');
      final ble = _FakeTransport('ble');
      final wifiDirect = _FakeTransport('wifi_direct');
      final mesh = _mesh([relay, ble, wifiDirect]);
      await mesh.start();

      final raw = jsonEncode(envelope('m-bridge-1'));
      relay.controller.add(raw);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(ble.sent, contains(raw),
          reason: 'sans pont, le moto g06 (BLE seul) ne reçoit jamais '
              'un message émis par le Redmi (GSM seul)');
      expect(wifiDirect.sent, contains(raw));
      expect(
        relay.sent.where((p) => p == raw),
        isEmpty,
        reason: 'une enveloppe venue du relay ne doit pas y retourner',
      );

      await mesh.stop(disposeTransports: true);
      await relay.controller.close();
      await ble.controller.close();
      await wifiDirect.controller.close();
    });

    test('enveloppe reçue en BLE → rejouée sur le relay', () async {
      final relay = _FakeTransport('relay');
      final ble = _FakeTransport('ble');
      final mesh = _mesh([relay, ble]);
      await mesh.start();

      final raw = jsonEncode(envelope('m-bridge-2'));
      ble.controller.add(raw);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(
        relay.sent,
        contains(raw),
        reason: 'un message émis par le moto (BLE seul) doit atteindre '
            'le serveur pour être délivré au Redmi (GSM seul)',
      );
      expect(ble.sent.where((p) => p == raw), isEmpty);

      await mesh.stop(disposeTransports: true);
      await relay.controller.close();
      await ble.controller.close();
    });

    test('dédup par mid : un mid n\'est relayé qu\'une fois', () async {
      final relay = _FakeTransport('relay');
      final ble = _FakeTransport('ble');
      final mesh = _mesh([relay, ble]);
      await mesh.start();

      final raw = jsonEncode(envelope('m-bridge-3'));
      relay.controller.add(raw);
      relay.controller.add(raw);
      ble.controller.add(raw); // reçu 2× par le relay, puis en local
      await Future<void>.delayed(const Duration(milliseconds: 200));

      expect(
        ble.sent.where((p) => p == raw).length,
        1,
        reason: 'flood maîtrisé : 1 seul relais par mid et par appareil',
      );

      await mesh.stop(disposeTransports: true);
      await relay.controller.close();
      await ble.controller.close();
    });

    test('nos propres enveloppes ne sont pas relayées', () async {
      final relay = _FakeTransport('relay');
      final ble = _FakeTransport('ble');
      final mesh = _mesh([relay, ble]);
      await mesh.start();

      final raw = jsonEncode(envelope('m-bridge-4', from: 'sp-local-test'));
      relay.controller.add(raw);
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(ble.sent.where((p) => p == raw), isEmpty);

      await mesh.stop(disposeTransports: true);
      await relay.controller.close();
      await ble.controller.close();
    });
  });
}
