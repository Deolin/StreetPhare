// test/peer_counter_service_test.dart
//
// PeerCounterService : le tick de purge est passé de 1 s à 5 s (batterie).
// La fenêtre glissante fait 5 minutes : inutile de la purger chaque seconde.
// L'arrivée d'un nouveau pair reste notifiée immédiatement par `recordPeer`.

import 'package:flutter_streetphare/core/network/peer_counter_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PeerCounterService', () {
    test('tick de purge espacé à 5 s (économie batterie)', () {
      expect(PeerCounterService.tickInterval, const Duration(seconds: 5));
      expect(PeerCounterService.windowSize, const Duration(minutes: 5));
    });
  });
}
