// test/emergency_wipe_service_test.dart
//
// Effacement d'urgence (« kill switch PANIC ») : orchestration des étapes,
// isolation des erreurs, coupure réseau optionnelle et purge effective des
// données personnelles (contacts d'urgence, point utilisateur mémorisé).

import 'package:flutter_streetphare/features/settings/data/app_preferences_store.dart';
import 'package:flutter_streetphare/features/settings/data/panic_contact_store.dart';
import 'package:flutter_streetphare/services/emergency_wipe_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('EmergencyWipeService.wipe', () {
    test('exécute toutes les étapes et retourne un rapport complet', () async {
      final order = <String>[];
      final service = EmergencyWipeService.forTesting(
        steps: [
          EmergencyWipeStep('un', () async => order.add('un')),
          EmergencyWipeStep('deux', () async => order.add('deux')),
          EmergencyWipeStep('trois', () async => order.add('trois')),
        ],
        stopEmissions: () async => const [],
      );

      final report = await service.wipe();

      expect(order, ['un', 'deux', 'trois']);
      expect(report.wiped, ['un', 'deux', 'trois']);
      expect(report.failed, isEmpty);
      expect(report.isComplete, isTrue);
      expect(report.networkStopped, isEmpty);
    });

    test('une étape en échec n\'empêche pas les suivantes', () async {
      final ran = <String>[];
      final service = EmergencyWipeService.forTesting(
        steps: [
          EmergencyWipeStep('ok-1', () async => ran.add('ok-1')),
          EmergencyWipeStep('boom', () async => throw StateError('échec')),
          EmergencyWipeStep('ok-2', () async => ran.add('ok-2')),
        ],
        stopEmissions: () async => const [],
      );

      final report = await service.wipe();

      expect(ran, ['ok-1', 'ok-2']);
      expect(report.wiped, ['ok-1', 'ok-2']);
      expect(report.failed.keys, contains('boom'));
      expect(report.isComplete, isFalse);
    });

    test('stopNetwork=true : coupe les émissions et remonte les services',
        () async {
      var stopperCalls = 0;
      final service = EmergencyWipeService.forTesting(
        steps: [EmergencyWipeStep('étape', () async {})],
        stopEmissions: () async {
          stopperCalls++;
          return ['coordinateur réseau', 'heartbeat serveur'];
        },
      );

      final report = await service.wipe(stopNetwork: true);

      expect(stopperCalls, 1);
      expect(
          report.networkStopped, ['coordinateur réseau', 'heartbeat serveur']);
      expect(report.wiped, ['étape']);
    });

    test('stopNetwork=false (bouton PANIC) : le réseau reste actif', () async {
      var stopperCalls = 0;
      final service = EmergencyWipeService.forTesting(
        steps: [EmergencyWipeStep('étape', () async {})],
        stopEmissions: () async {
          stopperCalls++;
          return const [];
        },
      );

      final report = await service.wipe();

      expect(stopperCalls, 0);
      expect(report.networkStopped, isEmpty);
    });

    test('les contacts d\'urgence PANIC sont bien effacés', () async {
      await PanicContactStore.instance.add(
        name: 'Maman',
        phone: '+32470123456',
      );
      expect(PanicContactStore.instance.value, hasLength(1));

      final service = EmergencyWipeService.forTesting(
        steps: [
          EmergencyWipeStep(
            'contacts d\'urgence PANIC',
            () => PanicContactStore.instance.clear(),
          ),
        ],
        stopEmissions: () async => const [],
      );

      final report = await service.wipe();

      expect(report.isComplete, isTrue);
      expect(PanicContactStore.instance.value, isEmpty);
    });

    test('le point utilisateur mémorisé (lat/lng) est effacé', () async {
      await AppPreferencesStore.instance.load();
      await AppPreferencesStore.instance.setUserPoint(50.48263, 4.53903);
      expect(AppPreferencesStore.instance.value.userPointLatitude, 50.48263);
      expect(AppPreferencesStore.instance.value.userPointLongitude, 4.53903);

      final service = EmergencyWipeService.forTesting(
        steps: [
          EmergencyWipeStep(
            'point utilisateur mémorisé',
            () => AppPreferencesStore.instance.clearUserPoint(),
          ),
        ],
        stopEmissions: () async => const [],
      );

      final report = await service.wipe();

      expect(report.isComplete, isTrue);
      expect(AppPreferencesStore.instance.value.userPointLatitude, isNull);
      expect(AppPreferencesStore.instance.value.userPointLongitude, isNull);
    });

    test('la configuration de production couvre toutes les données sensibles',
        () {
      final labels = EmergencyWipeService.instance.stepLabels;
      expect(labels, hasLength(9));
      expect(labels.join(' | '), contains('contacts d\'urgence PANIC'));
      expect(labels.join(' | '), contains('groupe de confiance'));
      expect(labels.join(' | '), contains('messages P2P'));
      expect(labels.join(' | '), contains('rapports de bug'));
      expect(labels.join(' | '), contains('journal de debug'));
      expect(labels.join(' | '), contains('point utilisateur'));
    });
  });
}
