// test/notification_cleanup_test.dart
//
// Nettoyage des notifications dont la source a disparu :
//   - calcul de l'identifiant de notification d'un signalement ;
//   - annulation ciblée (`cancelAlertNotification` / `cancelNotification`) ;
//   - purge des notifications de signalement orphelines au démarrage ;
//   - détection des ids d'alertes disparus entre deux états de la base.

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_streetphare/services/notification_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Faux plugin : mémorise les notifications affichées / annulées.
class _FakePlugin implements FlutterLocalNotificationsPlugin {
  final Map<int, String> active = <int, String>{};
  final List<int> cancelled = <int>[];

  @override
  Future<bool?> initialize({
    required InitializationSettings settings,
    DidReceiveNotificationResponseCallback? onDidReceiveNotificationResponse,
    DidReceiveBackgroundNotificationResponseCallback?
        onDidReceiveBackgroundNotificationResponse,
  }) async =>
      true;

  @override
  Future<void> show({
    required int id,
    String? title,
    String? body,
    NotificationDetails? notificationDetails,
    String? payload,
  }) async {
    active[id] = title ?? '';
  }

  @override
  Future<void> cancel({required int id, String? tag}) async {
    cancelled.add(id);
    active.remove(id);
  }

  @override
  Future<List<ActiveNotification>> getActiveNotifications() async =>
      active.entries
          .map((e) => ActiveNotification(id: e.key, title: e.value))
          .toList();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakePlugin plugin;
  late NotificationService service;

  setUp(() {
    plugin = _FakePlugin();
    service = NotificationService.forTesting(plugin);
  });

  group('Identifiant de notification d\'un signalement', () {
    test('reste dans la plage dédiée [2000, 2099] et est stable', () {
      for (final id in <String>['alert-1', 'a', 'sp-0000', 'zzzzzz']) {
        final slot = NotificationService.alertNotificationIdFor(id);
        expect(slot, greaterThanOrEqualTo(2000));
        expect(slot, lessThan(2100));
        expect(NotificationService.alertNotificationIdFor(id), slot);
      }
    });

    test(
        'les plages signalement (2000..2099) et fonctionnelle (2100..) ne se '
        'chevauchent pas', () async {
      // Notification fonctionnelle : slot dédié, hors plage des signalements.
      await service.showActionNotification(
        slot: 45,
        title: 'Groupe de confiance',
        body: 'demande de suivi',
      );
      expect(plugin.active.keys.single, 2145);
      expect(
        NotificationService.alertNotificationIdFor('nimporte-quel-id'),
        lessThan(2100),
      );
    });

    test('ids disparus entre deux états de la base', () {
      final before = <String>{'a', 'b', 'c'};
      final after = <String>{'b', 'd'};
      expect(
        NotificationService.alertIdsToCleanup(before, after),
        <String>{'a', 'c'},
      );
      expect(
        NotificationService.alertIdsToCleanup(before, before),
        isEmpty,
      );
    });
  });

  group('Annulation ciblée', () {
    test('cancelAlertNotification annule le slot exact du signalement',
        () async {
      const alertId = 'alert-cible';
      final expectedId = NotificationService.alertNotificationIdFor(alertId);

      await service.showAlertNotification(
        title: 'Alerte StreetPhare',
        body: 'test',
        id: alertId.hashCode,
      );
      expect(plugin.active.keys, contains(expectedId));

      await service.cancelAlertNotification(alertId);
      expect(plugin.active, isEmpty);
      expect(plugin.cancelled, <int>[expectedId]);
    });

    test('cancelActionNotification(slot: 45) annule la notification 2145',
        () async {
      await service.showActionNotification(
        slot: 45,
        title: 'Groupe de confiance',
        body: 'demande de suivi',
      );
      expect(plugin.active.keys, contains(2145));

      await service.cancelActionNotification(slot: 45);
      expect(plugin.active, isEmpty);
      expect(plugin.cancelled, <int>[2145]);
    });
  });

  group('Purge des notifications orphelines', () {
    test('supprime les notifications dont le signalement n\'existe plus',
        () async {
      await service.showAlertNotification(
          title: 'vivante', body: 'x', id: 'alert-vive'.hashCode);
      await service.showAlertNotification(
          title: 'périmée', body: 'y', id: 'alert-morte'.hashCode);
      await service.showActionNotification(
          slot: 45, title: 'demande de suivi', body: 'z');

      final removed = await service.purgeOrphanAlertNotifications(
        <String>{'alert-vive'},
      );

      expect(removed, 1);
      expect(plugin.cancelled,
          <int>[NotificationService.alertNotificationIdFor('alert-morte')]);
      // La notification vivante et la notification fonctionnelle restent.
      expect(
        plugin.active.keys,
        contains(NotificationService.alertNotificationIdFor('alert-vive')),
      );
      expect(plugin.active.keys, contains(2145));
    });

    test('aucune orpheline → rien n\'est annulé', () async {
      await service.showAlertNotification(
          title: 'vivante', body: 'x', id: 'alert-vive'.hashCode);

      final removed = await service.purgeOrphanAlertNotifications(
        <String>{'alert-vive'},
      );

      expect(removed, 0);
      expect(plugin.cancelled, isEmpty);
    });
  });
}
