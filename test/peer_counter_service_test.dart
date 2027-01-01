// test/peer_counter_service_test.dart
//
// PeerCounterService : le tick de purge est passé de 1 s à 5 s (batterie).
// La fenêtre glissante fait 5 minutes : inutile de la purger chaque seconde.
// L'arrivée d'un nouveau pair reste notifiée immédiatement par `recordPeer`.
//
// `directPeerIds()` : liste des pairs DIRECTEMENT connectés (BLE / Wi-Fi)
// déclarée au serveur pour le comptage « Pairs / Mesh » du dashboard admin
// (`PeerMeshReporter` → `POST /api/mesh/peers`).

import 'package:flutter_streetphare/core/network/peer_counter_service.dart';
import 'package:flutter_streetphare/network/peer_mesh_reporter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final peers = PeerCounterService.instance;

  group('PeerCounterService', () {
    test('tick de purge espacé à 5 s (économie batterie)', () {
      expect(PeerCounterService.tickInterval, const Duration(seconds: 5));
      expect(PeerCounterService.windowSize, const Duration(minutes: 5));
    });
  });

  group('PeerCounterService — pairs directement connectés (BLE / Wi-Fi)', () {
    setUp(() {
      peers.stop();
      peers.setLocalPeerId('sp-local');
    });

    tearDown(() {
      peers.stop();
    });

    test('seuls les transports directs (BLE / Wi-Fi) sont déclarés', () {
      expect(PeerCounterService.directTransports,
          containsAll(<String>['ble', 'wifi', 'wifi_direct']));
      expect(PeerCounterService.directTransports, isNot(contains('relay')));

      peers.recordPeer('sp-ble', transport: 'ble');
      peers.recordPeer('sp-wifi', transport: 'wifi');
      peers.recordPeer('sp-p2p', transport: 'wifi_direct');
      peers.recordPeer('sp-relay', transport: 'relay'); // via Internet
      peers.recordPeer('sp-inconnu'); // transport non précisé

      expect(peers.directPeerIds(), <String>['sp-ble', 'sp-p2p', 'sp-wifi']);
    });

    test('liste dédoublonnée, triée, sans l\'identifiant local', () {
      peers.recordPeer('sp-b', transport: 'ble');
      peers.recordPeer('sp-a', transport: 'ble');
      peers.recordPeer('sp-b', transport: 'wifi'); // ré-observation
      peers.recordPeer('sp-local', transport: 'ble'); // soi-même → ignoré

      expect(peers.directPeerIds(), <String>['sp-a', 'sp-b']);
    });

    test('les observations plus vieilles que maxAge sont exclues', () {
      peers.recordPeer('sp-fresh', transport: 'ble');
      expect(peers.directPeerIds(), <String>['sp-fresh']);
      // Fenêtre dépassée → plus rien à déclarer.
      expect(
        peers.directPeerIds(maxAge: const Duration(milliseconds: -1)),
        isEmpty,
      );
    });

    test('reset() vide aussi les transports mémorisés', () {
      peers.recordPeer('sp-ble', transport: 'ble');
      expect(peers.directPeerIds(), isNotEmpty);
      peers.reset();
      expect(peers.directPeerIds(), isEmpty);
    });
  });

  group('PeerMeshReporter', () {
    test('envoi toutes les 30 s = moitié de la fenêtre de confirmation', () {
      // Le serveur oublie une liste après 1 min : deux envois par fenêtre
      // garantissent qu'un envoi perdu ne fait pas retomber le compteur.
      expect(PeerMeshReporter.interval, const Duration(seconds: 30));
      expect(PeerCounterService.directPeerMaxAge, const Duration(seconds: 60));
      expect(
          PeerMeshReporter.interval * 2, PeerCounterService.directPeerMaxAge);
    });
  });
}
