// test/event_layer_signature_test.dart
//
// Signature de mémoïsation des couches « événements » de la carte (extraite
// de l'écran carte le 30/12/2026, audit §2.1 palier 7). Elle décide si la
// géométrie des événements doit être reconstruite : elle doit donc changer
// dès que langue, visibilité, étape active ou instance d'événement change.

import 'package:flutter_streetphare/features/events/domain/models/event_model.dart';
import 'package:flutter_streetphare/features/map/presentation/event_layer_signature.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';

void main() {
  final base = DateTime.utc(2026, 6, 1, 12);

  EventModel event({
    String code = 'MANIF-1',
    DateTime? visibleAt,
    List<EventWaypoint> waypoints = const [],
  }) {
    return EventModel(
      code: code,
      title: 'Événement de test',
      startAt: base,
      visibleAt: visibleAt ?? base,
      routeGeoJson: '[]',
      pois: const [],
      destinationLatitude: 50.0,
      destinationLongitude: 4.0,
      waypoints: waypoints,
    );
  }

  EventWaypoint waypoint(
    String label, {
    required Duration inMinutes,
    double latitude = 50.4716,
    double longitude = 4.5460,
  }) {
    return EventWaypoint(
      label: label,
      latitude: latitude,
      longitude: longitude,
      scheduledAt: base.add(inMinutes),
    );
  }

  String sig({
    String localeCode = 'fr',
    required List<EventModel> events,
    DateTime? now,
    LatLng? userLatLng,
  }) {
    return computeEventGeometrySignature(
      localeCode: localeCode,
      events: events,
      now: now ?? base,
      userLatLng: userLatLng,
    );
  }

  group('computeEventGeometrySignature', () {
    test('liste vide → simplement la langue et un séparateur', () {
      expect(sig(events: const []), 'fr#');
      expect(sig(localeCode: 'nl', events: const []), 'nl#');
    });

    test('mêmes entrées → même signature', () {
      final events = [event()];
      expect(sig(events: events), sig(events: events));
    });

    test('la langue fait partie de la signature', () {
      final events = [event()];
      expect(sig(events: events), isNot(sig(localeCode: 'en', events: events)));
    });

    test('le code de l\'événement est inclus', () {
      expect(sig(events: [event(code: 'MANIF-42')]), contains('MANIF-42'));
    });

    test('deux instances distinctes → signatures distinctes', () {
      final a = event();
      final b = event();
      expect(sig(events: [a]), isNot(sig(events: [b])));
    });

    test('la visibilité du tracé change la signature', () {
      final events = [event(visibleAt: base.add(const Duration(minutes: 10)))];
      final hidden = sig(events: events, now: base);
      final shown =
          sig(events: events, now: base.add(const Duration(minutes: 11)));

      expect(hidden, contains('|0|-1;'));
      expect(shown, contains('|1|'));
      expect(hidden, isNot(shown));
    });

    test('l\'étape active change la signature quand le temps passe', () {
      final events = [
        event(waypoints: [
          waypoint('A', inMinutes: const Duration(minutes: 10)),
          waypoint('B', inMinutes: const Duration(minutes: 20)),
        ]),
      ];

      final early = sig(events: events, now: base);
      // Étape 0 passée (+ de 5 min après son horaire prévu) → étape 1 active.
      final later =
          sig(events: events, now: base.add(const Duration(minutes: 16)));

      expect(early, contains('|1|0;'));
      expect(later, contains('|1|1;'));
      expect(early, isNot(later));
    });

    test('la position GPS de l\'utilisateur peut révéler l\'étape suivante',
        () {
      final events = [
        event(waypoints: [
          waypoint('A', inMinutes: const Duration(minutes: 30)),
          waypoint(
            'B',
            inMinutes: const Duration(minutes: 40),
            latitude: 50.4800,
          ),
        ]),
      ];

      final without = sig(events: events, now: base);
      // À moins de 30 m de l'étape A : elle est considérée comme passée.
      final near = sig(
        events: events,
        now: base,
        userLatLng: const LatLng(50.4717, 4.5460),
      );
      final far = sig(
        events: events,
        now: base,
        userLatLng: const LatLng(50.5, 4.6),
      );

      expect(without, contains('|0;'));
      expect(near, contains('|1;'));
      expect(near, isNot(without));
      expect(far, without);
    });

    test('sans point d\'étape, l\'index reste -1', () {
      final events = [event()];
      expect(sig(events: events), contains('|1|-1;'));
    });

    test('plusieurs événements sont concaténés dans l\'ordre', () {
      final events = [event(code: 'A'), event(code: 'B')];
      final s = sig(events: events);
      expect(s.indexOf('A|'), lessThan(s.indexOf('B|')));
      expect(';'.allMatches(s.substring(s.indexOf('#'))).length, 2);
    });
  });
}
