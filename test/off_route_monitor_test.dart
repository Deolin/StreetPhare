// test/off_route_monitor_test.dart
//
// Contrôleur « écart au tracé » (extrait de l'écran carte le 30/12/2026,
// audit §2.1 palier 5) : debounce (≥ 4 s ET ≥ 3 fixes réellement hors
// itinéraire), désarmement après sollicitation, réarmement au retour sur le
// tracé, anti-spam 45 s, et neutralité des fixes ignorés.

import 'package:flutter_streetphare/features/map/presentation/controllers/off_route_monitor.dart';
import 'package:flutter_streetphare/features/map/presentation/navigation_smoothing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('OffRouteMonitor', () {
    late DateTime now;
    late OffRouteMonitor monitor;

    setUp(() {
      now = DateTime(2026, 1, 1, 12);
      monitor = OffRouteMonitor(clock: () => now);
    });

    /// Envoie [count] fixes hors itinéraire espacés de [step] (2 s par défaut :
    /// 4 fixes couvrent donc le délai de confirmation de 4 s).
    bool feedOffRoute(int count, {Duration step = const Duration(seconds: 2)}) {
      var fired = false;
      for (var i = 0; i < count; i++) {
        fired = monitor.registerFix(offRoute: true) || fired;
        now = now.add(step);
      }
      return fired;
    }

    test('un seul fix hors itinéraire ne déclenche rien', () {
      expect(monitor.registerFix(offRoute: true), isFalse);
      expect(monitor.consecutiveFixes, 1);
      expect(monitor.armed, isTrue);
    });

    test('écart persistant (≥ 4 s et ≥ 3 fixes) → sollicitation', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      expect(monitor.armed, isFalse);
    });

    test('le délai seul ne suffit pas sans assez de fixes', () {
      final m = OffRouteMonitor(
        minConsecutiveFixes: 5,
        clock: () => now,
      );
      expect(m.registerFix(offRoute: true), isFalse);
      now = now.add(const Duration(seconds: 10));
      expect(m.registerFix(offRoute: true), isFalse);
      expect(m.consecutiveFixes, 2);
      expect(m.armed, isTrue);
    });

    test('le nombre de fixes seul ne suffit pas avant le délai', () {
      final m = OffRouteMonitor(clock: () => now);
      for (var i = 0; i < 6; i++) {
        expect(m.registerFix(offRoute: true), isFalse);
      }
      expect(m.consecutiveFixes, 6);
      expect(m.armed, isTrue);
    });

    test(
        'désarmé après sollicitation : plus rien tant qu\'on n\'est pas '
        'revenu sur le tracé', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      now = now.add(const Duration(minutes: 10));
      expect(monitor.registerFix(offRoute: true), isFalse);
      expect(monitor.armed, isFalse);
    });

    test('retour sur le tracé → réarmement et debounce à zéro', () {
      monitor.registerFix(offRoute: true);
      monitor.registerFix(offRoute: true);
      expect(monitor.registerFix(offRoute: false), isFalse);
      expect(monitor.armed, isTrue);
      expect(monitor.consecutiveFixes, 0);
    });

    test('fix ignoré (null) : debounce remis à zéro, armement conservé', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      expect(monitor.armed, isFalse);
      expect(monitor.registerFix(offRoute: null), isFalse);
      expect(monitor.consecutiveFixes, 0);
      expect(monitor.armed, isFalse);
    });

    test('anti-spam : pas de nouvelle sollicitation avant 45 s', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      monitor.registerFix(offRoute: false); // retour sur le tracé
      now = now.add(const Duration(seconds: 30));
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isFalse);
      expect(monitor.armed, isTrue);
    });

    test('nouvelle sollicitation possible après le cooldown', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      monitor.registerFix(offRoute: false);
      now = now.add(const Duration(seconds: 45));
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
    });

    test('dialogue ouvert (promptActive) → pas de sollicitation', () {
      for (var i = 0; i < kOffRouteMinConsecutiveFixes + 1; i++) {
        expect(
          monitor.registerFix(offRoute: true, promptActive: true),
          isFalse,
        );
        now = now.add(const Duration(seconds: 2));
      }
      expect(monitor.armed, isTrue);
    });

    test('recalcul en cours → pas de sollicitation', () {
      for (var i = 0; i < kOffRouteMinConsecutiveFixes + 1; i++) {
        expect(
          monitor.registerFix(offRoute: true, recalculating: true),
          isFalse,
        );
        now = now.add(const Duration(seconds: 2));
      }
      expect(monitor.armed, isTrue);
    });

    test('clearDebounce() ne réarme pas', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      monitor.clearDebounce();
      expect(monitor.consecutiveFixes, 0);
      expect(monitor.armed, isFalse);
    });

    test('reset() réarme ET efface le cooldown', () {
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
      monitor.reset();
      expect(monitor.armed, isTrue);
      expect(monitor.consecutiveFixes, 0);
      // Le cooldown n'est plus un obstacle : l'écart persistant sollicite.
      expect(feedOffRoute(kOffRouteMinConsecutiveFixes + 1), isTrue);
    });
  });
}
