// test/wifi_lan_multicast_test.dart
//
// Transport « Wi-Fi LAN multicast » (`WifiDirectMeshTransport`) : il ne doit
// PAS prétendre avoir des pairs quand aucune socket n'est ouverte.
//
// Sinon `P2PMeshService._broadcastEnvelope` le choisissait comme « canal local
// actif » (hasActivePeers == true codé en dur) et n'émettait plus rien quand
// le Wi-Fi était coupé, au détriment du BLE.

import 'package:flutter_streetphare/network/transports/wifi_direct_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hasActivePeers est faux tant que la socket n\'est pas ouverte',
      () async {
    final transport = WifiDirectMeshTransport(peerId: 'sp-test');
    addTearDown(() async {
      await transport.stop();
      transport.dispose();
    });

    expect(transport.name, 'wifi');
    expect(
      transport.hasActivePeers,
      isFalse,
      reason: 'aucune socket multicast ouverte avant start()',
    );

    await transport.start();
    await transport.stop();
    expect(transport.hasActivePeers, isFalse);
  });
}
