// test/validation_requests_pref_test.dart
//
// Demandes de confirmation de signalements :
//   - préférence « participation active » (AppPreferences / Store) ;
//   - filtre du ProximityValidationService quand la préférence est coupée ;
//   - zoom de centrage sur le signalement à confirmer (pas de confusion avec
//     un signalement voisin).

import 'dart:async';

import 'package:flutter_streetphare/features/geofencing/domain/models/geofence_event.dart';
import 'package:flutter_streetphare/features/geofencing/presentation/geofencing_service.dart';
import 'package:flutter_streetphare/features/geofencing/presentation/proximity_validation_service.dart';
import 'package:flutter_streetphare/features/map/presentation/validation_focus.dart';
import 'package:flutter_streetphare/features/settings/data/app_preferences_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Position située à [meters] mètres au nord de [base] (~1.113 m par 1e-5°).
LatLng _northOf(LatLng base, double meters) =>
    LatLng(base.latitude + meters / 111320.0, base.longitude);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppPreferences — demandes de confirmation', () {
    test('activées par défaut', () {
      const p = AppPreferences();
      expect(p.receiveValidationRequests, isTrue);
    });

    test('round-trip JSON et valeur par défaut en l\'absence de clé', () {
      const off = AppPreferences(receiveValidationRequests: false);
      final back = AppPreferences.fromJson(off.toJson());
      expect(back.receiveValidationRequests, isFalse);

      // Ancien JSON (sans la clé) → participation active par défaut.
      final legacy = AppPreferences.fromJson(
        <String, dynamic>{'transportDefaultV2': true},
      );
      expect(legacy.receiveValidationRequests, isTrue);
    });

    test('store : setReceiveValidationRequests persiste', () async {
      SharedPreferences.setMockInitialValues({});
      final store = AppPreferencesStore.instance;
      await store.load();
      expect(store.value.receiveValidationRequests, isTrue);

      await store.setReceiveValidationRequests(false);
      expect(store.value.receiveValidationRequests, isFalse);

      await store.load();
      expect(store.value.receiveValidationRequests, isFalse);
    });
  });

  group('validationZoomFor — centrage d\'une demande de confirmation', () {
    const target = LatLng(50.4762, 4.5422);

    test('aucun signalement voisin → zoom 18.0', () {
      expect(
        validationZoomFor(target: target, otherAlertPositions: const []),
        18.0,
      );
    });

    test('voisin à ~200 m → zoom 18.0 (pas de sur-zoom inutile)', () {
      expect(
        validationZoomFor(
          target: target,
          otherAlertPositions: [_northOf(target, 200)],
        ),
        18.0,
      );
    });

    test('voisin à ~100 m → 18.5 ; ~50 m → 19.0 ; ~25 m → 19.5 ; ~10 m → 20.0',
        () {
      expect(
        validationZoomFor(
            target: target, otherAlertPositions: [_northOf(target, 100)]),
        18.5,
      );
      expect(
        validationZoomFor(
            target: target, otherAlertPositions: [_northOf(target, 50)]),
        19.0,
      );
      expect(
        validationZoomFor(
            target: target, otherAlertPositions: [_northOf(target, 25)]),
        19.5,
      );
      expect(
        validationZoomFor(
            target: target, otherAlertPositions: [_northOf(target, 10)]),
        20.0,
      );
    });

    test('c\'est le voisin le PLUS proche qui détermine le zoom', () {
      expect(
        validationZoomFor(target: target, otherAlertPositions: [
          _northOf(target, 400),
          _northOf(target, 8),
          _northOf(target, 90),
        ]),
        20.0,
      );
    });
  });

  group('ProximityValidationService — participation active', () {
    late StreamSubscription<GeofenceEvent> sub;
    final received = <GeofenceEvent>[];

    Map<String, dynamic> payload(String id) => <String, dynamic>{
          'reason': 'stale_5min',
          'radiusMeters': 5000,
          'targetAlerts': [
            {
              'id': id,
              'reporter_id': 'sp-other-peer',
              'type': 'danger',
              'lat': 50.4763,
              'lng': 4.5423,
              'createdAt': DateTime.now().toUtc().toIso8601String(),
              'status': 'active',
              'confirmations': ['a', 'b', 'c'],
            }
          ],
        };

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      await AppPreferencesStore.instance.load();
      ProximityValidationService.instance.start();
      // Position de référence (sans GPS) : mémorisée par GeofencingService.
      GeofencingService.instance.injectPosition(
        Position(
          latitude: 50.4762,
          longitude: 4.5422,
          timestamp: DateTime.now().toUtc(),
          accuracy: 5,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: 0,
          headingAccuracy: 0,
          speed: 0,
          speedAccuracy: 0,
        ),
      );
    });

    setUp(() async {
      received.clear();
      await AppPreferencesStore.instance.setReceiveValidationRequests(true);
      sub = ProximityValidationService.instance.filteredEvents
          .listen(received.add);
    });

    tearDown(() async {
      await sub.cancel();
      await AppPreferencesStore.instance.setReceiveValidationRequests(true);
    });

    test('désactivée → la demande de confirmation est ignorée', () async {
      await AppPreferencesStore.instance.setReceiveValidationRequests(false);
      GeofencingService.instance
          .onServerValidationRequested(payload('alert-off-1'));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(received, isEmpty);
    });

    test('activée → la demande est transmise à l\'écran carte', () async {
      GeofencingService.instance
          .onServerValidationRequested(payload('alert-on-1'));
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(
        received.map((e) => e.alert.id),
        contains('alert-on-1'),
      );
    });
  });
}
