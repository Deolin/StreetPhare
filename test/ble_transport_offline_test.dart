// test/ble_transport_offline_test.dart
//
// Transport BLE : coupure de l'adaptateur Bluetooth (logcat :
// « Bluetooth disabled (code 1) », DeadObjectException sur le service BT).
// Vérifie que le transport ne reste pas muet après l'erreur de scan (reprise
// automatique) et qu'il suspend / reprend proprement le scan lors des
// transitions de statut de l'adaptateur.

import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_streetphare/network/transports/ble_transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faux FlutterReactiveBle minimal : flux de statut contrôlable + comptage
/// des flux de scan créés.
class _FakeBle implements FlutterReactiveBle {
  // Fermé par tearDown (ble.statusController.close()).
  // ignore: close_sinks
  final StreamController<BleStatus> statusController =
      StreamController<BleStatus>.broadcast();
  final List<StreamController<DiscoveredDevice>> scans = [];

  /// Modes de scan demandés, dans l'ordre (vérifie le mode adaptatif).
  final List<ScanMode> scanModes = [];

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
    scanModes.add(scanMode);
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('BleMeshTransport — coupure Bluetooth', () {
    late _FakeBle ble;
    late BleMeshTransport transport;

    setUp(() {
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
    });

    test('erreur de scan « Bluetooth disabled » → le scan est relancé',
        () async {
      await transport.start();
      expect(ble.scans, hasLength(1));
      expect(transport.debugScanActive, isTrue);

      // Erreur réelle de flutter_reactive_ble quand l'utilisateur coupe le BT.
      ble.scans.last.addError(
        const GenericFailure<ScanFailure>(
          code: ScanFailure.unknown,
          message: 'Bluetooth disabled (code 1)',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(ble.scans.length, greaterThanOrEqualTo(2),
          reason: 'le scan doit être relancé automatiquement après l\'erreur');
      expect(transport.debugScanActive, isTrue);
    });

    test('adaptateur off → scan suspendu ; retour ready → scan relancé',
        () async {
      await transport.start();
      expect(ble.scans, hasLength(1));

      ble.statusController.add(BleStatus.poweredOff);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(transport.debugAdapterAvailable, isFalse);
      expect(transport.debugScanActive, isFalse);

      // Aucun nouveau scan tant que l'adaptateur est hors service.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ble.scans, hasLength(1));

      // Retour du Bluetooth : le scan est relancé.
      ble.statusController.add(BleStatus.ready);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(transport.debugAdapterAvailable, isTrue);
      expect(ble.scans, hasLength(2));
      expect(transport.debugScanActive, isTrue);
    });

    test('classification des erreurs d\'adaptateur', () {
      expect(
        BleMeshTransport.isAdapterUnavailableError(
          const GenericFailure<ScanFailure>(
            code: ScanFailure.unknown,
            message: 'Bluetooth disabled (code 1)',
          ),
        ),
        isTrue,
      );
      expect(
        BleMeshTransport.isAdapterUnavailableError(
            Exception('BleAdapterDisabledException')),
        isTrue,
      );
      expect(
        BleMeshTransport.isAdapterUnavailableError(
            Exception('android.os.DeadObjectException')),
        isTrue,
      );
      expect(BleMeshTransport.isAdapterUnavailableError(null), isFalse);
      expect(
        BleMeshTransport.isAdapterUnavailableError(Exception('timeout')),
        isFalse,
      );
    });

    test(
        'mode de scan adaptatif : balanced au premier plan, lowPower en '
        'arrière-plan', () async {
      await transport.start();
      expect(ble.scanModes, [ScanMode.balanced]);

      // Volet de notifications / dialogue : pas de bascule.
      transport.didChangeAppLifecycleState(AppLifecycleState.inactive);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(ble.scanModes, [ScanMode.balanced]);

      // Passage en arrière-plan → lowPower (scan redémarré).
      transport.didChangeAppLifecycleState(AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(ble.scanModes, [ScanMode.balanced, ScanMode.lowPower]);
      expect(transport.debugScanActive, isTrue);

      // Retour au premier plan → balanced.
      transport.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(
        ble.scanModes,
        [ScanMode.balanced, ScanMode.lowPower, ScanMode.balanced],
      );
      expect(transport.debugScanActive, isTrue);
    });
  });
}
