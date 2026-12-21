// test/transit_alight_monitor_test.dart
//
// Moniteur de descente en navigation transports en commun : alerte à
// l'avant-dernier arrêt (position GPS) et approche de l'arrivée prévue
// (temps −20 s puis −5 s), changement de tronçon TC après l'arrivée.

import 'package:flutter_streetphare/features/routing/core/transit_alight_monitor.dart';
import 'package:flutter_streetphare/features/routing/domain/models/route_result.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

final _t0 = DateTime(2026, 12, 22, 8, 0, 0);

RouteTransitLeg _busLeg({
  DateTime? arrival,
  String toName = 'CHARLEROI Palais',
  List<RouteTransitStop> stops = const [],
  double toLat = 50.4108,
  double toLon = 4.4446,
}) =>
    RouteTransitLeg(
      mode: 'BUS',
      isWalk: false,
      lineName: '710',
      fromName: 'FLEURUS Camp Dandois',
      toName: toName,
      departure: _t0,
      arrival: arrival,
      stops: stops,
      toLatitude: toLat,
      toLongitude: toLon,
    );

void main() {
  group('TransitAlightMonitor — position (avant-dernier arrêt)', () {
    // Avant-dernier arrêt (dernier stop intermédiaire) au nord de l'arrêt
    // de descente (~300 m).
    const penultimate = RouteTransitStop(
      name: 'CHARLEROI Rue du Fort',
      latitude: 50.4135,
      longitude: 4.4446,
    );

    test('proche de l\'avant-dernier arrêt → événement (une seule fois)', () {
      final m = TransitAlightMonitor(transitLegs: [
        _busLeg(stops: const [penultimate])
      ]);
      final events = m.update(
        now: _t0,
        position: const LatLng(50.4136, 4.4446), // ~11 m
        gpsAccuracyMeters: 5,
      );
      expect(events, hasLength(1));
      expect(events.first.event, TransitAlightEvent.penultimateStopReached);
      expect(events.first.leg.toName, 'CHARLEROI Palais');

      // Deuxième passage dans le rayon → pas de répétition.
      final again = m.update(
        now: _t0.add(const Duration(seconds: 1)),
        position: const LatLng(50.4136, 4.4446),
        gpsAccuracyMeters: 5,
      );
      expect(again, isEmpty);
    });

    test('loin de l\'avant-dernier arrêt → aucun événement', () {
      final m = TransitAlightMonitor(transitLegs: [
        _busLeg(stops: const [penultimate])
      ]);
      final events = m.update(
        now: _t0,
        position: const LatLng(50.4716, 4.5460), // Fleurus, ~7 km
        gpsAccuracyMeters: 5,
      );
      expect(events, isEmpty);
    });

    test('fix GPS imprécis (> 40 m) → position ignorée', () {
      final m = TransitAlightMonitor(transitLegs: [
        _busLeg(stops: const [penultimate])
      ]);
      final events = m.update(
        now: _t0,
        position: const LatLng(50.4136, 4.4446),
        gpsAccuracyMeters: 80,
      );
      expect(events, isEmpty);
    });

    test('précision non mesurée (hasAccuracy faux) → position ignorée', () {
      final m = TransitAlightMonitor(transitLegs: [
        _busLeg(stops: const [penultimate])
      ]);
      final events = m.update(
        now: _t0,
        position: const LatLng(50.4136, 4.4446), // ~11 m
        gpsAccuracyMeters: 0.0,
        hasAccuracy: false,
      );
      expect(events, isEmpty);
    });

    test('précision absente, 0 ou NaN (valeur factice) → position ignorée', () {
      final m = TransitAlightMonitor(transitLegs: [
        _busLeg(stops: const [penultimate])
      ]);
      expect(
        m.update(
          now: _t0,
          position: const LatLng(50.4136, 4.4446),
        ),
        isEmpty,
      );
      expect(
        m.update(
          now: _t0,
          position: const LatLng(50.4136, 4.4446),
          gpsAccuracyMeters: 0.0,
        ),
        isEmpty,
      );
      expect(
        m.update(
          now: _t0,
          position: const LatLng(50.4136, 4.4446),
          gpsAccuracyMeters: double.nan,
        ),
        isEmpty,
      );
    });

    test('tronçon sans arrêt intermédiaire → repli sur l\'arrêt de montée', () {
      const noStops = RouteTransitLeg(
        mode: 'BUS',
        isWalk: false,
        fromName: 'Départ',
        fromLatitude: 50.4200,
        fromLongitude: 4.4400,
        toName: 'Arrivée',
        toLatitude: 50.4108,
        toLongitude: 4.4446,
      );
      expect(noStops.penultimateStop?.name, 'Départ');
      expect(noStops.alightingStop?.name, 'Arrivée');
    });
  });

  group('TransitAlightMonitor — temps (approche de l\'arrivée)', () {
    final arrival = _t0.add(const Duration(minutes: 10));
    final leg = _busLeg(arrival: arrival);
    const farPos = LatLng(50.4716, 4.5460);

    test('−25 s → rien ; −20 s → arrivalIn20s ; −5 s → arrivalIn5s', () {
      final m = TransitAlightMonitor(transitLegs: [leg]);

      expect(
        m.update(
          now: arrival.subtract(const Duration(seconds: 25)),
          position: farPos,
          gpsAccuracyMeters: 5,
        ),
        isEmpty,
      );

      final e20 = m.update(
        now: arrival.subtract(const Duration(seconds: 20)),
        position: farPos,
        gpsAccuracyMeters: 5,
      );
      expect(
        e20.map((n) => n.event).toList(),
        [TransitAlightEvent.arrivalIn20s],
      );

      // Pas de répétition à −15 s.
      expect(
        m.update(
          now: arrival.subtract(const Duration(seconds: 15)),
          position: farPos,
          gpsAccuracyMeters: 5,
        ),
        isEmpty,
      );

      final e5 = m.update(
        now: arrival.subtract(const Duration(seconds: 5)),
        position: farPos,
        gpsAccuracyMeters: 5,
      );
      expect(
        e5.map((n) => n.event).toList(),
        [TransitAlightEvent.arrivalIn5s],
      );

      // Plus rien après.
      expect(
        m.update(now: arrival, position: farPos, gpsAccuracyMeters: 5),
        isEmpty,
      );
    });

    test('fix manquant à −20 s → seul arrivalIn5s est émis à −4 s', () {
      final m = TransitAlightMonitor(transitLegs: [leg]);
      final events = m.update(
        now: arrival.subtract(const Duration(seconds: 4)),
        position: farPos,
        gpsAccuracyMeters: 5,
      );
      expect(
        events.map((n) => n.event).toList(),
        [TransitAlightEvent.arrivalIn5s],
      );
    });
  });

  group('TransitAlightMonitor — enchaînement des tronçons', () {
    final arrival1 = _t0.add(const Duration(minutes: 5));
    final arrival2 = _t0.add(const Duration(minutes: 20));
    final leg1 = _busLeg(
      arrival: arrival1,
      toName: 'Gare de Fleurus',
      toLat: 50.4716,
      toLon: 4.5460,
    );
    final leg2 = RouteTransitLeg(
      mode: 'RAIL',
      isWalk: false,
      lineName: 'S61',
      fromName: 'Gare de Fleurus',
      toName: 'Charleroi-Ouest',
      arrival: arrival2,
      toLatitude: 50.4108,
      toLongitude: 4.4446,
    );
    const farPos = LatLng(50.4716, 4.5460);

    test('après l\'arrivée du 1er tronçon (+ grâce) → surveille le 2e', () {
      final m = TransitAlightMonitor(transitLegs: [leg1, leg2]);
      expect(m.currentLeg?.lineName, '710');

      // Peu après l'arrivée du 1er tronçon : encore sur lui.
      m.update(
        now: arrival1.add(const Duration(seconds: 10)),
        position: farPos,
        gpsAccuracyMeters: 5,
      );
      expect(m.currentLeg?.lineName, '710');

      // Au-delà de la grâce : passage au train S61, dont l'arrivée déclenche.
      final events = m.update(
        now: arrival2.subtract(const Duration(seconds: 20)),
        position: farPos,
        gpsAccuracyMeters: 5,
      );
      expect(m.currentLeg?.lineName, 'S61');
      expect(
        events.map((n) => n.event).toList(),
        [TransitAlightEvent.arrivalIn20s],
      );
      expect(events.first.leg.lineName, 'S61');
    });

    test('aucun tronçon TC → update vide, currentLeg null', () {
      final m = TransitAlightMonitor(transitLegs: const []);
      expect(m.hasLegs, isFalse);
      expect(m.currentLeg, isNull);
      expect(
        m.update(now: _t0, position: farPos, gpsAccuracyMeters: 5),
        isEmpty,
      );
    });
  });
}
