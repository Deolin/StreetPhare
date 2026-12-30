// test/gps_reliability_monitor_test.dart
//
// Contrôleur « fiabilité de la position GPS » (extrait de l'écran carte le
// 30/12/2026, audit §2.1 palier 4) : hystérésis de confirmation (2 fixes
// peu fiables consécutifs), anti-spam (1 alerte par minute), levée de l'état
// sur un fix fiable, et précision inconnue (hasAccuracy == false).

import 'package:flutter_streetphare/features/map/presentation/controllers/gps_reliability_monitor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('GpsReliabilityMonitor', () {
    late DateTime now;
    late GpsReliabilityMonitor monitor;

    setUp(() {
      now = DateTime(2026, 1, 1, 12);
      monitor = GpsReliabilityMonitor(clock: () => now);
    });

    test('fix fiable → événement « reliable », état stable', () {
      expect(
        monitor.registerFix(accuracyMeters: 8.0, hasAccuracy: true),
        GpsReliabilityEvent.reliable,
      );
      expect(monitor.unreliable, isFalse);
      expect(monitor.accuracyMeters, isNull);
      expect(monitor.streak, 0);
    });

    test('un fix imprécis isolé n\'établit pas l\'état « peu fiable »', () {
      expect(
        monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true),
        GpsReliabilityEvent.pending,
      );
      expect(monitor.unreliable, isFalse);
      expect(monitor.streak, 1);
      // La précision du dernier fix peu fiable est déjà mémorisée.
      expect(monitor.accuracyMeters, 55.0);
    });

    test('deux fixes imprécis consécutifs → état peu fiable + alerte', () {
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      expect(
        monitor.registerFix(accuracyMeters: 52.0, hasAccuracy: true),
        GpsReliabilityEvent.warn,
      );
      expect(monitor.unreliable, isTrue);
      expect(monitor.accuracyMeters, 52.0);
      expect(monitor.streak, 2);
    });

    test('pas de nouvelle alerte pendant le cooldown (anti-spam)', () {
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      expect(
        monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true),
        GpsReliabilityEvent.warn,
      );
      now = now.add(const Duration(seconds: 30));
      expect(
        monitor.registerFix(accuracyMeters: 60.0, hasAccuracy: true),
        GpsReliabilityEvent.throttled,
      );
      expect(monitor.unreliable, isTrue);
      // La précision affichée suit bien le dernier fix reçu.
      expect(monitor.accuracyMeters, 60.0);
    });

    test('nouvelle alerte une fois le cooldown écoulé', () {
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      now = now.add(const Duration(seconds: 60));
      expect(
        monitor.registerFix(accuracyMeters: 70.0, hasAccuracy: true),
        GpsReliabilityEvent.warn,
      );
      now = now.add(const Duration(seconds: 59));
      expect(
        monitor.registerFix(accuracyMeters: 70.0, hasAccuracy: true),
        GpsReliabilityEvent.throttled,
      );
    });

    test('un fix fiable lève l\'état et efface la précision', () {
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      expect(
        monitor.registerFix(accuracyMeters: 12.0, hasAccuracy: true),
        GpsReliabilityEvent.recovered,
      );
      expect(monitor.unreliable, isFalse);
      expect(monitor.accuracyMeters, isNull);
      expect(monitor.streak, 0);
    });

    test('précision inconnue (hasAccuracy == false) → alerte sans valeur', () {
      expect(
        monitor.registerFix(accuracyMeters: 0.0, hasAccuracy: false),
        GpsReliabilityEvent.pending,
      );
      expect(
        monitor.registerFix(accuracyMeters: 0.0, hasAccuracy: false),
        GpsReliabilityEvent.warn,
      );
      expect(monitor.unreliable, isTrue);
      expect(monitor.accuracyMeters, isNull);
    });

    test('précision non finie / négative traitée comme inconnue', () {
      monitor.registerFix(accuracyMeters: double.nan, hasAccuracy: true);
      expect(monitor.accuracyMeters, isNull);
      monitor.registerFix(accuracyMeters: -3.0, hasAccuracy: true);
      expect(monitor.accuracyMeters, isNull);
      expect(monitor.unreliable, isTrue);
    });

    test('seuil de fiabilité : 40 m fiable, au-delà non fiable', () {
      expect(
        monitor.registerFix(accuracyMeters: 40.0, hasAccuracy: true),
        GpsReliabilityEvent.reliable,
      );
      expect(
        monitor.registerFix(accuracyMeters: 40.1, hasAccuracy: true),
        GpsReliabilityEvent.pending,
      );
    });

    test('confirmFixes: 1 → alerte dès le premier fix peu fiable', () {
      final m = GpsReliabilityMonitor(
        confirmFixes: 1,
        clock: () => now,
      );
      expect(
        m.registerFix(accuracyMeters: 90.0, hasAccuracy: true),
        GpsReliabilityEvent.warn,
      );
      expect(m.unreliable, isTrue);
    });

    test('notifie ses auditeurs aux transitions d\'état seulement', () {
      var notifications = 0;
      monitor.addListener(() => notifications++);

      monitor.registerFix(accuracyMeters: 8.0, hasAccuracy: true); // reliable
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true); // pending
      expect(notifications, 0);

      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true); // warn
      expect(notifications, 1);

      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true); // throttled
      expect(notifications, 1);

      monitor.registerFix(accuracyMeters: 9.0, hasAccuracy: true); // recovered
      expect(notifications, 2);
    });

    test('reset() remet l\'état à zéro', () {
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true);
      monitor.reset();
      expect(monitor.unreliable, isFalse);
      expect(monitor.accuracyMeters, isNull);
      expect(monitor.streak, 0);
      // Un seul fix peu fiable après reset ne déclenche donc pas d'alerte.
      expect(
        monitor.registerFix(accuracyMeters: 55.0, hasAccuracy: true),
        GpsReliabilityEvent.pending,
      );
    });
  });
}
