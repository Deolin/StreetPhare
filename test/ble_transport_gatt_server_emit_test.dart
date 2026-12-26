// test/ble_transport_gatt_server_emit_test.dart
//
// Émission BLE via le SERVEUR GATT natif.
//
// Cas réel observé (moto g06, Wi-Fi coupé, BLE seul) : les pairs se connectent
// à NOTRE serveur GATT (on reçoit leurs writes) mais l'appareil n'a AUCUNE
// connexion GATT **sortante** → `broadcast()` n'écrivait que sur
// `_connections` (vide) et n'émettait donc plus rien. On vérifie ici que le
// broadcast passe aussi par `sendTo` (notifyCharacteristicChanged) du canal
// `streetphare/ble_gatt`, et que `hasActivePeers` tient compte de ces pairs.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_streetphare/network/transports/ble_transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faux FlutterReactiveBle minimal (aucun device découvert).
class _FakeBle implements FlutterReactiveBle {
  // ignore: close_sinks
  final StreamController<BleStatus> statusController =
      StreamController<BleStatus>.broadcast();
  final List<StreamController<DiscoveredDevice>> scans = [];

  @override
  Stream<BleStatus> get statusStream => statusController.stream;

  @override
  Stream<DiscoveredDevice> scanForDevices({
    required List<Uuid> withServices,
    ScanMode scanMode = ScanMode.balanced,
    bool requireLocationServicesEnabled = true,
  }) {
    final controller = StreamController<DiscoveredDevice>();
    scans.add(controller);
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const gattChannel = MethodChannel('streetphare/ble_gatt');
  const advertiserChannel = MethodChannel('streetphare/ble_advertiser');
  const gattEventChannel = MethodChannel('streetphare/ble_gatt_events');
  const codec = StandardMethodCodec();

  late _FakeBle ble;
  late BleMeshTransport transport;
  late List<MethodCall> gattCalls;

  Future<void> injectGattEvent(String deviceId, String data,
      {int mtu = 247}) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      gattEventChannel.name,
      codec.encodeSuccessEnvelope(<String, dynamic>{
        'deviceId': deviceId,
        'data': data,
        'mtu': mtu,
      }),
      (ByteData? _) {},
    );
  }

  setUp(() {
    gattCalls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(gattChannel, (MethodCall call) async {
      gattCalls.add(call);
      return true;
    });
    messenger.setMockMethodCallHandler(
        advertiserChannel, (MethodCall call) async => true);
    // EventChannel : accepte l'abonnement Dart (`listen`) ; les événements
    // natifs sont injectés par le test via `handlePlatformMessage`.
    messenger.setMockMethodCallHandler(
        gattEventChannel, (MethodCall call) async => null);

    ble = _FakeBle();
    transport = BleMeshTransport(
      ble: ble,
      peerId: 'sp-test',
      pingInterval: const Duration(hours: 1),
      scanRestartBaseDelay: const Duration(milliseconds: 20),
      scanRestartMaxDelay: const Duration(milliseconds: 60),
      nativePeripheralStartDelay: const Duration(milliseconds: 1),
    );
  });

  tearDown(() async {
    await transport.stop();
    await ble.statusController.close();
    for (final c in ble.scans) {
      if (!c.isClosed) await c.close();
    }
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(gattChannel, null);
    messenger.setMockMethodCallHandler(advertiserChannel, null);
    messenger.setMockMethodCallHandler(gattEventChannel, null);
  });

  test('sans connexion sortante : émet via le serveur GATT natif', () async {
    await transport.start();

    expect(transport.activeConnectionCount, 0);
    expect(transport.hasActivePeers, isFalse);

    // Un pair distant écrit sur NOTRE serveur GATT : il est donc joignable
    // en sortie (il s'est abonné aux notifications).
    final inboundFrame = jsonEncode(<String, dynamic>{
      'p': 'sp-peer',
      't': 1,
      'd': jsonEncode(<String, dynamic>{'kind': 'ping'}),
    });
    final received = <String>[];
    final sub = transport.incoming.listen(received.add);
    await injectGattEvent('AA:BB:CC:DD:EE:FF', inboundFrame);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(received, <String>['{"kind":"ping"}']);
    expect(
      transport.hasActivePeers,
      isTrue,
      reason: 'un pair connecté à notre serveur GATT est joignable',
    );

    gattCalls.clear();
    await transport.broadcast('{"kind":"hive_p2p_message"}');

    final sends =
        gattCalls.where((MethodCall c) => c.method == 'sendTo').toList();
    expect(sends, hasLength(1));
    final args = Map<String, dynamic>.from(sends.single.arguments as Map);
    expect(args['deviceId'], 'AA:BB:CC:DD:EE:FF');
    final bytes = args['data'] as Uint8List;
    final decoded = utf8.decode(bytes);
    expect(decoded, contains('hive_p2p_message'));
    expect(decoded, contains('"p":"sp-test"'));

    await sub.cancel();
  });

  test('stop() oublie les pairs serveur GATT', () async {
    await transport.start();
    await injectGattEvent('AA:BB:CC:DD:EE:FF', '{"p":"x","t":1,"d":"payload"}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(transport.hasActivePeers, isTrue);

    await transport.stop();
    expect(transport.hasActivePeers, isFalse);
  });

  test('frame > MTU : fragmenté en notifications #id,i,n#', () async {
    await transport.start();
    // MTU réduit (60 → 57 octets utiles) : un message Hive de ~700 octets
    // doit être découpé en fragments qui tiennent dans une notification.
    await injectGattEvent(
      'AA:BB:CC:DD:EE:FF',
      '{"p":"x","t":1,"d":"hello"}',
      mtu: 60,
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    gattCalls.clear();
    final bigPayload = '{"kind":"hive_p2p_message","payload":"${'x' * 700}"}';
    await transport.broadcast(bigPayload);

    final sends =
        gattCalls.where((MethodCall c) => c.method == 'sendTo').toList();
    expect(sends.length, greaterThan(10), reason: 'message découpé');

    final chunks = sends
        .map((MethodCall c) =>
            utf8.decode((c.arguments as Map)['data'] as Uint8List))
        .toList();
    for (final chunk in chunks) {
      expect(utf8.encode(chunk).length, lessThanOrEqualTo(57));
      expect(chunk.startsWith('#'), isTrue);
      expect(RegExp(r'^#[0-9a-f]{4},\d+,\d+#').hasMatch(chunk), isTrue);
    }
    // Tous les fragments partagent le même id et le même total.
    final headers = chunks
        .map((String c) => c.substring(1, c.indexOf('#', 1)).split(','))
        .toList();
    expect(headers.map((List<String> h) => h[0]).toSet(), hasLength(1));
    expect(headers.map((List<String> h) => h[2]).toSet(), hasLength(1));
  });

  test('MTU trop faible pour fragmenter : rien n\'est émis (pas d\'exception)',
      () async {
    await transport.start();
    await injectGattEvent(
      'AA:BB:CC:DD:EE:FF',
      '{"p":"x","t":1,"d":"hello"}',
      mtu: 23, // capacité 20 octets : en-tête de fragment + données impossibles
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    gattCalls.clear();
    await transport
        .broadcast('{"kind":"hive_p2p_message","payload":"${'y' * 200}"}');

    expect(
      gattCalls.where((MethodCall c) => c.method == 'sendTo'),
      isEmpty,
      reason: 'mieux vaut ne rien envoyer que lever une exception GATT',
    );
    expect(transport.hasActivePeers, isTrue, reason: 'le lien reste valide');
  });

  test('fragments reçus : réassemblés en un seul payload', () async {
    await transport.start();
    final received = <String>[];
    final sub = transport.incoming.listen(received.add);
    // Payload français avec accents + emoji : plusieurs octets par caractère.
    final payload =
        '{"kind":"hive_p2p_message","t":"Événement — café ☕🔥 ${'é' * 120}"}';
    final frame = jsonEncode(<String, dynamic>{
      'p': 'sp-peer',
      't': 1,
      'd': payload,
    });
    final mid = frame.length ~/ 2;
    final part1 = '#abcd,0,2#${frame.substring(0, mid)}';
    final part2 = '#abcd,1,2#${frame.substring(mid)}';

    await injectGattEvent('AA:BB:CC:DD:EE:FF', part1);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(received, isEmpty, reason: 'message incomplet → rien d\'émis');

    await injectGattEvent('AA:BB:CC:DD:EE:FF', part2);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(received, <String>[payload]);

    await sub.cancel();
  });

  test('UTF-8 multi-octets : chaque fragment reste ≤ capacité en OCTETS',
      () async {
    await transport.start();
    await injectGattEvent(
      'AA:BB:CC:DD:EE:FF',
      '{"p":"x","t":1,"d":"hello"}',
      mtu: 247, // capacité 244 octets (244 < 512)
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));

    gattCalls.clear();
    // ~450 caractères mais ~900 octets (accents 2 o + emoji 4 o).
    final bigPayload =
        '{"kind":"hive_p2p_message","text":"Événement café ☕🔥 ${'é' * 400}"}';
    await transport.broadcast(bigPayload);

    final sends =
        gattCalls.where((MethodCall c) => c.method == 'sendTo').toList();
    expect(sends.length, greaterThan(1), reason: 'doit être fragmenté');

    final chunks = sends
        .map((MethodCall c) =>
            utf8.decode((c.arguments as Map)['data'] as Uint8List))
        .toList();
    for (final chunk in chunks) {
      expect(
        utf8.encode(chunk).length,
        lessThanOrEqualTo(244),
        reason: 'la limite GATT est en OCTETS, pas en caractères',
      );
    }
    // Le contenu réassemblé est identique (aucun caractère coupé en deux).
    final reassembled =
        chunks.map((String c) => c.substring(c.indexOf('#', 1) + 1)).join();
    expect(reassembled, contains('Événement café ☕🔥'));
    expect(reassembled, contains('é' * 400));
  });
}
