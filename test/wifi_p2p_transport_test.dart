// test/wifi_p2p_transport_test.dart
//
// Transport Wi-Fi Direct réel (Android — WifiP2pManager + TCP).
//
// Le plugin natif est remplacé par un faux canal (`_FakeWifiP2pChannel`) et
// les sockets TCP sont de vrais sockets loopback (127.0.0.1) : on valide le
// plan de données (group owner = serveur, clients = sockets) et la règle de
// « dial » déterministe sans device Android.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_streetphare/network/transports/wifi_p2p_channel.dart';
import 'package:flutter_streetphare/network/transports/wifi_p2p_transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faux canal natif : contrôle total des événements `state` / `peers` et
/// enregistrement des appels Dart → natif.
class _FakeWifiP2pChannel implements WifiP2pChannel {
  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();

  final List<String> calls = <String>[];
  bool supported = true;
  bool connectResult = true;

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  Future<bool> isSupported() async {
    calls.add('isSupported');
    return supported;
  }

  @override
  Future<void> startDiscovery() async {
    calls.add('startDiscovery');
  }

  @override
  Future<void> stopDiscovery() async {
    calls.add('stopDiscovery');
  }

  @override
  Future<bool> connect(String deviceAddress) async {
    calls.add('connect:$deviceAddress');
    return connectResult;
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
  }

  @override
  void dispose() {
    if (!_events.isClosed) unawaited(_events.close());
  }

  // ── Helpers de test ──────────────────────────────────────────────────────

  void emitState({
    bool enabled = true,
    bool groupFormed = false,
    bool isGroupOwner = false,
    String? groupOwnerAddress,
    String? thisDeviceAddress,
    String? thisDeviceName,
  }) {
    _events.add(<String, dynamic>{
      'type': 'state',
      'supported': true,
      'enabled': enabled,
      'groupFormed': groupFormed,
      'isGroupOwner': isGroupOwner,
      'groupOwnerAddress': groupOwnerAddress,
      'thisDeviceAddress': thisDeviceAddress,
      'thisDeviceName': thisDeviceName,
    });
  }

  void emitPeers(List<Map<String, dynamic>> peers) {
    _events.add(<String, dynamic>{'type': 'peers', 'peers': peers});
  }

  List<String> get connectCalls =>
      calls.where((c) => c.startsWith('connect:')).toList();
}

Future<void> _pump([int ms = 60]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Condition non atteinte après $timeout');
}

