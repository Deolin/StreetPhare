// test/alert_consensus_validation_test.dart
//
// Validation automatique d'un signalement dès que le consensus (≥3 votes)
// est atteint : contrat de statut serveur (`pending`/`active`/`validated`/
// `rejected`), visibilité et TTL pending.

import 'package:flutter_streetphare/core/models/alert_model.dart';
import 'package:flutter_streetphare/database/alert_ttl_policy.dart';
import 'package:flutter_streetphare/database/alert_visibility_policy.dart';
import 'package:flutter_streetphare/database/hive_alert_database.dart';
import 'package:flutter_test/flutter_test.dart';

Alert _alert({
  String id = 'consensus-1',
  AlertStatus status = AlertStatus.pending,
  Set<String> confirmations = const {'u1'},
  DateTime? createdAt,
}) {
  return Alert(
    id: id,
    ephemeralUserId: 'u1',
    signature: 'sig',
    type: AlertType.policiers,
    latitude: 50.4826,
    longitude: 4.5390,
    createdAt: createdAt ?? DateTime.now().toUtc(),
    status: status,
    confirmations: confirmations,
  );
}

void main() {
  group('Alert.fromJson — contrat de statut serveur', () {
    test('`validated` → AlertStatus.validated (jamais pending)', () {
      final alert = Alert.fromJson({
        'id': 'a1',
        'type': 'police',
        'lat': 50.4826,
        'lng': 4.5390,
        'status': 'validated',
        'votes': ['u1', 'u2', 'u3'],
      });
      expect(alert.status, AlertStatus.validated);
      expect(alert.isValidatedByConsensus, isTrue);
      expect(alert.confirmations, {'u1', 'u2', 'u3'});
    });

    test('`voided` / `tombstone` → AlertStatus.rejected', () {
      for (final s in ['voided', 'tombstone', 'rejected']) {
        final alert = Alert.fromJson({
          'id': 'a-$s',
          'type': 'police',
          'lat': 50.48,
          'lng': 4.54,
          'status': s,
        });
        expect(alert.status, AlertStatus.rejected, reason: 'statut serveur $s');
      }
    });

    test('`pending` → AlertStatus.pending', () {
      final alert = Alert.fromJson({
        'id': 'a-pending',
        'type': 'police',
        'lat': 50.48,
        'lng': 4.54,
        'status': 'pending',
      });
      expect(alert.status, AlertStatus.pending);
    });
  });

  group('Alert.addConfirmation — consensus local', () {
    test('3 confirmations distinctes → active', () {
      final alert = _alert(confirmations: {'u1'});
      expect(alert.status, AlertStatus.pending);
      alert.addConfirmation('u2');
      expect(alert.status, AlertStatus.pending);
      alert.addConfirmation('u3');
      expect(alert.status, AlertStatus.active);
    });

    test('un doublon ne déclenche pas le consensus', () {
      final alert = _alert(confirmations: {'u1'});
      alert.addConfirmation('u1');
      alert.addConfirmation('u1');
      expect(alert.confirmations.length, 1);
      expect(alert.status, AlertStatus.pending);
    });

    test('ne rétrograde jamais `validated`', () {
      final alert = _alert(
        status: AlertStatus.validated,
        confirmations: {'u1', 'u2', 'u3'},
      );
      alert.addConfirmation('u4');
      expect(alert.status, AlertStatus.validated);
    });
  });

  group('Visibilité & TTL — un signalement validé reste visible', () {
    test('`validated` est visible même sans liste de confirmations', () {
      final alert = _alert(status: AlertStatus.validated, confirmations: {});
      expect(AlertVisibilityPolicy.isVisible(alert), isTrue);
    });

    test('pending + 3 confirmations → visible par consensus', () {
      final alert = _alert(
        status: AlertStatus.pending,
        confirmations: {'u1', 'u2', 'u3'},
      );
      expect(AlertVisibilityPolicy.isVisible(alert), isTrue);
    });

    test('pending < 3 confirmations → masqué', () {
      final alert = _alert(confirmations: {'u1', 'u2'});
      expect(AlertVisibilityPolicy.isVisible(alert), isFalse);
    });

    test('pending expire après 30 min, validated non', () {
      final now = DateTime.now().toUtc();
      final old = now.subtract(const Duration(minutes: 31));
      final pending = _alert(createdAt: old);
      final validated =
          _alert(status: AlertStatus.validated, createdAt: old);
      expect(AlertTtlPolicy.isPendingExpired(pending, now: now), isTrue);
      expect(AlertTtlPolicy.isPendingExpired(validated, now: now), isFalse);
    });
  });

  group('HiveAlertDatabase.statusRank — ordre de progression', () {
    test('pending < active < validated < rejected', () {
      expect(
        HiveAlertDatabase.statusRank(AlertStatus.pending),
        lessThan(HiveAlertDatabase.statusRank(AlertStatus.active)),
      );
      expect(
        HiveAlertDatabase.statusRank(AlertStatus.active),
        lessThan(HiveAlertDatabase.statusRank(AlertStatus.validated)),
      );
      expect(
        HiveAlertDatabase.statusRank(AlertStatus.validated),
        lessThan(HiveAlertDatabase.statusRank(AlertStatus.rejected)),
      );
    });
  });
}