/// Port TCP local libre (aucun serveur à l'écoute) : simule un group owner
/// injoignable — `Socket.connect` échoue immédiatement (connection refused).
Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final created = <WifiP2pMeshTransport>[];
  final subscriptions = <StreamSubscription<String>>[];
  final channels = <_FakeWifiP2pChannel>[];

  WifiP2pMeshTransport newTransport({
    required _FakeWifiP2pChannel channel,
    required String peerId,
    int port = kStreetPhareWifiP2pPort,
    Duration clientRetryDelay = const Duration(seconds: 3),
    Duration connectTimeout = const Duration(seconds: 6),
  }) {
    final transport = WifiP2pMeshTransport(
      channel: channel,
      peerId: peerId,
      port: port,
      clientRetryDelay: clientRetryDelay,
      connectTimeout: connectTimeout,
    );
    created.add(transport);
    channels.add(channel);
    return transport;
  }

  List<String> listenTo(WifiP2pMeshTransport transport) {
    final received = <String>[];
    subscriptions.add(transport.incoming.listen(received.add));
    return received;
  }

  tearDown(() async {
    for (final sub in subscriptions) {
      await sub.cancel();
    }
    subscriptions.clear();
    for (final transport in created) {
      await transport.stop();
      transport.dispose();
    }
    created.clear();
    for (final channel in channels) {
      channel.dispose();
    }
    channels.clear();
    debugDefaultTargetPlatformOverride = null;
  });

  group('WifiP2pMeshTransport — contrat', () {
    test('nom, disponibilité Android et absence de pair au départ', () {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-test');

      expect(transport.name, 'wifi_direct');
      expect(transport.isAvailable, isTrue); // Android par défaut en test
      expect(transport.hasActivePeers, isFalse);
      expect(transport.role, WifiP2pRole.none);
      expect(transport.boundPort, isNull);
      expect(transport.wifiP2pEnabled, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(transport.isAvailable, isFalse);
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(transport.isAvailable, isFalse);
    });

    test('start() lance la découverte quand le matériel est supporté',
        () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-test');

      await transport.start();

      expect(channel.calls, contains('isSupported'));
      expect(channel.calls, contains('startDiscovery'));
    });

    test('appareil non supporté → transport inactif', () async {
      final channel = _FakeWifiP2pChannel()..supported = false;
      final transport = newTransport(channel: channel, peerId: 'sp-test');

      await transport.start();
      channel.emitState(groupFormed: true, isGroupOwner: true);
      await _pump();

      expect(channel.calls, isNot(contains('startDiscovery')));
      expect(transport.boundPort, isNull);
      expect(transport.role, WifiP2pRole.none);
    });
  });

  group('WifiP2pMeshTransport — plan de données TCP', () {
    test('group owner : écoute, reçoit un client et rediffuse', () async {
      final ownerChannel = _FakeWifiP2pChannel();
      final owner = newTransport(
        channel: ownerChannel,
        peerId: 'sp-owner',
        port: 0, // port éphémère pour le test
      );
      await owner.start();
      ownerChannel.emitState(
        groupFormed: true,
        isGroupOwner: true,
        groupOwnerAddress: '127.0.0.1',
      );
      await _waitFor(() => owner.boundPort != null);
      expect(owner.role, WifiP2pRole.groupOwner);

      final port = owner.boundPort!;
      final clientChannel = _FakeWifiP2pChannel();
      final client = newTransport(
        channel: clientChannel,
        peerId: 'sp-client',
        port: port,
      );
      await client.start();
      clientChannel.emitState(
        groupFormed: true,
        isGroupOwner: false,
        groupOwnerAddress: '127.0.0.1',
      );
      await _waitFor(() => client.hasActivePeers);
      await _waitFor(() => owner.hasActivePeers);

      final ownerReceived = listenTo(owner);
      final clientReceived = listenTo(client);

      // client → group owner
      await client.broadcast('{"kind":"ping","from":"client"}');
      await _waitFor(
        () => ownerReceived.contains('{"kind":"ping","from":"client"}'),
      );

      // group owner → client
      await owner.broadcast('{"kind":"pong"}');
      await _waitFor(() => clientReceived.contains('{"kind":"pong"}'));
    });

    test('relais en étoile : un client atteint les autres clients', () async {
      final ownerChannel = _FakeWifiP2pChannel();
      final owner = newTransport(
        channel: ownerChannel,
        peerId: 'sp-owner',
        port: 0,
      );
      await owner.start();
      ownerChannel.emitState(groupFormed: true, isGroupOwner: true);
      await _waitFor(() => owner.boundPort != null);
      final port = owner.boundPort!;

      final channelA = _FakeWifiP2pChannel();
      final clientA = newTransport(
        channel: channelA,
        peerId: 'sp-a',
        port: port,
      );
      final channelB = _FakeWifiP2pChannel();
      final clientB = newTransport(
        channel: channelB,
        peerId: 'sp-b',
        port: port,
      );
      await clientA.start();
      await clientB.start();
      channelA.emitState(
        groupFormed: true,
        groupOwnerAddress: '127.0.0.1',
      );
      channelB.emitState(
        groupFormed: true,
        groupOwnerAddress: '127.0.0.1',
      );
      await _waitFor(() => clientA.hasActivePeers && clientB.hasActivePeers);
      await _waitFor(() => owner.hasActivePeers);

      final ownerReceived = listenTo(owner);
      final receivedA = listenTo(clientA);
      final receivedB = listenTo(clientB);

      await clientA.broadcast('{"kind":"relay","id":"m1"}');

      // Le group owner consomme ET relaie ; l'émetteur ne reçoit rien.
      await _waitFor(
        () => ownerReceived.contains('{"kind":"relay","id":"m1"}'),
      );
      await _waitFor(() => receivedB.contains('{"kind":"relay","id":"m1"}'));
      await _pump();
      expect(receivedA, isEmpty);
    });

    test('fermeture du groupe : sockets purgés et rôle réinitialisé', () async {
      final ownerChannel = _FakeWifiP2pChannel();
      final owner = newTransport(
        channel: ownerChannel,
        peerId: 'sp-owner',
        port: 0,
      );
      await owner.start();
      ownerChannel.emitState(groupFormed: true, isGroupOwner: true);
      await _waitFor(() => owner.boundPort != null);

      final clientChannel = _FakeWifiP2pChannel();
      final client = newTransport(
        channel: clientChannel,
        peerId: 'sp-client',
        port: owner.boundPort!,
      );
      await client.start();
      clientChannel.emitState(
        groupFormed: true,
        groupOwnerAddress: '127.0.0.1',
      );
      await _waitFor(() => client.hasActivePeers && owner.hasActivePeers);

      // Android signale la fin du groupe (Wi-Fi coupé, removeGroup, timeout…).
      ownerChannel.emitState(groupFormed: false);
      await _waitFor(() => owner.boundPort == null);
      expect(owner.role, WifiP2pRole.none);
      expect(owner.hasActivePeers, isFalse);
    });

    test(
        'group owner injoignable : le groupe est abandonné au lieu de '
        'retenter un socket indéfiniment', () async {
      // Un groupe Wi-Fi Direct survit à la disparition du group owner :
      // Android le garde « formé » et le client retentait un socket toutes les
      // 3 s sans fin (thread principal réveillé en continu, Wi-Fi occupé).
      final closedPort = await _freePort();
      final channel = _FakeWifiP2pChannel();
      final client = newTransport(
        channel: channel,
        peerId: 'sp-client',
        port: closedPort,
        clientRetryDelay: const Duration(milliseconds: 20),
        connectTimeout: const Duration(milliseconds: 300),
      );
      await client.start();

      channel.emitState(groupFormed: true, groupOwnerAddress: '127.0.0.1');

      await _waitFor(
        () => channel.calls.contains('disconnect'),
        timeout: const Duration(seconds: 15),
      );
      expect(client.role, WifiP2pRole.none);
      expect(client.hasActivePeers, isFalse);

      // Android rediffuse l'état (le groupe y reste « formé ») : pendant le
      // cooldown, on refuse d'y retourner au lieu de relancer une salve.
      channel.emitState(groupFormed: true, groupOwnerAddress: '127.0.0.1');
      await _pump(120);
      expect(client.role, WifiP2pRole.none);
      expect(
        channel.calls.where((String c) => c == 'disconnect').length,
        greaterThanOrEqualTo(2),
      );
    });

    test('stop() ferme le serveur et libère le rôle', () async {
      final ownerChannel = _FakeWifiP2pChannel();
      final owner = newTransport(
        channel: ownerChannel,
        peerId: 'sp-owner',
        port: 0,
      );
      await owner.start();
      ownerChannel.emitState(groupFormed: true, isGroupOwner: true);
      await _waitFor(() => owner.boundPort != null);

      await owner.stop();

      expect(owner.boundPort, isNull);
      expect(owner.hasActivePeers, isFalse);
      expect(owner.role, WifiP2pRole.none);
      expect(ownerChannel.calls, contains('stopDiscovery'));
      expect(ownerChannel.calls, contains('disconnect'));
    });
  });

  group('WifiP2pMeshTransport — négociation', () {
    /// Pair téléphone StreetPhare : service DNS-SD `_streetphare._tcp` + type
    /// WPS catégorie 10 (téléphone).
    Map<String, dynamic> spPeer(String address, {String? name}) =>
        <String, dynamic>{
          'name': name ?? 'moto g06',
          'address': address,
          'status': 0,
          'deviceType': '10-0050F204-5',
          'streetphare': true,
        };

    /// Appareil non StreetPhare (TV, imprimante…) : type WPS non téléphone.
    Map<String, dynamic> foreignPeer(
      String address, {
      required String name,
      required String deviceType,
    }) =>
        <String, dynamic>{
          'name': name,
          'address': address,
          'status': 0,
          'deviceType': deviceType,
          'streetphare': false,
        };

    test('sans groupe : tirage parmi les candidats joignables', () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-a');
      await transport.start();
      channel.emitState(thisDeviceAddress: '02:00:00:00:00:00');
      await _pump();

      // Deux candidats StreetPhare : un seul doit être dialé (l'adresse MAC
      // locale étant masquée, le choix est aléatoire).
      channel.emitPeers(<Map<String, dynamic>>[
        spPeer('AA:AA:AA:AA:AA:AA'),
        spPeer('BB:BB:BB:BB:BB:BB'),
      ]);
      await _pump();

      expect(channel.connectCalls.length, 1);
      expect(
        channel.connectCalls.single,
        anyOf('connect:AA:AA:AA:AA:AA:AA', 'connect:BB:BB:BB:BB:BB:BB'),
      );
    });

    test('cooldown : pas de nouvelle négociation en rafale', () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      final peers = <Map<String, dynamic>>[spPeer('AA:AA:AA:AA:AA:AA')];
      channel.emitPeers(peers);
      await _pump();
      channel.emitPeers(peers);
      await _pump();

      expect(channel.connectCalls, <String>['connect:AA:AA:AA:AA:AA:AA']);
    });

    test('négociation refusée → pair mis de côté (failureCooldown)', () async {
      final channel = _FakeWifiP2pChannel()..connectResult = false;
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      final peers = <Map<String, dynamic>>[
        spPeer('AA:AA:AA:AA:AA:AA'),
        spPeer('AB:AB:AB:AB:AB:AB'),
      ];
      // 1er tirage refusé → le second candidat est tenté au cycle suivant,
      // puis plus rien (les deux sont en failureCooldown).
      channel.emitPeers(peers);
      await _pump();
      channel.emitPeers(peers);
      await _pump();
      channel.emitPeers(peers);
      await _pump();

      expect(
        channel.connectCalls.toSet(),
        <String>{
          'connect:AA:AA:AA:AA:AA:AA',
          'connect:AB:AB:AB:AB:AB:AB',
        },
      );
      expect(channel.connectCalls.length, 2);
    });

    test('pair en échec (status FAILED=2) ignoré', () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      channel.emitPeers(<Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'moto g06',
          'address': 'AA:AA:AA:AA:AA:AA',
          'status': 2, // FAILED
          'deviceType': '10-0050F204-5',
          'streetphare': true,
        },
      ]);
      await _pump();

      expect(channel.connectCalls, isEmpty);
    });

    test('status UNAVAILABLE (3) accepté — comportement Android réel',
        () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      // Android renvoie UNAVAILABLE pour la quasi-totalité des pairs
      // fraîchement découverts : ils doivent rester appariables.
      channel.emitPeers(<Map<String, dynamic>>[
        <String, dynamic>{
          'name': 'moto g06',
          'address': 'AA:AA:AA:AA:AA:AA',
          'status': 3,
          'deviceType': '10-0050F204-5',
          'streetphare': true,
        },
      ]);
      await _pump();

      expect(channel.connectCalls, <String>['connect:AA:AA:AA:AA:AA:AA']);
    });

    test('TV et imprimantes voisines ignorées', () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      // TV (catégorie 7) et imprimante (catégorie 3) : disponibles mais ni
      // StreetPhare ni téléphone → jamais de tentative d'appairage.
      channel.emitPeers(<Map<String, dynamic>>[
        foreignPeer('11:11:11:11:11:11',
            name: '65" Neo QLED', deviceType: '7-0050F204-1'),
        foreignPeer('22:22:22:22:22:22',
            name: 'DIRECT-D2-EPSON-26550E', deviceType: '3-0050F204-5'),
      ]);
      await _pump();
      expect(channel.connectCalls, isEmpty);

      // Un téléphone StreetPhare (DNS-SD) arrive → là on dial.
      channel.emitPeers(<Map<String, dynamic>>[
        spPeer('AA:AA:AA:AA:AA:AA'),
      ]);
      await _pump();
      expect(channel.connectCalls, <String>['connect:AA:AA:AA:AA:AA:AA']);
    });

    test('repli : téléphone non identifié par DNS-SD (type WPS 10-)', () async {
      final channel = _FakeWifiP2pChannel();
      final transport = newTransport(channel: channel, peerId: 'sp-b');
      await transport.start();
      channel.emitState(thisDeviceAddress: 'BB:BB:BB:BB:BB:BB');
      await _pump();

      // DNS-SD n'a pas (encore) répondu : le type WPS « téléphone » permet
      // quand même l'appairage, mais pas celui d'une TV.
      channel.emitPeers(<Map<String, dynamic>>[
        foreignPeer('11:11:11:11:11:11',
            name: '65" Neo QLED', deviceType: '7-0050F204-1'),
        <String, dynamic>{
          'name': 'moto g06',
          'address': 'AA:AA:AA:AA:AA:AA',
          'status': 0,
          'deviceType': '10-0050F204-5',
          'streetphare': false,
        },
      ]);
      await _pump();

      expect(channel.connectCalls, <String>['connect:AA:AA:AA:AA:AA:AA']);
    });
  });
}
